import Foundation

struct NetworkBytes: Equatable {
    let received: UInt64
    let sent: UInt64
    static let zero = Self(received: 0, sent: 0)

    func adding(_ other: Self) -> Self {
        func sum(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
            let (value, overflow) = lhs.addingReportingOverflow(rhs)
            return overflow ? .max : value
        }
        return .init(received: sum(received, other.received), sent: sum(sent, other.sent))
    }

    // Darwin's if_data ABI exposes 32-bit byte counters. Recognize only plausible
    // wraps (otherwise a decrease may indicate an interface reset).
    func delta(from old: Self, wraps32: Bool = false) -> Self? {
        func difference(_ current: UInt64, _ previous: UInt64) -> UInt64? {
            if current >= previous { return current - previous }
            let modulus = UInt64(UInt32.max) + 1
            if wraps32 && previous >= modulus * 3 / 4 && previous < modulus && current < modulus / 4 {
                return (modulus - previous) + current
            }
            return nil
        }
        guard let received = difference(received, old.received),
              let sent = difference(sent, old.sent) else { return nil }
        return .init(received: received, sent: sent)
    }
}

struct NetworkRate: Equatable {
    let download: Double
    let upload: Double
    init(download: Double, upload: Double) { self.download = download; self.upload = upload }
    init(bytes: NetworkBytes, seconds: TimeInterval) {
        download = Double(bytes.received) / seconds
        upload = Double(bytes.sent) / seconds
    }
    static let zero = Self(download: 0, upload: 0)
}

// Decimal byte/s labels bounded to five characters, independent of locale.
// A missing sample is not zero. Promote at rounding boundaries rather than
// showing e.g. 1000K, and keep extreme values within the reserved glyph slot.
enum NetworkMenuRate {
    static func label(_ rate: Double?) -> String {
        guard var amount = rate, amount.isFinite, amount >= 0 else { return "—" }
        let units = ["B", "K", "M", "G", "T", "P", "E"]
        var index = 0
        while amount >= 999.5 && index < units.count - 1 { amount /= 1000; index += 1 }
        if amount >= 999.5 { return "999E+" }
        let tenths = Int((amount * 10).rounded())
        let number = index > 0 && tenths < 1000
            ? "\(tenths / 10).\(tenths % 10)" : String(Int(amount.rounded()))
        return number + units[index]
    }
    static func lines(_ rate: NetworkRate?, combined: Bool = false) -> [String] {
        func row(_ direction: String, _ amount: Double?) -> String {
            let value = label(amount)
            return direction + " " + String(repeating: " ", count: max(0, 5 - value.count)) + value
        }
        if combined { return [row("↕", rate.map { $0.download + $0.upload })] }
        return [row("↓", rate?.download), row("↑", rate?.upload)]
    }
}

enum NetworkInterfaceKind: String {
    case physical, tunnel, virtual, loopback
    static func classify(_ name: String) -> Self {
        if name.hasPrefix("lo") { return .loopback }
        if ["utun", "ipsec", "tun", "tap", "ppp", "gif", "stf"].contains(where: { name.hasPrefix($0) }) { return .tunnel }
        if name.hasPrefix("en") || name.hasPrefix("pdp_ip") { return .physical }
        return .virtual
    }
}

struct NetworkInterface {
    let name: String
    let kind: NetworkInterfaceKind
    let bytes: NetworkBytes
    var wraps32: Bool = false
}

struct NetworkTraffic: Equatable {
    let name: String
    let bytes: NetworkBytes
    let rate: NetworkRate
}

struct NetworkProcess {
    // id must be unique for a process lifetime, not merely its PID/name.
    let id: String
    let name: String
    let pid: Int32
    let bytes: NetworkBytes
}

enum NetworkScope: String { case local = "LAN / local", internet = "Internet / non-local", unknown = "Unknown" }

struct NetworkConnection: Equatable {
    let id: String
    let process: String
    let pid: Int32
    let proto: String
    let local: String
    let remote: String
    let state: String
    let scope: NetworkScope

