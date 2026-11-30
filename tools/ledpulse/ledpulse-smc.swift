struct MockTransport: SMCTransport {
    func exchange(_ request: Packet) throws -> Packet {
        var response = Packet()
        switch request.bytes[42] {
        case 9:
            let key = FourCC.decode(request.get(0))
            guard key == "#KEY" || key == "Labc" else { throw SMCError.firmware(0x84, 0) }
            response.put(key == "#KEY" ? 4 : 1, at: 28)
            response.put(try FourCC.encode(key == "#KEY" ? "ui32" : "ui8 "), at: 32)
            response.bytes[36] = 0x80
        case 5:
            if FourCC.decode(request.get(0)) == "#KEY" && request.get(28) == 4 {
                response.bytes[51] = 1
            } else if FourCC.decode(request.get(0)) == "Labc" && request.get(28) == 1 {
                response.bytes[48] = 42
            } else { throw SMCError.invalid("Bad mock request") }
        case 8:
            guard request.get(44) == 0 else { throw SMCError.invalid("Bad mock index") }
            response.put(try FourCC.encode("Labc"), at: 0)
        default: throw SMCError.invalid("Unexpected mock command")
        }
        return response
    }
}

func selfTest() throws {
    func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw SMCError.invalid("Test failed: \(message)") }
    }
    let key = try FourCC.encode("Labc")
    try require(key == 0x4c616263 && FourCC.decode(key) == "Labc", "FourCC")
    let p = Packet.request(command: 9, key: key, size: 4, index: 123)
    try require(p.bytes.count == 80 && Array(p.bytes[0..<4]) == [0x63,0x62,0x61,0x4c] &&
                p.bytes[42] == 9 && p.get(28) == 4 && p.get(44) == 123, "ABI")
    let smc = SMC(transport: MockTransport())
    let reading = try smc.read("Labc")
    try require(reading.numeric == 42 && reading.hex == "2a" && reading.info.attributes == 0x80, "Read")
    let scan = try smc.discover(model: "mock", os: "mock")
    try require(scan.keyCount == 1 && scan.candidates.first?.key == "Labc" && scan.indexErrors == 0, "Discovery")
    try require(SMC.number(type: "sp78", bytes: [0xff,0x80]) == -0.5, "Signed fixed point")
    try require(SMC.number(type: "flt ", bytes: [0,0,0x80,0x3f]) == 1, "Float")
    try require(SMC.number(type: "flt ", bytes: [0,0,0x80,0x7f]) == nil, "Nonfinite float")
    do {
        _ = try smc.info("MISS")
        throw SMCError.invalid("Missing key should fail")
    } catch SMCError.firmware(let result, _) {
        try require(result == 0x84, "Missing key")
    }
    #if LEDPULSE_EXPERIMENT
    try ledSelfTest()
    #if os(macOS)
    try require(LEDMode.night.action(hour: 21) == .restore, "Before night")
    try require(LEDMode.night.action(hour: 22) == .off, "Night start")
    try require(LEDMode.night.action(hour: 6) == .off, "Night end")
    try require(LEDMode.night.action(hour: 7) == .restore, "Day start")
    #endif
    #endif
    print("SMC protocol self-tests passed (mock transport; no hardware access)")
}

