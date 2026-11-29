// SPDX-License-Identifier: MIT
// AppleSMC discovery; only the experimental LEDPulse CLI build can enable its narrow LED command allowlist.
import Foundation
#if os(macOS)
import IOKit
import Darwin
#else
import Glibc
#endif

enum SMCError: Error, CustomStringConvertible {
    case invalid(String), transport(String), firmware(UInt8, UInt8), unsupported
    var description: String {
        switch self {
        case .invalid(let s): return s
        case .transport(let s): return s
        case .firmware(let result, let status):
            return String(format: "SMC result=0x%02x status=0x%02x", result, status)
        case .unsupported: return "AppleSMC transport requires macOS"
        }
    }
}

struct FourCC {
    static func encode(_ s: String) throws -> UInt32 {
        let bytes = Array(s.utf8)
        guard bytes.count == 4, bytes.allSatisfy({ (32...126).contains($0) }) else {
            throw SMCError.invalid("SMC keys must be exactly four printable ASCII bytes")
        }
        return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
    static func decode(_ n: UInt32) -> String {
        String(decoding: [24,16,8,0].map { UInt8(truncatingIfNeeded: n >> $0) }, as: UTF8.self)
    }
}

// Explicit offsets avoid relying on Swift struct padding for this private C ABI.
struct Packet {
    static let size = 80
    var bytes = [UInt8](repeating: 0, count: size)
    mutating func put(_ value: UInt32, at offset: Int) {
        for i in 0..<4 { bytes[offset+i] = UInt8(truncatingIfNeeded: value >> (8*i)) }
    }
    func get(_ offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | (UInt32(bytes[offset+$1]) << (8*$1)) }
    }
    static func request(command: UInt8, key: UInt32 = 0, size: UInt32 = 0, index: UInt32 = 0) -> Packet {
        var p = Packet()
        p.put(key, at: 0)
        p.put(size, at: 28)
        p.bytes[42] = command
        p.put(index, at: 44)
        return p
    }
    func check() throws {
        guard bytes[40] == 0 else { throw SMCError.firmware(bytes[40], bytes[41]) }
    }
}

protocol SMCTransport {
    func exchange(_ request: Packet) throws -> Packet
}

#if os(macOS)
final class AppleSMCTransport: SMCTransport {
    private let connection: io_connect_t
    private let ledExperiment: Bool
    init(ledExperiment: Bool = false) throws {
        #if LEDPULSE_EXPERIMENT
        self.ledExperiment = ledExperiment
        #else
        guard !ledExperiment else { throw SMCError.invalid("LED experiment unavailable in this build") }
        self.ledExperiment = false
        #endif
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw SMCError.transport("AppleSMC service not found") }
        defer { IOObjectRelease(service) }
        var c: io_connect_t = 0
        let result = IOServiceOpen(service, mach_task_self_, 0, &c)
        guard result == KERN_SUCCESS else {
            throw SMCError.transport(String(format: "IOServiceOpen: 0x%08x", UInt32(bitPattern: result)))
        }
        connection = c
    }
    deinit { IOServiceClose(connection) }
    func exchange(_ request: Packet) throws -> Packet {
        guard request.bytes.count == Packet.size else { throw SMCError.invalid("Invalid packet size") }
        let readOnly = [UInt8(5), 8, 9].contains(request.bytes[42])
        #if LEDPULSE_EXPERIMENT
        let permitted = ledExperiment && LEDWritePolicy.permits(request)
        #else
        let permitted = false
        #endif
        guard readOnly || permitted else {
            throw SMCError.invalid("SMC command not permitted")
        }
        var response = Packet()
        var responseSize = Packet.size
        let result = request.bytes.withUnsafeBytes { input in
            response.bytes.withUnsafeMutableBytes { output in
                IOConnectCallStructMethod(connection, 2, input.baseAddress, input.count,
                                          output.baseAddress, &responseSize)
            }
        }
        guard result == KERN_SUCCESS else {
            let code = UInt32(bitPattern: result)
            let detail = code == 0xe00002c1 ? " (kIOReturnNotPrivileged: driver denied privileges)" : ""
            throw SMCError.transport(String(format: "IOConnectCallStructMethod: 0x%08x", code) + detail)
        }
        guard responseSize == Packet.size else { throw SMCError.invalid("Unexpected SMC response length: \(responseSize)") }
        try response.check()
        return response
    }
}
#endif

