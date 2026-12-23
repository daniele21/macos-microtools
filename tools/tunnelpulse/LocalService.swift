import Foundation
import Darwin

// Local operator configuration only; never supplied by a tunnel request.
// No shell expansion, remote URLs, secrets, or automatic login launch.
struct LocalServiceConfig: Codable, Equatable {
    var enabled: Bool
    var executable: String
    var arguments: [String]
    var directory: String
    var endpoint: String
    var marker: String
    var discoveryFile: String? = nil
    var timeoutSeconds: Int? = nil
    // Opt-in coupling. Missing (older saved settings) means the tunnel and the
    // service are started independently from their own controls.
    var startWithTunnel: Bool? = nil

    var startsWithTunnel: Bool { enabled && startWithTunnel == true }

    static func suggested(profile: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> Self {
        if profile == "pausio" {
            let repo = home + "/Projects/pausio"
            return Self(enabled: false, executable: repo + "/.venv/bin/pausio",
                        arguments: ["studio", "--port", "8765", "--no-open"],
                        directory: repo, endpoint: "http://127.0.0.1:8765/",
                        marker: "Studio · Pausio",
                        discoveryFile: home + "/Library/Application Support/Pausio/Studio/service.json")
        }
        return Self(enabled: false, executable: "", arguments: [], directory: "",
                    endpoint: "", marker: "")
    }

    var readinessURL: URL? {
        guard endpoint.utf8.count <= 512,
              let parts = URLComponents(string: endpoint),
              parts.scheme == "http", parts.host == "127.0.0.1",
              let port = parts.port, (1...65535).contains(port),
              parts.user == nil, parts.password == nil, parts.query == nil,
              parts.fragment == nil, parts.path.isEmpty || parts.path.hasPrefix("/") else { return nil }
        return parts.url
    }

    // The operator selects one local descriptor. It cannot supply an executable,
    // a hostname, a URL, or credentials. An invalid descriptor fails closed.
    var discoveredEndpoint: (URL?, LocalServiceReply?) {
        guard let file = discoveryFile, !file.isEmpty else { return (readinessURL, nil) }
        let fd = open(file, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return (nil, errno == ENOENT ? .unavailable : .unexpected) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_uid == getuid(), (info.st_mode & 0o077) == 0,
              info.st_size <= 1024, let data = try? handle.read(upToCount: 1025),
              data.count <= 1024,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(raw.keys) == Set(["version", "pid", "port"]),
              let value = try? JSONDecoder().decode(ServiceDescriptor.self, from: data),
              value.version == 1, value.pid > 0, (1...65535).contains(value.port),
              var parts = readinessURL.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        else { return (nil, .unexpected) }
        guard kill(value.pid, 0) == 0 else { return (nil, errno == ESRCH ? .unavailable : .unexpected) }
        parts.port = value.port
        return (parts.url, nil)
    }

    private struct ServiceDescriptor: Decodable {
        let version: Int
        let pid: Int32
        let port: Int
    }

    private static func clean(_ value: String, limit: Int) -> Bool {
        value.utf8.count <= limit && !value.contains("\u{0}") && !value.contains("\n") && !value.contains("\r")
    }

    var valid: Bool {
        guard executable.hasPrefix("/"), Self.clean(executable, limit: 4096),
              FileManager.default.isExecutableFile(atPath: executable),
              arguments.count <= 64, arguments.allSatisfy({ Self.clean($0, limit: 4096) }),
              directory.hasPrefix("/"), Self.clean(directory, limit: 4096),
              (discoveryFile == nil || discoveryFile == "" || (discoveryFile!.hasPrefix("/") && Self.clean(discoveryFile!, limit: 4096))),
              (10...180).contains(timeoutSeconds ?? 30),
              readinessURL != nil, !marker.isEmpty, Self.clean(marker, limit: 256) else { return false }
        var executableDirectory: ObjCBool = false
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: executable, isDirectory: &executableDirectory) &&
            !executableDirectory.boolValue &&
            FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    func sameCommand(as other: Self) -> Bool {
        executable == other.executable && directory == other.directory && arguments == other.arguments
    }

    static func load(profile: String, defaults: UserDefaults) -> Self {
        if let data = defaults.data(forKey: "localService." + profile),
           let saved = try? JSONDecoder().decode(Self.self, from: data) { return saved }
        return suggested(profile: profile)
    }

    func save(profile: String, defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: "localService." + profile)
        }
    }

    static func environment() -> [String: String] {
        let source = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        for name in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL"] { env[name] = source[name] }
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return env
    }
}

enum LocalServiceReply: String {
    case ready, unavailable, unexpected, unknown
}

