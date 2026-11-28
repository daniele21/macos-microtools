import Foundation
import SQLite3

enum PowerSource: String, CaseIterable {
    case pstr = "PSTR", pdtr = "PDTR"
    var title: String { self == .pstr ? "PSTR · Internal total candidate" : "PDTR · DC input candidate" }
}
struct PowerReading {
    let time: Double
    let uptime: Double
    let watts: Double?
    init(time: Double, uptime: Double, watts: Double?) {
        self.time = time; self.uptime = uptime
        self.watts = watts.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }
}
struct PowerInterval {
    let seconds: Double
    let wh: Double?
    static func between(_ previous: PowerReading?, _ current: PowerReading, maxGap: Double = 15) -> PowerInterval {
        guard let old = previous, let a = old.watts, let b = current.watts else { return PowerInterval(seconds: 0, wh: nil) }
        let dt = current.uptime - old.uptime
        let wall = current.time - old.time
        guard dt.isFinite, wall.isFinite, dt > 0, dt <= maxGap, wall > 0, abs(wall - dt) <= 2 else {
            return PowerInterval(seconds: 0, wh: nil)
        }
        let wh = (a / 2 + b / 2) * dt / 3600
        guard wh.isFinite else { return PowerInterval(seconds: 0, wh: nil) }
        return PowerInterval(seconds: dt, wh: wh)
    }
}
struct PowerPoint {
    let time: Double
    let watts: Double?
    let minimum: Double?
    let maximum: Double?
    let energyWh: Double
    let coveredSeconds: Double
    let count: Int
}
struct PowerSummary {
    let minimum: Double?
    let maximum: Double?
    let energyWh: Double
    let coveredSeconds: Double
    let count: Int
    var average: Double? { coveredSeconds > 0 ? energyWh * 3600 / coveredSeconds : nil }
}

final class PowerStore {
    private var db: OpaquePointer?
    init(path: String) throws {
        let rc = sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK else {
            let error = failure("open")
            if let db = db { sqlite3_close(db) }; db = nil
            throw error
        }
        do {
            sqlite3_busy_timeout(db, 1000)
            try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
            try execute("""
                CREATE TABLE IF NOT EXISTS power_samples (
                    source TEXT NOT NULL, ts REAL NOT NULL, watts REAL,
                    covered_seconds REAL NOT NULL, energy_wh REAL,
                    PRIMARY KEY (source, ts)
                ) WITHOUT ROWID;
                """)
        } catch {
            if let db = db { sqlite3_close(db) }; db = nil
            throw error
        }
    }
    deinit { if let db = db { sqlite3_close(db) } }
    private func failure(_ operation: String) -> NSError {
        let message = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "SQLite unavailable"
        return NSError(domain: "PowerPulse", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(operation): \(message)"])
    }
    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure("write") }
    }
    private func rows(_ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        defer { if let stmt = stmt { sqlite3_finalize(stmt) } }
        guard rc == SQLITE_OK, let stmt = stmt else { throw failure("prepare") }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try body(stmt)
            case SQLITE_DONE: return
            default: throw failure("read")
            }
        }
    }
    private func nullable(_ stmt: OpaquePointer, _ col: Int32) -> Double? {
        sqlite3_column_type(stmt, col) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, col)
    }
    // All interpolated values are finite internal numeric values or a closed source enum.
    // Retains original samples indefinitely; no automatic deletion or downsampling.
    func append(source: PowerSource, reading: PowerReading, interval: PowerInterval) throws {
        guard reading.time.isFinite, reading.time >= 0, interval.seconds.isFinite, interval.seconds >= 0,
              interval.wh.map({ $0.isFinite && $0 >= 0 }) ?? true else { throw failure("invalid sample") }
        let w = reading.watts.map { String($0) } ?? "NULL"
        let e = interval.wh.map { String($0) } ?? "NULL"
        try execute("INSERT INTO power_samples VALUES ('\(source.rawValue)', \(reading.time), \(w), \(interval.seconds), \(e));")
    }
    private func filter(_ source: PowerSource, _ since: Double, _ until: Double) -> String {
        // Only app-generated ranges; nonfinite bounds become an empty range.
        guard since.isFinite, until.isFinite, since <= until else { return "0" }
        return "source='\(source.rawValue)' AND ts >= \(since) AND ts <= \(until)"
    }
    func points(source: PowerSource, since: Double, until: Double, bucket: Int) throws -> [PowerPoint] {
        let whereSQL = filter(source, since, until)
        let sql: String
        if bucket <= 0 {
            sql = "SELECT ts, watts, watts, watts, COALESCE(energy_wh,0), covered_seconds, CASE WHEN watts IS NULL THEN 0 ELSE 1 END FROM power_samples WHERE \(whereSQL) ORDER BY ts"
        } else {
            // Fixed UTC epoch-aligned buckets, not local calendar periods.
            sql = """
              SELECT CAST(ts / \(bucket) AS INTEGER) * \(bucket),
                CASE WHEN SUM(covered_seconds)>0 THEN SUM(energy_wh)*3600/SUM(covered_seconds) ELSE AVG(watts) END,
                MIN(watts), MAX(watts), COALESCE(SUM(energy_wh),0), SUM(covered_seconds), COUNT(watts)
              FROM power_samples WHERE \(whereSQL)
              GROUP BY 1 ORDER BY 1
              """
        }
        var result: [PowerPoint] = []
        try rows(sql) { s in
            result.append(PowerPoint(time: sqlite3_column_double(s,0), watts: self.nullable(s,1),
                minimum: self.nullable(s,2), maximum: self.nullable(s,3), energyWh: sqlite3_column_double(s,4),
                coveredSeconds: sqlite3_column_double(s,5), count: Int(sqlite3_column_int64(s,6))))
        }
        return result
    }
    func summary(source: PowerSource, since: Double, until: Double) throws -> PowerSummary {
        var result = PowerSummary(minimum: nil, maximum: nil, energyWh: 0, coveredSeconds: 0, count: 0)
        try rows("SELECT MIN(watts), MAX(watts), COALESCE(SUM(energy_wh),0), COALESCE(SUM(covered_seconds),0), COUNT(watts) FROM power_samples WHERE \(filter(source,since,until))") { s in
            result = PowerSummary(minimum: self.nullable(s,0), maximum: self.nullable(s,1),
                energyWh: sqlite3_column_double(s,2), coveredSeconds: sqlite3_column_double(s,3),
                count: Int(sqlite3_column_int64(s,4)))
        }
        return result
    }
    func exportRaw(source: PowerSource, since: Double, until: Double, to url: URL) throws {
        // Stream original rows (including missing samples) rather than loading the full history.
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw failure("create CSV") }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("timestamp_epoch_utc,source,watts,covered_seconds,energy_wh\n".utf8))
        try rows("SELECT ts, watts, covered_seconds, energy_wh FROM power_samples WHERE \(filter(source,since,until)) ORDER BY ts") { s in
            let ts = sqlite3_column_double(s,0)
            let w = self.nullable(s,1).map { String($0) } ?? ""
            let e = self.nullable(s,3).map { String($0) } ?? ""
            try handle.write(contentsOf: Data("\(ts),\(source.rawValue),\(w),\(sqlite3_column_double(s,2)),\(e)\n".utf8))
        }
    }
}