    // lsof -nP supplies numeric addresses. No DNS queries are made. RFC1918,
    // link-local, loopback and IPv6 unique-local are local address scopes, not
    // proof that a remote private endpoint is on the physical LAN (e.g. VPN).
    static func classify(remote: String) -> NetworkScope {
        let address: String
        if remote.hasPrefix("["), let close = remote.firstIndex(of: "]") {
            address = String(remote[remote.index(after: remote.startIndex)..<close]).lowercased()
        } else if let colon = remote.lastIndex(of: ":") {
            address = String(remote[..<colon]).lowercased()
        } else { return .unknown }
        let host = address.split(separator: "%", maxSplits: 1).first.map(String.init) ?? address
        if host.hasPrefix("::ffff:") { return classify(remote: String(host.dropFirst(7)) + ":0") }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) {
            let ip = parts.compactMap { UInt8($0) }
            if ip[0] == 0 || ip[0] >= 224 { return .unknown }
            if ip[0] == 10 || ip[0] == 127 || (ip[0] == 169 && ip[1] == 254) ||
               (ip[0] == 172 && (16...31).contains(ip[1])) || (ip[0] == 192 && ip[1] == 168) ||
               (ip[0] == 100 && (64...127).contains(ip[1])) { return .local }
            return .internet
        }
        if host == "::" || host.hasPrefix("ff") { return .unknown }
        if host == "::1" || host.hasPrefix("fc") || host.hasPrefix("fd") ||
           ["fe8", "fe9", "fea", "feb"].contains(where: { host.hasPrefix($0) }) { return .local }
        if host.contains(":"), host.first == "2" || host.first == "3" { return .internet }
        return .unknown
    }
}

struct NetworkSnapshot {
    let time: Date
    let total: NetworkTraffic?
    let interfaces: [NetworkTraffic]
    let processes: [NetworkTraffic]
    let connections: [NetworkConnection]?
    let interfaceStatus: String?
    let processStatus: String?
    let connectionStatus: String?
}

// State is deliberately confined to a serial sampling queue by the caller.
// A missing interface is removed from the baseline immediately; a newly present
// interface/process seeds only, never emits its lifetime cumulative counters.
struct InterfaceDeltas {
    private var baseline = [String: NetworkInterface]()
    private var previousTime: TimeInterval?
    mutating func reset() { baseline = [:]; previousTime = nil }

    mutating func sample(_ interfaces: [NetworkInterface], uptime: TimeInterval) -> (total: NetworkTraffic?, interfaces: [NetworkTraffic]) {
        let previous = baseline
        let priorTime = previousTime
        baseline = Dictionary(interfaces.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        previousTime = uptime
        guard let priorTime = priorTime, uptime > priorTime, uptime - priorTime <= 10 else { return (nil, []) }
        let seconds = uptime - priorTime
        var rows: [NetworkTraffic] = []
        var total = NetworkBytes.zero
        var physicalCount = 0
        for item in baseline.values.sorted(by: { $0.name < $1.name }) {
            guard let old = previous[item.name], item.kind == old.kind, item.wraps32 == old.wraps32,
                  let delta = item.bytes.delta(from: old.bytes, wraps32: item.wraps32) else { continue }
            rows.append(.init(name: item.name, bytes: delta, rate: .init(bytes: delta, seconds: seconds)))
            // Count physical links only, so tunneled bytes are not counted twice.
            if item.kind == .physical { total = total.adding(delta); physicalCount += 1 }
        }
        return (physicalCount == 0 ? nil : .init(name: "Physical links", bytes: total, rate: .init(bytes: total, seconds: seconds)), rows)
    }
}

struct ProcessDeltas {
    private var previous = [String: NetworkProcess]()
    private var previousTime: TimeInterval?
    mutating func reset() { previous = [:]; previousTime = nil }

