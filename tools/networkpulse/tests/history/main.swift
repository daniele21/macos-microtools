import Foundation
import SQLite3

func expect(_ condition: Bool, _ message: String) {
    guard condition else { fatalError(message) }
}

func date(_ epoch: Int64) -> Date { Date(timeIntervalSince1970: Double(epoch)) }

let root = FileManager.default.temporaryDirectory.appendingPathComponent("networkpulse-tests-\(UUID().uuidString)")
let url = root.appendingPathComponent("network.sqlite")
defer { try? FileManager.default.removeItem(at: root) }

let day: Int64 = 86400
let base: Int64 = 20000 * day // midnight UTC, exact minute/hour/day alignment
let first = date(base + 61)
let second = date(base + 90)
let third = date(base + 121)
let end = date(base + day)
func delta(_ scope: NetworkHistoryScope = .total, _ key: String = "total", _ received: UInt64 = 10,
           _ sent: UInt64 = 3) -> NetworkHistoryDelta {
    .init(scope: scope, key: key, label: key, received: received, sent: sent)
}
func sum(_ history: NetworkHistory, scope: NetworkHistoryScope = .total, from: Date, until: Date) throws -> UInt64 {
    try history.totals(scope: scope, since: from, until: until).reduce(UInt64(0)) { $0 + $1.received }
}

do {
    let history = try NetworkHistory(url: url)
    try history.record(at: first, deltas: [delta(), delta(.interface, "en0"), delta(.application, "browser", 4, 2)])
    try history.record([
        .init(time: second, deltas: [delta(.total, "total", 20, 7), delta(.application, "browser", 5, 1)]),
        .init(time: third, deltas: [delta(.total, "total", 5, 8), delta(.application, "other", 1, 0)])
    ])

    let totals = try history.totals(scope: .total, since: date(base), until: end)
    expect(totals.count == 1 && totals[0].received == 35 && totals[0].sent == 18, "Overall bytes must not double count rollups")
    let app = try history.totals(scope: .application, since: date(base), until: end)
    expect(app.count == 2 && app[0].key == "browser" && app[0].received == 9 && app[0].sent == 3, "Process attribution must remain a separate accounting layer")
    let interface = try history.totals(scope: .interface, since: date(base), until: end)
    expect(interface.count == 1 && interface[0].received == 10, "Interface attribution must remain separate")
    let minute = try history.series(scope: .total, key: "total", since: date(base), until: end, granularity: .minute)
    expect(minute.count == 2 && minute[0].start == date(base + 60) && minute[0].received == 30 && minute[1].received == 5, "Minute buckets incorrect")
    let hour = try history.series(scope: .total, key: "total", since: date(base), until: end, granularity: .hour)
    expect(hour.count == 1 && hour[0].received == 35, "Hour buckets incorrect")
    let days = try history.series(scope: .total, key: "total", since: date(base), until: end, granularity: .day)
    expect(days.count == 1 && days[0].received == 35, "Day buckets incorrect")
    try history.record(at: date(base + 180), deltas: [delta(.total, "total", 0, 0), delta(.application, "idle", 0, 0)])
    let zero = try history.series(scope: .total, key: "total", since: date(base + 180), until: date(base + 240), granularity: .minute)
    expect(zero.count == 1 && zero[0].received == 0, "Measured zero must not be a missing overall bucket")

    // Failure in a later row must roll back earlier rows in the same transaction.
    do {
        try history.record(at: third, deltas: [delta(), delta(.application, "invalid", UInt64.max, 0)])
        fatalError("Expected integer range rejection")
    } catch {}
    let afterRollback = try sum(history, from: date(base), until: end)
    expect(afterRollback == 35, "Invalid delta must roll back entire sample")
    let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
    expect(mode?.intValue == 0o600, "History must be private")
}

// Reopen and verify persisted data and tier retention without double counting.
do {
    let history = try NetworkHistory(url: url)
    let reopened = try sum(history, from: date(base), until: end)
    expect(reopened == 35, "Committed history must survive reopening")
    let future = base + 100 * day
    try history.record([
        .init(time: date(base + 20 * day), deltas: [delta(.total, "total", 15, 2)]),
        .init(time: date(future), deltas: [delta(.total, "total", 25, 4)])
    ])
    for (granularity, count) in [(NetworkHistoryGranularity.minute, 1), (.hour, 2), (.day, 3)] {
        let retained = try history.series(scope: .total, key: "total", since: date(base),
                                          until: date(future + day), granularity: granularity)
        expect(retained.count == count, "Retention incorrect for \(granularity)")
    }
    let mixed = try sum(history, from: date(base), until: date(future + day))
    expect(mixed == 75, "Combined daily/hourly/minute total must not count bytes more than once")

    try history.record(at: date(base + 366 * day), deltas: [delta(.total, "total", 50, 0)])
    let oldest = try history.series(scope: .total, key: "total", since: date(base), until: date(base + day), granularity: .day)
    expect(oldest.isEmpty, "Rows older than daily retention not removed")
    // Late-arriving intervals outside the retained ranges must stay expired.
    try history.record(at: first, deltas: [delta(.total, "total", 100, 0)])
    let expired = try history.series(scope: .total, key: "total", since: date(base), until: date(base + day), granularity: .day)
    expect(expired.isEmpty, "Old intervals resurrected expired data")

    try history.clear()
    let cleared = try history.totals(scope: .total, since: date(base), until: date(base + 367 * day))
    expect(cleared.isEmpty, "Clear must remove all history")
    try history.record(at: first, deltas: [delta()])
    let fresh = try sum(history, from: date(base), until: end)
    expect(fresh == 10, "Clear must reset retention watermark")
}

// On a later incompatible schema the current binary must fail without rewriting it.
var db: OpaquePointer?
expect(sqlite3_open(url.path, &db) == SQLITE_OK, "Open DB for migration test")
expect(sqlite3_exec(db, "PRAGMA user_version=999", nil, nil, nil) == SQLITE_OK, "Set future schema")
sqlite3_close(db)
do {
    _ = try NetworkHistory(url: url)
    fatalError("Unexpected successful open of incompatible schema")
} catch NetworkHistoryError.unsupportedSchema(let version) {
    expect(version == 999, "Unexpected schema version")
}

print("NetworkPulse SQLite scope, rollup, retention, private storage, atomicity, clear, reopen and schema tests passed")
