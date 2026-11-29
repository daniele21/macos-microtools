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
    #endif
    print("SMC protocol self-tests passed (mock transport; no hardware access)")
}

#if LEDPULSE_EXPERIMENT
final class MockLEDTransport: SMCTransport {
    var off = false
    var actions: [String] = []
    var failOff = false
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
            result.bytes[48] = off ? 1 : 0
        case 6:
            guard LEDWritePolicy.permits(p) else { throw SMCError.invalid("Rejected write") }
            actions.append("\(key):\(p.bytes[48])")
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
    mock.actions = []; mock.failOff = true
    var failed = false
    do { try led.test(model: "Mac18,5", wait: {}, report: { _ in }) }
    catch { failed = true }
    try require(failed && mock.actions == ["LSRB:1", "LSOO:0", "LSRB:1"] && !mock.off, "restore after ambiguous write error")
}
#endif

func emit<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

#if os(macOS)
func hardwareModel() -> String {
    var count = 0
    guard sysctlbyname("hw.model", nil, &count, nil, 0) == 0, (1...256).contains(count) else { return "unknown" }
    var buffer = [CChar](repeating: 0, count: count)
    let result = buffer.withUnsafeMutableBytes { sysctlbyname("hw.model", $0.baseAddress, &count, nil, 0) }
    guard result == 0, buffer.contains(0) else { return "unknown" }
    return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
}
#endif

func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["self-test"] { try selfTest(); return }
    if args.isEmpty || args == ["help"] || args == ["--help"] {
        print("Usage: ledpulse-smc self-test | discover | info KEY | read KEY | led-status | led-test --confirm | led-restore --confirm")
        return
    }
    #if os(macOS) && LEDPULSE_EXPERIMENT
    if args == ["led-status"] {
        let led = LEDExperiment(smc: SMC(transport: try AppleSMCTransport()))
        try led.verifyProfile(model: hardwareModel())
        print("LSOF: \(try led.isOff() ? 1 : 0) (1=off, experimental interpretation)")
        return
    }
    if args == ["led-test", "--confirm"] || args == ["led-restore", "--confirm"] {
        let led = LEDExperiment(smc: SMC(transport: try AppleSMCTransport(ledExperiment: true)))
        if args[0] == "led-restore" {
            try led.verifyProfile(model: hardwareModel())
            try led.perform(.restore)
            print("Restore request accepted; LSOF=\(try led.isOff() ? 1 : 0). Verify the physical LED.")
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
