import Foundation
import SQLite3

enum NetworkHistoryScope: String {
    case total, interface, application
}

enum NetworkHistoryGranularity: Int64, CaseIterable {
    case minute = 60
    case hour = 3600
    case day = 86400
}

struct NetworkHistoryDelta {
    let scope: NetworkHistoryScope
    let key: String
    let label: String
    let received: UInt64
    let sent: UInt64
}

struct NetworkHistorySample {
    let time: Date
    let deltas: [NetworkHistoryDelta]
}

struct NetworkHistoryTotal {
    let key: String
    let label: String
    let received: UInt64
    let sent: UInt64
}

struct NetworkHistoryPoint {
    let start: Date
    let received: UInt64
    let sent: UInt64
}

enum NetworkHistoryError: LocalizedError {
    case sqlite(String)
    case invalidSample(String)
    case unsupportedSchema(Int64)

    var errorDescription: String? {
        switch self {
        case .sqlite(let context): return "NetworkPulse history: \(context)"
        case .invalidSample(let message): return "Invalid network sample: \(message)"
        case .unsupportedSchema(let version): return "Unsupported NetworkPulse history schema \(version)"
        }
    }
}

/// Local byte-delta storage. All public operations are thread-safe and synchronous;
/// run them off the main thread. The three scopes are independent accounting
/// layers, not additive. Endpoint/domain information is deliberately never stored.
final class NetworkHistory {
    private var db: OpaquePointer?
    private let lock = NSLock()
    private static let schemaVersion: Int64 = 1
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private struct Cutoffs: Equatable {
        let minute: Int64
        let hour: Int64
        let day: Int64

        init(at epoch: Int64) {
            // Align boundaries to the next coarser tier, so tiers never overlap
            // when a range query combines minute, hour and day data.
            minute = NetworkHistory.bucket(epoch, size: 3600) - 7 * 86400
            hour = NetworkHistory.bucket(epoch, size: 86400) - 90 * 86400
            day = NetworkHistory.bucket(epoch, size: 86400) - 365 * 86400
        }

        func start(for granularity: NetworkHistoryGranularity) -> Int64 {
            switch granularity {
            case .minute: return minute
            case .hour: return hour
            case .day: return day
            }
        }
    }

