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
}
enum PulseTelemetry {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/PulseHub/telemetry", isDirectory: true)
    private static let queue = DispatchQueue(label: "pulse.telemetry.writer", qos: .utility)
    private static var last: [String: TimeInterval] = [:]
    private static var lastState: [String: String] = [:]
    private static var cleaned: [String: String] = [:]
    static func record(_ source: String, metrics: [String: Double?], state: String? = nil,
                       interval: TimeInterval = 15, at: Date = Date()) {
        let values = metrics.compactMapValues { $0.flatMap { $0.isFinite ? $0 : nil } }
        let uptime = ProcessInfo.processInfo.systemUptime
        queue.async {
            let status = state ?? ""
            if lastState[source] == status, let previous = last[source], uptime - previous < interval { return }
            do {
                try append(PulseTelemetryRecord(schema: 1, timestamp: at, source: source, metrics: values, state: state))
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
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        defer { flock(fd, LOCK_UN) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try handle.write(contentsOf: data)
        // Retain 30 UTC days of central samples, not the existing tool archives.
        // Only remove files with our exact date-based naming convention.
        let key = folder.path
        if cleaned[key] != day {
            let cutoff = formatter.string(from: record.timestamp.addingTimeInterval(-29 * 86400))
            for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                let name = file.deletingPathExtension().lastPathComponent
                if file.pathExtension == "jsonl", name.count == 10, formatter.date(from: name) != nil, name < cutoff {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            cleaned[key] = day
        }
    }
}