// Read only a bounded prefix of an explicit local GET. Do not retain, log or
// forward the response. A refusal is the only signal that permits auto-launch;
// timeout, redirects and unexpected HTTP content never authorize a launch.
final class LocalServiceProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let limit = 65_536
    private var bytes = Data()
    private var marker = Data()
    private var result: LocalServiceReply?
    private var completion: ((LocalServiceReply) -> Void)?
    private var session: URLSession?
    private var discovered = false

    func get(_ config: LocalServiceConfig, completion: @escaping (LocalServiceReply) -> Void) {
        let (resolved, failure) = config.discoveredEndpoint
        if let failure { completion(failure); return }
        discovered = !(config.discoveryFile ?? "").isEmpty
        guard let url = resolved, !config.marker.isEmpty,
              config.marker.utf8.count <= 256 else { completion(.unexpected); return }
        self.completion = completion
        self.marker = Data(config.marker.utf8)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2
        cfg.timeoutIntervalForResource = 3
        cfg.connectionProxyDictionary = [:]
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        self.session = session
        session.dataTask(with: url).resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        result = .unexpected
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard result == nil, (response as? HTTPURLResponse)?.statusCode == 200 else {
            result = .unexpected
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard result == nil else { return }
        bytes.append(data.prefix(Self.limit - bytes.count))
        if bytes.range(of: marker) != nil { result = .ready }
        else if bytes.count == Self.limit { result = .unexpected }
        if result != nil { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let reply: LocalServiceReply
        if let result { reply = result }
        else if let urlError = error as? URLError, urlError.code == .cannotConnectToHost { reply = discovered ? .unknown : .unavailable }
        else if error != nil { reply = .unknown }
        else { reply = .unexpected }
        bytes.removeAll()
        completion?(reply)
        completion = nil
        session.finishTasksAndInvalidate()
        self.session = nil
    }
}

// Intentionally independent from TunnelPulseGuard. A service is not killed
// when the tunnel disconnects or when the menu app quits. Track only our
// launches while the app lives. Stopping is only an explicit user action
// (LocalServiceProcess.stop), never implied by tunnel or app lifecycle.
final class LocalServiceLauncher {
    private var children: [(LocalServiceConfig, Process)] = []
    private let logLock = NSLock()
    private var output = Data()
    private var events: [String] = []
    private var lastProcess: Process?
    private var logPipe: Pipe?

    func diagnostic() -> String {
        logLock.lock()
        defer { logLock.unlock() }
        var lines = events
        if let child = lastProcess {
            lines.append(child.isRunning ? "PID \(child.processIdentifier) · in esecuzione" :
                         "PID \(child.processIdentifier) · uscita \(child.terminationStatus)")
        }
        let tail = String(decoding: output, as: UTF8.self)
        if !tail.isEmpty { lines.append(tail) }
        return lines.joined(separator: "\n")
    }

    var exited: Bool { lastProcess.map { !$0.isRunning } ?? false }

    private func appendOutput(_ data: Data) {
        logLock.lock()
        defer { logLock.unlock() }
        output.append(data)
        if output.count > 16_384 { output.removeFirst(output.count - 16_384) }
    }

    func launch(_ config: LocalServiceConfig) -> Bool {
        children.removeAll { !$0.1.isRunning }
        if let existing = children.first(where: { $0.0.sameCommand(as: config) }) { lastProcess = existing.1; return true }
        guard config.valid else { return false }
        lastProcess = nil
        let child = Process()
        child.executableURL = URL(fileURLWithPath: config.executable)
        child.arguments = config.arguments
        child.currentDirectoryURL = URL(fileURLWithPath: config.directory, isDirectory: true)
        child.environment = LocalServiceConfig.environment()
        child.standardInput = FileHandle.nullDevice
        // Keep only a bounded local startup tail, never tunnel or persist it.
        let pipe = Pipe()
        child.standardOutput = pipe
        child.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.appendOutput(data)
        }
        logLock.lock()
        output.removeAll()
        events = ["Avvio del servizio locale"]
        logLock.unlock()
        do {
            try child.run()
            lastProcess = child
            logPipe = pipe
            children.append((config, child))
            return true
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            logLock.lock()
            events.append("Impossibile avviare il processo")
            logLock.unlock()
            return false
        }
    }
}

enum LocalServicePhase: String {
    case disabled = "Disattivato"
    case unchecked = "Da verificare"
    case checking = "Verifica in corso"
    case starting = "In avvio"
    case ready = "Disponibile"
    case conflict = "Endpoint non corrispondente"
    case launchFailed = "Avvio non riuscito"
    case timeout = "Non raggiungibile"
    case stopping = "Arresto in corso"
    case stopped = "Arrestato"
}

