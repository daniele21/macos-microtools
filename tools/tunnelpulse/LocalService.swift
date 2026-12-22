import Foundation

// Local operator configuration only; never supplied by a tunnel request.
// No shell expansion, remote URLs, secrets, or automatic login launch.
struct LocalServiceConfig: Codable, Equatable {
    var enabled: Bool
    var executable: String
    var arguments: [String]
    var directory: String
    var endpoint: String
    var marker: String

    static func suggested(profile: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> Self {
        if profile == "pausio" {
            let repo = home + "/Projects/pausio"
            return Self(enabled: false, executable: repo + "/.venv/bin/pausio",
                        arguments: ["studio", "--port", "8765", "--no-open"],
                        directory: repo, endpoint: "http://127.0.0.1:8765/",
                        marker: "Studio · Pausio")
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

    private static func clean(_ value: String, limit: Int) -> Bool {
        value.utf8.count <= limit && !value.contains("\u{0}") && !value.contains("\n") && !value.contains("\r")
    }

    var valid: Bool {
        guard executable.hasPrefix("/"), Self.clean(executable, limit: 4096),
              FileManager.default.isExecutableFile(atPath: executable),
              arguments.count <= 64, arguments.allSatisfy({ Self.clean($0, limit: 4096) }),
              directory.hasPrefix("/"), Self.clean(directory, limit: 4096),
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

    func get(_ config: LocalServiceConfig, completion: @escaping (LocalServiceReply) -> Void) {
        guard let url = config.readinessURL, !config.marker.isEmpty,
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
        else if let urlError = error as? URLError, urlError.code == .cannotConnectToHost { reply = .unavailable }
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
// launches while the app lives; never adopt/terminate an existing service.
final class LocalServiceLauncher {
    private var children: [(LocalServiceConfig, Process)] = []

    func launch(_ config: LocalServiceConfig) -> Bool {
        children.removeAll { !$0.1.isRunning }
        if children.contains(where: { $0.0.sameCommand(as: config) }) { return true }
        guard config.valid else { return false }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: config.executable)
        child.arguments = config.arguments
        child.currentDirectoryURL = URL(fileURLWithPath: config.directory, isDirectory: true)
        child.environment = LocalServiceConfig.environment()
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        do { try child.run(); children.append((config, child)); return true }
        catch { return false }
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
}

// Main-queue state machine, independently testable with synthetic probes.
// Cancelling invalidates callbacks and retries, not the launched application.
final class LocalServiceGate {
    typealias Probe = (LocalServiceConfig, @escaping (LocalServiceReply) -> Void) -> Void
    typealias Scheduler = (@escaping () -> Void) -> Void
    private let probe: Probe
    private let launch: (LocalServiceConfig) -> Bool
    private let schedule: Scheduler
    private let now: () -> Date
    private var epoch = UUID()
    private var attempted = false

    init(probe: @escaping Probe, launch: @escaping (LocalServiceConfig) -> Bool,
         schedule: @escaping Scheduler = { action in DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: action) },
         now: @escaping () -> Date = Date.init) {
        self.probe = probe
        self.launch = launch
        self.schedule = schedule
        self.now = now
    }

    func cancel() { epoch = UUID() }

    func prepare(_ config: LocalServiceConfig, progress: @escaping (LocalServicePhase) -> Void,
                 completion: @escaping (LocalServicePhase) -> Void) {
        cancel()
        attempted = false
        guard config.enabled else { completion(.disabled); return }
        guard config.valid else { completion(.launchFailed); return }
        let token = epoch
        let deadline = now().addingTimeInterval(30)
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
