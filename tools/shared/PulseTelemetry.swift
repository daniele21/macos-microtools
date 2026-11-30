import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// All producers use the same local, versioned, content-free event envelope.
struct PulseTelemetryRecord: Codable {
    let schema: Int
    let timestamp: Date
    let source: String
    let metrics: [String: Double]
    let state: String?
    var session: String? = nil
}
enum PulseTelemetry {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/PulseHub/telemetry", isDirectory: true)
    private static let queue = DispatchQueue(label: "pulse.telemetry.writer", qos: .utility)
    private static var last: [String: TimeInterval] = [:]
    private static var lastState: [String: String] = [:]
    static func record(_ source: String, metrics: [String: Double?], state: String? = nil,
                       interval: TimeInterval = 15, at: Date = Date(), session: String? = nil) {
        let values = metrics.compactMapValues { $0.flatMap { $0.isFinite ? $0 : nil } }
        let uptime = ProcessInfo.processInfo.systemUptime
        queue.async {
            let status = state ?? ""
            if lastState[source] == status, let previous = last[source], uptime - previous < interval { return }
            do {
                try append(PulseTelemetryRecord(schema: 1, timestamp: at, source: source, metrics: values, state: state, session: session))
                last[source] = uptime; lastState[source] = status
            } catch {
                // A failed write must never block or terminate a monitor.
                if last[source] == nil || uptime - (last[source] ?? 0) >= 60 {
                    FileHandle.standardError.write(Data("PulseTelemetry: write failed for \(source)\n".utf8))
                    last[source] = uptime; lastState[source] = status
                }
            }
        }
    }
    static func append(_ record: PulseTelemetryRecord, root: URL = directory) throws {
        guard !record.source.isEmpty, record.source.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: record.timestamp)
        let folder = root.appendingPathComponent(record.source, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(day + ".jsonl")
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(record); data.append(10)
        let fd = open(url.path, O_RDWR | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        defer { flock(fd, LOCK_UN) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        // Separate an incomplete line left by a crash; later readers skip it.
        let end = try handle.seekToEnd()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([10]) { try handle.write(contentsOf: Data([10])) }
        }
        try handle.write(contentsOf: data)
        // Do not delete the user's historical telemetry automatically.
    }
    static func recent(_ source: String, since: Date, now: Date = Date(), root: URL = directory) -> [PulseTelemetryRecord] {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyy-MM-dd"
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let days = Set([formatter.string(from: since), formatter.string(from: now)])
        var records: [PulseTelemetryRecord] = []
        for day in days {
            let url = root.appendingPathComponent(source).appendingPathComponent(day + ".jsonl")
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            do {
                let end = try handle.seekToEnd()
                let offset = end > 262144 ? end - 262144 : 0
                try handle.seek(toOffset: offset)
                guard let data = try handle.readToEnd() else { continue }
                var lines = data.split(separator: 10)
                if offset > 0, !lines.isEmpty { lines.removeFirst() }
                for line in lines {
                    if let event = try? decoder.decode(PulseTelemetryRecord.self, from: Data(line)),
                       event.schema == 1, event.source == source, event.timestamp >= since, event.timestamp <= now {
                        records.append(event)
                    }
                }
            } catch {}
        }
        return records.sorted { $0.timestamp < $1.timestamp }
    }
}