    mutating func sample(_ processes: [NetworkProcess], uptime: TimeInterval) -> [NetworkTraffic] {
        let old = previous
        let priorTime = previousTime
        previous = Dictionary(processes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        previousTime = uptime
        guard let priorTime = priorTime, uptime > priorTime, uptime - priorTime <= 15 else { return [] }
        var totals = [String: NetworkBytes]()
        for process in previous.values {
            guard let previous = old[process.id], previous.name == process.name,
                  let delta = process.bytes.delta(from: previous.bytes) else { continue }
            totals[process.name] = (totals[process.name] ?? .zero).adding(delta)
        }
        return totals.map { name, bytes in
            NetworkTraffic(name: name, bytes: bytes, rate: .init(bytes: bytes, seconds: uptime - priorTime))
        }.sorted {
            let a = $0.rate.download + $0.rate.upload, b = $1.rate.download + $1.rate.upload
            return a == b ? $0.name < $1.name : a > b
        }
    }
}

struct NettopRow: Equatable {
    let pid: Int32
    let name: String
    let bytes: NetworkBytes
}

enum NetworkParse {
    // Support commas inside quoted process names, empty header columns, and CRLF.
    static func csv(_ line: String) -> [String] {
        var out: [String] = [], field = "", quoted = false
        var i = line.startIndex
        while i < line.endIndex {
            let character = line[i]
            let next = line.index(after: i)
            if character == "\"" {
                if quoted && next < line.endIndex && line[next] == "\"" {
                    field.append("\""); i = line.index(after: next); continue
                }
                quoted.toggle()
            } else if character == "," && !quoted { out.append(field); field = "" }
            else { field.append(character) }
            i = next
        }
        out.append(field)
        return out
    }

    // nettop -P -L 1 -n -x -J bytes_in,bytes_out; header order may change.
    // nil denotes unsupported/missing schema, distinct from an empty valid sample.
    static func nettop(_ output: String) -> [NettopRow]? {
        var indexes: (name: Int, received: Int, sent: Int)?
        var result: [NettopRow] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            let fields = csv(String(raw)).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let received = fields.firstIndex(of: "bytes_in"), let sent = fields.firstIndex(of: "bytes_out") {
                let name = fields.firstIndex(of: "process") ?? fields.firstIndex(of: "") ?? 1
                indexes = (name, received, sent)
                continue
            }
            guard let columns = indexes, fields.count > max(columns.name, max(columns.received, columns.sent)),
                  let dot = fields[columns.name].lastIndex(of: "."),
                  let pid = Int32(fields[columns.name][fields[columns.name].index(after: dot)...]), pid > 0 else { continue }
            guard let received = UInt64(fields[columns.received]), let sent = UInt64(fields[columns.sent]) else { return nil }
            let name = String(fields[columns.name][..<dot])
            guard !name.isEmpty else { continue }
            result.append(.init(pid: pid, name: name, bytes: .init(received: received, sent: sent)))
        }
        return indexes == nil ? nil : result
    }

    // lsof field-mode: process fields p,c; file fields f,P,n,T. Flush on
    // each new descriptor or process; ignore listeners/unconnected UDP.
    static func lsof(_ output: String) -> [NetworkConnection] {
        var result: [NetworkConnection] = []
        var pid: Int32 = 0, process = "", descriptor = "", proto = "", endpoint = "", state = ""
        func flush() {
            guard pid > 0, !process.isEmpty, !descriptor.isEmpty,
                  let arrow = endpoint.range(of: "->") else { return }
            let local = String(endpoint[..<arrow.lowerBound]), remote = String(endpoint[arrow.upperBound...])
            guard !local.isEmpty, !remote.isEmpty else { return }
            result.append(.init(id: "\(pid):\(descriptor):\(local)->\(remote)", process: process, pid: pid,
                                proto: proto, local: local, remote: remote, state: state,
                                scope: NetworkConnection.classify(remote: remote)))
        }
        func clearFile() { descriptor = ""; proto = ""; endpoint = ""; state = "" }
        for raw in output.split(whereSeparator: \.isNewline) {
            guard let field = raw.first else { continue }
            let value = String(raw.dropFirst())
            switch field {
            case "p": flush(); clearFile(); pid = Int32(value) ?? 0; process = ""
            case "c": process = value
            case "f": flush(); clearFile(); descriptor = value
            case "P": proto = value
            case "n": endpoint = value
            case "T": if value.hasPrefix("ST=") { state = String(value.dropFirst(3)) }
            default: break
            }
        }
        flush()
        return result
    }
}