struct KeyInfo: Codable {
    let key: String
    let type: String
    let size: Int
    let attributes: UInt8
}
struct Reading: Codable {
    let info: KeyInfo
    let hex: String
    let numeric: Double?
}
struct Candidate: Codable {
    let key: String
    let info: KeyInfo?
    let error: String?
}
struct Discovery: Codable {
    let model: String
    let os: String
    let keyCount: Int
    let candidates: [Candidate]
    let indexErrors: Int
}
struct SMC {
    let transport: SMCTransport
    func info(_ key: String) throws -> KeyInfo {
        let response = try transport.exchange(.request(command: 9, key: FourCC.encode(key)))
        try response.check()
        let n = response.get(28)
        guard n <= 32 else { throw SMCError.invalid("Unsupported payload length \(n)") }
        return KeyInfo(key: key, type: FourCC.decode(response.get(32)), size: Int(n), attributes: response.bytes[36])
    }
    func raw(_ info: KeyInfo) throws -> [UInt8] {
        guard (1...32).contains(info.size) else { throw SMCError.invalid("Unsupported payload size") }
        let response = try transport.exchange(.request(command: 5, key: FourCC.encode(info.key), size: UInt32(info.size)))
        try response.check()
        return Array(response.bytes[48..<(48+info.size)])
    }
    func read(_ key: String) throws -> Reading {
        let metadata = try info(key)
        let bytes = try raw(metadata)
        return Reading(info: metadata, hex: bytes.map { String(format: "%02x", $0) }.joined(),
                       numeric: Self.number(type: metadata.type, bytes: bytes))
    }
    func count() throws -> Int {
        let metadata = try info("#KEY")
        guard metadata.size == 4 else { throw SMCError.invalid("Unexpected #KEY size") }
        let bytes = try raw(metadata)
        let value = Int(bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        guard (1...16384).contains(value) else { throw SMCError.invalid("Unexpected key count \(value)") }
        return value
    }
    func key(at index: Int) throws -> String {
        guard (0..<16384).contains(index) else { throw SMCError.invalid("Index out of bounds") }
        let response = try transport.exchange(.request(command: 8, index: UInt32(index)))
        try response.check()
        let key = FourCC.decode(response.get(0))
        _ = try FourCC.encode(key)
        return key
    }
    static func number(type: String, bytes: [UInt8]) -> Double? {
        let n = bytes.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        switch (type, bytes.count) {
        case ("ui8 ", 1), ("flag", 1), ("ui16", 2), ("ui32", 4): return Double(n)
        case ("si8 ", 1): return Double(Int8(bitPattern: UInt8(n)))
        case ("si16", 2): return Double(Int16(bitPattern: UInt16(n)))
        case ("si32", 4): return Double(Int32(bitPattern: n))
        case ("sp78", 2): return Double(Int16(bitPattern: UInt16(n))) / 256
        case ("fpe2", 2): return Double(n) / 4
        case ("flt ", 4):
            let f = Float(bitPattern: n.byteSwapped)
            return f.isFinite ? Double(f) : nil
        default: return nil
        }
    }
    // Heuristics only. A matching name is NOT proof a key controls the status LED.
    static func candidate(_ key: String) -> Bool {
        let s = key.uppercased()
        return s.hasPrefix("L") || s.hasPrefix("MSL") || s.contains("LED") || s.contains("SIL")
    }
    func discover(model: String, os: String) throws -> Discovery {
        let total = try count()
        var keys = Set<String>()
        var errors = 0
        for index in 0..<total {
            do {
                let name = try key(at: index)
                if Self.candidate(name) { keys.insert(name) }
            } catch { errors += 1 }
        }
        let candidates = keys.sorted().map { key -> Candidate in
            do { return Candidate(key: key, info: try info(key), error: nil) }
            catch { return Candidate(key: key, info: nil, error: String(describing: error)) }
        }
        return Discovery(model: model, os: os, keyCount: total, candidates: candidates, indexErrors: errors)
    }
}


#if LEDPULSE_EXPERIMENT
// No generic write interface. Only known one-byte status-light function calls.
enum LEDWritePolicy {
    static func permits(_ p: Packet) -> Bool {
        guard p.bytes.count == Packet.size, p.bytes[42] == 6, p.get(28) == 1 else { return false }
        let key = FourCC.decode(p.get(0))
        guard (key == "LSOO" && p.bytes[48] <= 1) || (key == "LSRB" && p.bytes[48] == 1) else { return false }
        guard let encoded = try? FourCC.encode(key) else { return false }
        var canonical = Packet.request(command: 6, key: encoded, size: 1)
        canonical.bytes[48] = p.bytes[48]
        return canonical.bytes == p.bytes
    }
}
enum LEDAction {
    case off, on, restore
    func packet() throws -> Packet {
        let key = self == .restore ? "LSRB" : "LSOO"
        var p = Packet.request(command: 6, key: try FourCC.encode(key), size: 1)
        p.bytes[48] = self == .off ? 0 : 1
        guard LEDWritePolicy.permits(p) else { throw SMCError.invalid("Invalid LED action") }
        return p
    }
}
struct LEDExperiment {
    let smc: SMC
    func verifyProfile(model: String) throws {
        guard model == "Mac18,5" else { throw SMCError.invalid("Experimental profile supports Mac18,5 only") }
        for (key, attr) in [("LSOO", UInt8(80)), ("LSRB", UInt8(80)), ("LSOF", UInt8(128))] {
            let info = try smc.info(key)
            guard info.type == "flag", info.size == 1, info.attributes == attr else {
                throw SMCError.invalid("Unexpected LED metadata for \(key); no write attempted")
            }
        }
    }
    func isOff() throws -> Bool {
        let reading = try smc.read("LSOF")
        guard let n = reading.numeric, n == 0 || n == 1 else { throw SMCError.invalid("Unknown LSOF state") }
        return n == 1
    }
    func perform(_ action: LEDAction) throws {
        let response = try smc.transport.exchange(action.packet())
        try response.check()
    }
    // Require a working restore command before trying off. Always attempt restore
    // after an off request, including ambiguous transport failures.
    func test(model: String, wait: () -> Void, report: (String) -> Void) throws {
        try verifyProfile(model: model)
        guard try !isOff() else { throw SMCError.invalid("Start with the LED visibly on and LSOF=0") }
        try perform(.restore)
        guard try !isOff() else { throw SMCError.invalid("Restore preflight did not report LED on") }
        report("Restore preflight accepted. Attempting 5-second LED off test.")
        var testError: Error?
        do {
            try perform(.off)
            report("LSOF after off request: \(try isOff() ? 1 : 0)")
            wait()
        } catch { testError = error }
        do {
            try perform(.restore)
            guard try !isOff() else { throw SMCError.invalid("LSOF still reports off after restore") }
            report("Restore accepted; LSOF=0.")
        } catch {
            // Best-effort fallback to the original on state; automatic mode may
            // still need manual restore. Never claim restore if it failed.
            let restoreError = error
            do {
                try perform(.on)
                report("Fallback ON accepted; automatic behavior not confirmed.")
            } catch { report("Fallback ON failed: \(error)") }
            throw SMCError.invalid("Automatic restore failed: \(restoreError). Run led-restore --confirm locally.")
        }
        if let error = testError { throw error }
    }
}
#endif