#if LEDPULSE_EXPERIMENT
final class MockLEDTransport: SMCTransport {
    var off = false
    var actions: [String] = []
    var failOff = false
    var failRestore = false
    var feedbackOverride: UInt8?
    var failFeedback = false
    func exchange(_ p: Packet) throws -> Packet {
        let key = FourCC.decode(p.get(0))
        var result = Packet()
        switch p.bytes[42] {
        case 9:
            guard ["LSOO", "LSRB", "LSOF"].contains(key) else { throw SMCError.invalid("Unexpected key") }
            result.put(1, at: 28)
            result.put(try FourCC.encode("flag"), at: 32)
            result.bytes[36] = key == "LSOF" ? 128 : 80
        case 5:
            guard key == "LSOF" else { throw SMCError.invalid("Unexpected read") }
            if failFeedback { throw SMCError.transport("Simulated feedback unavailable") }
            result.bytes[48] = feedbackOverride ?? (off ? 1 : 0)
        case 6:
            guard LEDWritePolicy.permits(p) else { throw SMCError.invalid("Rejected write") }
            actions.append("\(key):\(p.bytes[48])")
            if key == "LSRB" && failRestore && actions.count > 1 { throw SMCError.transport("Simulated restore failure") }
            off = key == "LSOO" && p.bytes[48] == 0
            if off && failOff { throw SMCError.transport("Simulated ambiguous failure") }
        default: throw SMCError.invalid("Unexpected command")
        }
        return result
    }
}
func ledSelfTest() throws {
    func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw SMCError.invalid("LED test failed: \(message)") }
    }
    var p = try LEDAction.off.packet()
    try require(LEDWritePolicy.permits(p), "off")
    p.put(try FourCC.encode("F0Ac"), at: 0)
    try require(!LEDWritePolicy.permits(p), "fan write must be rejected")
    p = try LEDAction.restore.packet()
    p.bytes[48] = 0
    try require(!LEDWritePolicy.permits(p), "unexpected restore payload")
    p = try LEDAction.off.packet()
    p.bytes[49] = 1
    try require(!LEDWritePolicy.permits(p), "noncanonical packet")
    let mock = MockLEDTransport()
    let led = LEDExperiment(smc: SMC(transport: mock))
    do {
        try led.test(model: "wrong", wait: {}, report: { _ in })
        throw SMCError.invalid("wrong model accepted")
    } catch { try require(mock.actions.isEmpty, "wrong model must never write") }
    try led.test(model: "Mac18,5", wait: {}, report: { _ in })
    try require(mock.actions == ["LSRB:1", "LSOO:0", "LSRB:1"] && !mock.off, "normal restore")
    for stale in [UInt8(0), UInt8(1)] {
        mock.actions = []; mock.feedbackOverride = stale
        try led.test(model: "Mac18,5", wait: {}, report: { _ in })
        try require(mock.actions == ["LSRB:1", "LSOO:0", "LSRB:1"] && !mock.off, "stale feedback does not trigger fallback")
    }
    mock.actions = []; mock.failFeedback = true
    try led.test(model: "Mac18,5", wait: {}, report: { _ in })
    try require(mock.actions == ["LSRB:1", "LSOO:0", "LSRB:1"], "unavailable feedback does not trigger fallback")
    mock.failFeedback = false; mock.feedbackOverride = nil
    mock.actions = []; mock.failOff = true
    var failed = false
    do { try led.test(model: "Mac18,5", wait: {}, report: { _ in }) }
    catch { failed = true }
    try require(failed && mock.actions == ["LSRB:1", "LSOO:0", "LSRB:1"] && !mock.off, "restore after ambiguous write error")
    mock.actions = []; mock.failOff = false; mock.failRestore = true; failed = false
    do { try led.test(model: "Mac18,5", wait: {}, report: { _ in }) }
    catch { failed = true }
    try require(failed && mock.actions == ["LSRB:1", "LSOO:0", "LSRB:1", "LSOO:1"], "actual restore failure triggers fallback")
}
#endif

func emit<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

#if os(macOS)
func sysctlText(_ name: String) -> String? {
    var count = 0
    guard sysctlbyname(name, nil, &count, nil, 0) == 0, (1...256).contains(count) else { return nil }
    var buffer = [CChar](repeating: 0, count: count)
    let result = buffer.withUnsafeMutableBytes { sysctlbyname(name, $0.baseAddress, &count, nil, 0) }
    guard result == 0, buffer.contains(0) else { return nil }
    return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
}
func hardwareModel() -> String { sysctlText("hw.model") ?? "unknown" }
#endif


#if os(macOS) && LEDPULSE_EXPERIMENT
enum LEDMode: String, CaseIterable {
    case auto, on, off, night
    func action(hour: Int) -> LEDAction {
        switch self {
        case .auto: return .restore
        case .on: return .on
        case .off: return .off
        case .night: return hour >= 22 || hour < 7 ? .off : .restore
        }
    }
}