// Explicit, user-confirmed stop. Only processes of the current user whose
// argv is exactly the configured command (optionally after one interpreter
// argument, as the kernel rewrites for shebang scripts) are signalled. No
// name/port based matching; the identity is rechecked before every signal.
enum LocalServiceProcess {
    static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctl(&mib, 2, &argmax, &size, nil, 0) == 0, argmax > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(argmax))
        mib = [CTL_KERN, KERN_PROCARGS2, pid]
        size = buffer.count
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        var index = 4
        while index < size && buffer[index] != 0 { index += 1 }
        while index < size && buffer[index] == 0 { index += 1 }
        var args: [String] = []
        while args.count < argc && index < size {
            let start = index
            while index < size && buffer[index] != 0 { index += 1 }
            args.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return args.count == argc ? args : nil
    }

    static func matches(_ argv: [String], _ config: LocalServiceConfig) -> Bool {
        let command = [config.executable] + config.arguments
        return argv == command || (argv.count == command.count + 1 && Array(argv.dropFirst()) == command)
    }

    static func isService(_ pid: pid_t, _ config: LocalServiceConfig) -> Bool {
        pid > 0 && pid != getpid() && arguments(of: pid).map { matches($0, config) } == true
    }

    static func find(_ config: LocalServiceConfig) -> [pid_t] {
        guard config.executable.hasPrefix("/") else { return [] }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        size += size / 4
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride)
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        return procs.prefix(size / stride).map { $0.kp_proc.p_pid }.filter { isService($0, config) }
    }

    // SIGTERM, then SIGKILL after the grace period only if the same command
    // still runs under that pid. Completion reports whether all are gone.
    static func stop(_ pids: [pid_t], _ config: LocalServiceConfig, grace: TimeInterval = 5,
                     queue: DispatchQueue = .main, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let targets = pids.filter { isService($0, config) }
            for pid in targets { kill(pid, SIGTERM) }
            let deadline = Date().addingTimeInterval(grace)
            var alive = targets
            while !alive.isEmpty && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.1)
                alive = alive.filter { isService($0, config) }
            }
            for pid in alive where isService(pid, config) { kill(pid, SIGKILL) }
            if !alive.isEmpty {
                let end = Date().addingTimeInterval(2)
                while !alive.isEmpty && Date() < end {
                    Thread.sleep(forTimeInterval: 0.1)
                    alive = alive.filter { isService($0, config) }
                }
            }
            queue.async { completion(alive.isEmpty) }
        }
    }
}

// Main-queue state machine, independently testable with synthetic probes.
// Cancelling invalidates callbacks and retries, not the launched application.
final class LocalServiceGate {
    typealias Probe = (LocalServiceConfig, @escaping (LocalServiceReply) -> Void) -> Void
    typealias Scheduler = (@escaping () -> Void) -> Void
    private let probe: Probe
    private let launch: (LocalServiceConfig) -> Bool
    private let schedule: Scheduler
    private let exited: () -> Bool
    private let now: () -> Date
    private var epoch = UUID()
    private var attempted = false

    init(probe: @escaping Probe, launch: @escaping (LocalServiceConfig) -> Bool,
         schedule: @escaping Scheduler = { action in DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: action) },
         now: @escaping () -> Date = Date.init, exited: @escaping () -> Bool = { false }) {
        self.probe = probe
        self.launch = launch
        self.schedule = schedule
        self.now = now
        self.exited = exited
    }

    func cancel() { epoch = UUID() }

    func prepare(_ config: LocalServiceConfig, progress: @escaping (LocalServicePhase) -> Void,
                 completion: @escaping (LocalServicePhase) -> Void) {
        cancel()
        attempted = false
        guard config.enabled else { completion(.disabled); return }
        guard config.valid else { completion(.launchFailed); return }
        let token = epoch
        let deadline = now().addingTimeInterval(TimeInterval(config.timeoutSeconds ?? 30))
        progress(.checking)
        check(config, token: token, deadline: deadline, progress: progress, completion: completion)
    }

    private func check(_ config: LocalServiceConfig, token: UUID, deadline: Date,
                       progress: @escaping (LocalServicePhase) -> Void,
                       completion: @escaping (LocalServicePhase) -> Void) {
        guard epoch == token else { return }
        guard now() < deadline else { completion(.timeout); return }
        probe(config) { [weak self] reply in
            guard let self, self.epoch == token else { return }
            if reply == .ready { completion(.ready); return }
            if reply == .unexpected { completion(.conflict); return }
            if self.attempted && self.exited() { completion(.launchFailed); return }
            if self.now() >= deadline { completion(.timeout); return }
            if reply == .unavailable && !self.attempted {
                self.attempted = true
                progress(.starting)
                guard self.launch(config) else { completion(.launchFailed); return }
            }
            self.schedule { [weak self] in
                self?.check(config, token: token, deadline: deadline, progress: progress, completion: completion)
            }
        }
    }
}