    static func defaultURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/NetworkPulse", isDirectory: true)
            .appendingPathComponent("network.sqlite", isDirectory: false)
    }

    init(url: URL = NetworkHistory.defaultURL()) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        if !fm.fileExists(atPath: url.path) {
            // SQLite inherits permissions for its journal / WAL files from the
            // main database. Create it privately before opening it.
            guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw NetworkHistoryError.sqlite("Cannot create database")
            }
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let result = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK else {
            let error = sqliteError("Open database")
            close()
            throw error
        }
        do {
            try check(sqlite3_busy_timeout(db, 5000), "Set busy timeout")
            try execute("PRAGMA journal_mode=WAL")
            // NORMAL avoids an fsync every sample; committed records survive a
            // process crash, but a power failure may lose recent transactions.
            try execute("PRAGMA synchronous=NORMAL")
            try migrate()
        } catch {
            close()
            throw error
        }
    }

    deinit { close() }

    private func close() {
        if let db = db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    private static func epoch(_ date: Date, roundUp: Bool = false) throws -> Int64 {
        let value = date.timeIntervalSince1970.rounded(roundUp ? .up : .down)
        guard value >= 0, value <= 253402300799, let result = Int64(exactly: value) else {
            throw NetworkHistoryError.invalidSample("timestamp outside supported range")
        }
        return result
    }

    private static func bucket(_ epoch: Int64, size: Int64) -> Int64 {
        epoch / size * size
    }

    private func sqliteError(_ context: String) -> NetworkHistoryError {
        let detail = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "SQLite error"
        return .sqlite("\(context): \(detail)")
    }

    private func check(_ code: Int32, _ context: String) throws {
        guard code == SQLITE_OK else { throw sqliteError(context) }
    }

    private func execute(_ sql: String) throws {
        try check(sqlite3_exec(db, sql, nil, nil, nil), "Execute SQL")
    }

    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        let code = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        defer { if let stmt = stmt { sqlite3_finalize(stmt) } }
        try check(code, "Prepare SQL")
        guard let stmt = stmt else { throw sqliteError("Prepare empty statement") }
        return try body(stmt)
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: String) throws {
        try check(value.withCString { sqlite3_bind_text(stmt, index, $0, -1, Self.transient) }, "Bind text")
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: Int64) throws {
        try check(sqlite3_bind_int64(stmt, index, value), "Bind integer")
    }

    private func done(_ stmt: OpaquePointer) throws {
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw sqliteError("Write row") }
    }

    private func rows(_ stmt: OpaquePointer, _ body: () throws -> Void) throws {
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try body()
            case SQLITE_DONE: return
            default: throw sqliteError("Read rows")
            }
        }
    }

    private func string(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let text = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: text)
    }

    private func bytes(_ stmt: OpaquePointer, _ index: Int32) throws -> UInt64 {
        guard sqlite3_column_type(stmt, index) == SQLITE_INTEGER,
              let value = UInt64(exactly: sqlite3_column_int64(stmt, index)) else {
            throw NetworkHistoryError.invalidSample("stored byte value is not a non-negative integer")
        }
        return value
    }

    private func scalar(_ sql: String) throws -> Int64 {
        try statement(sql) { stmt in
            var value: Int64 = 0
            try rows(stmt) { value = sqlite3_column_int64(stmt, 0) }
            return value
        }
    }

    private func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func migrate() throws {
        try transaction {
            let version = try scalar("PRAGMA user_version")
            guard version <= Self.schemaVersion else {
                throw NetworkHistoryError.unsupportedSchema(version)
            }
            if version == 0 {
                try execute("""
                    CREATE TABLE IF NOT EXISTS network_history (
                        resolution INTEGER NOT NULL CHECK (resolution IN (60, 3600, 86400)),
                        bucket INTEGER NOT NULL,
                        scope TEXT NOT NULL CHECK (scope IN ('total','interface','application')),
                        key TEXT NOT NULL,
                        label TEXT NOT NULL,
                        received INTEGER NOT NULL CHECK (typeof(received) = 'integer' AND received >= 0),
                        sent INTEGER NOT NULL CHECK (typeof(sent) = 'integer' AND sent >= 0),
                        PRIMARY KEY (resolution, bucket, scope, key)
                    ) WITHOUT ROWID;
                    CREATE INDEX IF NOT EXISTS network_history_lookup
                        ON network_history(scope, resolution, key, bucket);
                    CREATE TABLE IF NOT EXISTS network_clock (
                        singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                        epoch INTEGER NOT NULL
                    );
                    INSERT OR IGNORE INTO network_clock VALUES (1, 0);
                    PRAGMA user_version=1;
                    """)
            }
        }
    }

    private func watermark() throws -> Int64 {
        try scalar("SELECT epoch FROM network_clock WHERE singleton = 1")
    }

    /// Attribute each delta to the UTC bucket containing its sample endpoint.
    /// No rate integration, interpolation, or estimates for missed samples.
    func record(at: Date, deltas: [NetworkHistoryDelta]) throws {
        try record([NetworkHistorySample(time: at, deltas: deltas)])
    }

    /// Batching avoids one SQLite transaction per interval when several sampled
    /// snapshots are ready. Each retains its original timestamp.
    func record(_ samples: [NetworkHistorySample]) throws {
        guard !samples.isEmpty else { return }
        let epochs = try samples.map { try Self.epoch($0.time) }
        lock.lock()
        defer { lock.unlock() }
        try transaction {
            let previous = try watermark()
            let newest = max(previous, epochs.max() ?? 0)
            let cutoffs = Cutoffs(at: newest)
            try statement("""
                INSERT INTO network_history (resolution, bucket, scope, key, label, received, sent)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(resolution, bucket, scope, key) DO UPDATE SET
                    label=excluded.label, received=received+excluded.received, sent=sent+excluded.sent
                """) { stmt in
                for (sample, epoch) in zip(samples, epochs) {
                    for delta in sample.deltas {
                        guard !delta.key.isEmpty, !delta.key.utf8.contains(0), !delta.label.utf8.contains(0),
                              let received = Int64(exactly: delta.received),
                              let sent = Int64(exactly: delta.sent) else {
                            throw NetworkHistoryError.invalidSample("invalid identity or byte count exceeds SQLite integer range")
                        }
                        // Retain measured zero for interface/overall coverage.
                        // Idle application rows needlessly grow the database.
                        if received == 0 && sent == 0 && delta.scope == .application { continue }
                        for granularity in NetworkHistoryGranularity.allCases {
                            let bucket = Self.bucket(epoch, size: granularity.rawValue)
                            guard bucket >= cutoffs.start(for: granularity) else { continue }
                            try check(sqlite3_reset(stmt), "Reset upsert")
                            try bind(stmt, 1, granularity.rawValue)
                            try bind(stmt, 2, bucket)
                            try bind(stmt, 3, delta.scope.rawValue)
                            try bind(stmt, 4, delta.key)
                            try bind(stmt, 5, delta.label)
                            try bind(stmt, 6, received)
                            try bind(stmt, 7, sent)
                            try done(stmt)
                        }
                    }
                }
            }
            if newest != previous {
                try statement("UPDATE network_clock SET epoch=? WHERE singleton=1") { stmt in
                    try bind(stmt, 1, newest)
                    try done(stmt)
                }
            }
            if cutoffs != Cutoffs(at: previous) {
                try statement("DELETE FROM network_history WHERE resolution=? AND bucket < ?") { stmt in
                    for granularity in NetworkHistoryGranularity.allCases {
                        try check(sqlite3_reset(stmt), "Reset retention query")
                        try bind(stmt, 1, granularity.rawValue)
                        try bind(stmt, 2, cutoffs.start(for: granularity))
                        try done(stmt)
                    }
                }
            }
        }
    }

    /// Whole retained buckets intersecting [since, until). At the boundary of
    /// older periods, day/hour granularity may include extra bytes outside the
    /// exact timestamps; callers should label the chosen time resolution.
    /// Disjoint tier boundaries ensure old and recent rollups never double count.
    func totals(scope: NetworkHistoryScope, since: Date, until: Date = Date()) throws -> [NetworkHistoryTotal] {
        guard since < until else { return [] }
        let begin = try Self.epoch(since)
        let end = try Self.epoch(until, roundUp: true)
        lock.lock()
        defer { lock.unlock() }
        let cutoffs = Cutoffs(at: try watermark())
        return try statement("""
            SELECT key, MAX(label), SUM(received), SUM(sent)
            FROM network_history
            WHERE scope=? AND bucket < ? AND bucket+resolution > ? AND (
                (resolution=60 AND bucket >= ?) OR
                (resolution=3600 AND bucket >= ? AND bucket < ?) OR
                (resolution=86400 AND bucket >= ? AND bucket < ?)
            )
            GROUP BY key ORDER BY SUM(received)+SUM(sent) DESC, key
            """) { stmt in
            try bind(stmt, 1, scope.rawValue)
            try bind(stmt, 2, end)
            try bind(stmt, 3, begin)
            try bind(stmt, 4, cutoffs.minute)
            try bind(stmt, 5, cutoffs.hour)
            try bind(stmt, 6, cutoffs.minute)
            try bind(stmt, 7, cutoffs.day)
            try bind(stmt, 8, cutoffs.hour)
            var output: [NetworkHistoryTotal] = []
            try rows(stmt) {
                output.append(.init(key: string(stmt, 0), label: string(stmt, 1),
                                    received: try bytes(stmt, 2), sent: try bytes(stmt, 3)))
            }
            return output
        }
    }

    /// Return the requested retained resolution, not a resampled approximation.
    /// Missing buckets are not silently represented as measured zero traffic.
    func series(scope: NetworkHistoryScope, key: String, since: Date, until: Date = Date(),
                granularity: NetworkHistoryGranularity) throws -> [NetworkHistoryPoint] {
        guard since < until else { return [] }
        let begin = try Self.epoch(since)
        let end = try Self.epoch(until, roundUp: true)
        lock.lock()
        defer { lock.unlock() }
        return try statement("""
            SELECT bucket, received, sent FROM network_history
            WHERE scope=? AND resolution=? AND key=? AND bucket < ? AND bucket+resolution > ?
            ORDER BY bucket
            """) { stmt in
            try bind(stmt, 1, scope.rawValue)
            try bind(stmt, 2, granularity.rawValue)
            try bind(stmt, 3, key)
            try bind(stmt, 4, end)
            try bind(stmt, 5, begin)
            var output: [NetworkHistoryPoint] = []
            try rows(stmt) {
                output.append(.init(start: Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 0))),
                                    received: try bytes(stmt, 1), sent: try bytes(stmt, 2)))
            }
            return output
        }
    }

    /// Removes accounting history. VACUUM and truncate WAL to reclaim disk space;
    /// this is not a secure erasure guarantee on copy-on-write filesystems.
    func clear() throws {
        lock.lock()
        defer { lock.unlock() }
        try transaction {
            try execute("DELETE FROM network_history; UPDATE network_clock SET epoch=0;")
        }
        try execute("VACUUM")
        try execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }
}
