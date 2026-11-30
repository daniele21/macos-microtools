import Foundation

// A source is part of every sample. Do not mix board and DC-input measurements.
enum PowerSource: String, Codable, CaseIterable {
    case board = "PSTR"
    case dcInput = "PDTR"
    var description: String {
        switch self {
        case .board: return "Potenza sistema · SMC PSTR"
        case .dcInput: return "Ingresso DC · SMC PDTR"
        }
    }
}
struct PowerReading: Codable {
    let time: Date
    let uptime: TimeInterval
    let session: UUID
    let source: PowerSource?
    let watts: Double?
    static func valid(_ value: Double?) -> Double? {
        // Zero can mean an unsupported key on a powered Mac.
        guard let value = value, value.isFinite, value > 0, value <= 1000 else { return nil }
        return value
    }
}
struct PowerAggregate {
    var wattHours: Double = 0
    var observedSeconds: Double = 0
    var peak: Double?
    var averageWatts: Double? { observedSeconds > 0 ? wattHours * 3600 / observedSeconds : nil }
    mutating func add(_ sample: PowerReading, previous: PowerReading?) {
        guard let watts = PowerReading.valid(sample.watts), let source = sample.source else { return }
        peak = max(peak ?? watts, watts)
        guard let previous = previous, let prior = PowerReading.valid(previous.watts),
              previous.source == source, previous.session == sample.session else { return }
        let elapsed = sample.time.timeIntervalSince(previous.time)
        let monotonic = sample.uptime - previous.uptime
        guard elapsed > 0, elapsed <= 12, monotonic > 0, monotonic <= 12,
              abs(elapsed - monotonic) < 2 else { return }
        observedSeconds += elapsed
        wattHours += (prior + watts) / 2 * elapsed / 3600
    }
}
struct PowerDay {
    var samples: [PowerReading] = []
    var aggregates: [PowerSource: PowerAggregate] = [:]
    mutating func add(_ sample: PowerReading) {
        if let source = sample.source {
            var aggregate = aggregates[source] ?? PowerAggregate()
            aggregate.add(sample, previous: samples.last)
            aggregates[source] = aggregate
        }
        samples.append(sample)
    }
}
final class PowerArchive {
    let directory: URL
    private(set) var days: [String: PowerDay] = [:]
    private let formatter: DateFormatter
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(directory: URL, now: Date = Date()) throws {
        self.directory = directory
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for day in lastDays(now: now) {
            let path = file(day)
            guard FileManager.default.fileExists(atPath: path.path) else { continue }
            let data = try String(contentsOf: path, encoding: .utf8)
            var bucket = PowerDay()
            for line in data.split(separator: "\n") {
                if let sample = try? decoder.decode(PowerReading.self, from: Data(line.utf8)) {
                    bucket.add(sample)
                } else {
                    // A corrupted row must break continuity, never bridge missing data.
                    bucket.add(PowerReading(time: .distantPast, uptime: 0, session: UUID(), source: nil, watts: nil))
                }
            }
            days[day] = bucket
        }
    }
    func dayKey(_ date: Date) -> String { formatter.string(from: date) }
    func lastDays(now: Date) -> [String] {
        (0..<7).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: now) }.map(dayKey)
    }
    private func file(_ day: String) -> URL { directory.appendingPathComponent(day + ".jsonl") }
    func append(_ sample: PowerReading) throws {
        let day = dayKey(sample.time)
        var data = try encoder.encode(sample); data.append(10)
        let url = file(day)
        if !FileManager.default.fileExists(atPath: url.path) {
            try Data().write(to: url, options: .withoutOverwriting)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        // If a crash left a partial last line, separate it from the new record.
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        let length = try reader.seekToEnd()
        if length > 0 {
            try reader.seek(toOffset: length - 1)
            if try reader.read(upToCount: 1) != Data([10]) { try handle.write(contentsOf: Data([10])) }
        }
        try handle.write(contentsOf: data)
        days[day, default: PowerDay()].add(sample)
        let retained = Set(lastDays(now: sample.time))
        days = days.filter { retained.contains($0.key) } // files remain available on disk
    }
    func aggregate(day: String, source: PowerSource) -> PowerAggregate? { days[day]?.aggregates[source] }
    func recent(now: Date, seconds: TimeInterval, source: PowerSource) -> [(TimeInterval, Double?)] {
        days.values.flatMap { $0.samples }.filter { $0.time <= now && now.timeIntervalSince($0.time) <= seconds }
            .sorted { $0.time < $1.time }
            .map { ($0.time.timeIntervalSince1970, $0.source == source ? PowerReading.valid($0.watts) : nil) }
    }
}