func powerStoreSelfTest() throws {
    func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "PowerPulseTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    let store = try PowerStore(path: ":memory:")
    let a = PowerReading(time: 100, uptime: 10, watts: 10)
    let b = PowerReading(time: 105, uptime: 15, watts: 30)
    let c = PowerReading(time: 110, uptime: 20, watts: nil)
    let d = PowerReading(time: 200, uptime: 110, watts: 20)
    let e = PowerReading(time: 205, uptime: 115, watts: 20)
    let i = PowerInterval.between(a,b)
    try check(abs((i.wh ?? -1) - 100.0/3600) < 1e-10, "trapezoid integration")
    try check(PowerInterval.between(a,d).wh == nil, "sleep gap")
    try check(PowerInterval.between(c,d).wh == nil, "missing sample")
    try check(PowerInterval.between(b,PowerReading(time: 1000, uptime: 20, watts: 10)).wh == nil, "wall clock jump")
    try check(PowerReading(time: 0, uptime: 0, watts: 0).watts == nil, "unverified zero")
    var old: PowerReading?
    for r in [a,b,c,d,e] {
        try store.append(source: .pstr, reading: r, interval: .between(old,r)); old = r
    }
    try store.append(source: .pdtr, reading: b, interval: i)
    let raw = try store.points(source: .pstr, since: 0, until: 300, bucket: 0)
    try check(raw.count == 5 && raw[2].watts == nil, "raw history and unavailable row")
    let agg = try store.points(source: .pstr, since: 0, until: 300, bucket: 60)
    try check(agg.count == 2 && agg[0].watts == 20 && agg[1].watts == 20, "aggregation and weighted average")
    let summary = try store.summary(source: .pstr, since: 0, until: 300)
    try check(summary.count == 4 && summary.coveredSeconds == 10 && abs(summary.energyWh - 200.0/3600) < 1e-10, "source isolation, energy and coverage")
    let empty = try store.summary(source: .pstr, since: 300, until: 400)
    try check(empty.average == nil && empty.count == 0, "empty history")
}