struct LEDPolicy {
    static let directory = URL(fileURLWithPath: "/private/var/db/com.daniele.ledpulse", isDirectory: true)
    static let modeURL = directory.appendingPathComponent("mode")
    static let appliedURL = directory.appendingPathComponent("applied")
    static func mode() throws -> LEDMode {
        guard FileManager.default.fileExists(atPath: modeURL.path) else { return .auto }
        let text = try String(contentsOf: modeURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mode = LEDMode(rawValue: text) else { throw SMCError.invalid("Invalid installed LED policy") }
        return mode
    }
    static func store(_ text: String, at url: URL) throws {
        try Data((text + "\n").utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
    }
    static func withLock(_ body: () throws -> Void) throws {
        guard geteuid() == 0 else { throw SMCError.invalid("Root helper required. Install LEDPulse helper first.") }
        var st = stat()
        guard lstat(directory.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR,
              st.st_uid == 0, (st.st_mode & 0o022) == 0 else {
            throw SMCError.invalid("Root-owned policy directory missing or unsafe")
        }
        let fd = open(directory.appendingPathComponent("lock").path, O_CREAT | O_NOFOLLOW | O_RDWR, 0o600)
        guard fd >= 0 else { throw SMCError.invalid("Cannot open policy lock") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw SMCError.invalid("Cannot lock LED policy") }
        defer { _ = flock(fd, LOCK_UN) }
        try body()
    }
    static func apply(_ action: LEDAction, using led: LEDExperiment) throws {
        try led.verifyProfile(model: hardwareModel())
        try led.perform(action)
        // Driver acceptance is not physical confirmation. LSOF is diagnostic only.
    }
    static func marker(_ action: LEDAction) -> String? {
        guard let boot = sysctlText("kern.bootsessionuuid"), !boot.isEmpty else { return nil }
        return "\(boot):\(action)"
    }
    static func record(_ action: LEDAction) throws {
        if let value = marker(action) { try store(value, at: appliedURL) }
        else if FileManager.default.fileExists(atPath: appliedURL.path) {
            try FileManager.default.removeItem(at: appliedURL)
        }
    }
    static func set(_ desired: LEDMode) throws {
        try withLock {
            let previous = try mode()
            let hour = Calendar.current.component(.hour, from: Date())
            let led = LEDExperiment(smc: SMC(transport: try AppleSMCTransport(ledExperiment: true)))
            let action = desired.action(hour: hour)
            do {
                try apply(action, using: led)
                // Write the marker first, then commit the desired mode.
                try record(action)
                try store(desired.rawValue, at: modeURL)
            } catch {
                // A failed mode change must not leave the previous policy silently overridden.
                try? apply(previous.action(hour: hour), using: led)
                try? FileManager.default.removeItem(at: appliedURL)
                throw error
            }
            print("LED policy: \(desired.rawValue); request accepted; \(led.feedback()) (diagnostic only). Verify physical LED.")
        }
    }
    static func tick() throws {
        try withLock {
            let desired = try mode()
            // Auto hands control back to Apple, not a periodic forced-on request.
            guard desired != .auto else { return }
            let action = desired.action(hour: Calendar.current.component(.hour, from: Date()))
            let led = LEDExperiment(smc: SMC(transport: try AppleSMCTransport(ledExperiment: true)))
            try led.verifyProfile(model: hardwareModel())
            let previous = try? String(contentsOf: appliedURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            // Forced modes reassert every 60s because feedback cannot detect drift.
            // Daytime Night mode restores once per transition/boot, not every tick.
            if action == .restore, let current = marker(action), previous == current { return }
            try apply(action, using: led)
            try record(action)
        }
    }
}
#endif

func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["self-test"] { try selfTest(); return }
    if args.isEmpty || args == ["help"] || args == ["--help"] {
        print("Usage: ledpulse-smc self-test | discover | info KEY | read KEY | led-status | led-test --confirm | led-restore --confirm | led-policy | led-set auto|on|off|night | led-tick")
        return
    }
    #if os(macOS) && LEDPULSE_EXPERIMENT
    if args == ["led-policy"] {
        print(try LEDPolicy.mode().rawValue)
        return
    }
    if args.count == 2, args[0] == "led-set", let mode = LEDMode(rawValue: args[1]) {
        try LEDPolicy.set(mode)
        return
    }
    if args == ["led-tick"] {
        try LEDPolicy.tick()
        return
    }
    if args == ["led-status"] {
        let led = LEDExperiment(smc: SMC(transport: try AppleSMCTransport()))
        try led.verifyProfile(model: hardwareModel())
        print("\(led.feedback()) (diagnostic only; not a physical LED state)")
        return
    }
    if args == ["led-test", "--confirm"] || args == ["led-restore", "--confirm"] {
        let led = LEDExperiment(smc: SMC(transport: try AppleSMCTransport(ledExperiment: true)))
        if args[0] == "led-restore" {
            try led.verifyProfile(model: hardwareModel())
            try led.perform(.restore)
            print("Restore request accepted; \(led.feedback()). Verify the physical LED.")
            return
        }
        // Handle ordinary Ctrl-C / termination as an early wake, not a bypass
        // of restoration. SIGKILL, power loss, crash and firmware hang cannot
        // be handled by an in-process timer.
        let stop = DispatchSemaphore(value: 0)
        let oldInt = signal(SIGINT, SIG_IGN)
        let oldTerm = signal(SIGTERM, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global(qos: .userInitiated))
        let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global(qos: .userInitiated))
        interrupt.setEventHandler { stop.signal() }
        terminate.setEventHandler { stop.signal() }
        interrupt.resume(); terminate.resume()
        defer {
            interrupt.cancel(); terminate.cancel()
            _ = signal(SIGINT, oldInt); _ = signal(SIGTERM, oldTerm)
        }
        try led.test(model: hardwareModel(), wait: { _ = stop.wait(timeout: .now() + 5) },
                     report: { print($0); fflush(stdout) })
        return
    }
    #endif
    guard args == ["discover"] || (args.count == 2 && ["info", "read"].contains(args[0])) else {
        throw SMCError.invalid("Invalid command. Run ledpulse-smc --help.")
    }
    #if os(macOS)
    let smc = SMC(transport: try AppleSMCTransport())
    switch args[0] {
    case "discover": try emit(smc.discover(model: hardwareModel(), os: ProcessInfo.processInfo.operatingSystemVersionString))
    case "info": try emit(smc.info(args[1]))
    case "read": try emit(smc.read(args[1]))
    default: throw SMCError.invalid("Invalid command")
    }
    #else
    throw SMCError.unsupported
    #endif
}
do { try run() } catch {
    FileHandle.standardError.write(Data(("ledpulse-smc: \(error)\n").utf8))
    exit(1)
}
