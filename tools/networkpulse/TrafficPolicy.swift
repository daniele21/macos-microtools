import Foundation

// No persistent policy file. Both the absolute expiry and a short provider-side
// lease must be valid; a UI crash, reboot or missing heartbeat releases caps.
struct TrafficLimit: Codable, Equatable {
    let appID: String
    let download: Int? // decimal bytes/s, nil = unrestricted
    let upload: Int?
    let expires: Date
    static let minimum = 100_000
    static let maximum = 1_000_000_000
    static let maximumDuration: TimeInterval = 7200
    func valid(at now: Date) -> Bool {
        !appID.isEmpty && appID.utf8.count <= 256 && !appID.hasPrefix("com.daniele.networkpulse") &&
        (download != nil || upload != nil) && [download, upload].compactMap { $0 }.allSatisfy { (Self.minimum...Self.maximum).contains($0) } &&
        expires > now && expires.timeIntervalSince(now) <= Self.maximumDuration + 1
    }
}
struct TrafficPolicyMessage: Codable {
    let issued: Date
    let rules: [TrafficLimit]
}
struct TrafficPolicyReply: Codable {
    let accepted: Bool
    let active: Int
}
enum TrafficDirection: Hashable { case download, upload }

// Called on the provider's serial queue. Pacing is aggregate per app/direction,
// not per connection. Only one bounded chunk is granted per interval; other
// connections retry without reserving future bandwidth or blocking a thread.
struct TrafficPolicyEngine {
    static let lease: TimeInterval = 8
    static let chunk = 16 * 1024
    private var rules: [String: TrafficLimit] = [:]
    private var leaseUntil: TimeInterval = 0
    private var deadlines: [String: TimeInterval] = [:]
    private struct Key: Hashable { let app: String; let direction: TrafficDirection }
    private var next: [Key: TimeInterval] = [:]
    mutating func replace(_ message: TrafficPolicyMessage, now: Date, uptime: TimeInterval) -> Bool {
        guard abs(now.timeIntervalSince(message.issued)) <= 4, message.rules.count <= 32,
              Set(message.rules.map(\.appID)).count == message.rules.count,
              message.rules.allSatisfy({ $0.valid(at: now) }) else { return false }
        let incoming = Dictionary(uniqueKeysWithValues: message.rules.map { ($0.appID, $0) })
        next = next.filter { key, _ in rules[key.app] == incoming[key.app] && incoming[key.app] != nil }
        deadlines = incoming.mapValues { rule in
            if rules[rule.appID] == rule, let deadline = deadlines[rule.appID] { return deadline }
            return uptime + rule.expires.timeIntervalSince(now)
        }
        rules = incoming; leaseUntil = uptime + Self.lease
        return true
    }
    mutating func prune(now: Date, uptime: TimeInterval) {
        if uptime >= leaseUntil { clear(); return }
        next = next.filter { key, _ in
            (rules[key.app]?.expires ?? .distantPast) > now && uptime < (deadlines[key.app] ?? 0)
        }
    }
    mutating func active(app: String, now: Date, uptime: TimeInterval) -> Bool {
        prune(now: now, uptime: uptime); return (rules[app]?.expires ?? .distantPast) > now && uptime < (deadlines[app] ?? 0)
    }
    mutating func delay(app: String, direction: TrafficDirection, bytes: Int, now: Date, uptime: TimeInterval) -> TimeInterval {
        guard active(app: app, now: now, uptime: uptime) else { return 0 }
        guard let rule = rules[app], let rate = (direction == .download ? rule.download : rule.upload) else { return 0 }
        guard bytes > 0 && bytes <= Self.chunk else { return 0.05 }
        let key = Key(app: app, direction: direction)
        let wait = (next[key] ?? 0) - uptime
        if wait > 0 { return wait }
        next[key] = uptime + Double(bytes) / Double(rate)
        return 0
    }
    mutating func grant(app: String, direction: TrafficDirection, bytes: Int, now: Date, uptime: TimeInterval) -> Bool {
        delay(app: app, direction: direction, bytes: bytes, now: now, uptime: uptime) == 0
    }
    mutating func clear() { rules.removeAll(); deadlines.removeAll(); next.removeAll(); leaseUntil = 0 }
}
