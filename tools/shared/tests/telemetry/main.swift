import Foundation
let rows = KorgisProcessCore.parse("""
 10 1 4.0 100 /opt/korgis/.venv/bin/python /opt/korgis/.venv/bin/local-llm serve --port 1235
 11 10 120.0 200 /opt/bin/llama-server -m model.gguf
 12 11 10.0 300 worker
 13 1 99.0 1000 /opt/bin/llama-server --port 5000
 14 1 1.0 40 /bin/echo local-llm serve
 15 1 1.0 20 /usr/bin/python /tmp/script.py local-llm serve
 16 1 1.0 20 /opt/bin/local-llm serve --port 1236
""")
let result = KorgisProcessCore.summarize(rows)
assert(result.roots == 2 && result.count == 4)
assert(result.cpu == 135 && result.rssBytes == 620 * 1024)
let offline = KorgisProcessCore.summarize([])
assert(offline.state == "offline" && offline.cpu == nil)
let root = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-telemetry-" + UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let time = Date()
let record = PulseTelemetryRecord(schema: 1, timestamp: time, source: "llmpulse-korgis", metrics: ["cpu_percent_ps": 135], state: "running")
try PulseTelemetry.append(record, root: root)
try PulseTelemetry.append(record, root: root)
let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(record.source), includingPropertiesForKeys: nil)
assert(files.count == 1)
let data = try String(contentsOf: files[0], encoding: .utf8)
let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
let decoded = try data.split(separator: "\n").map { try decoder.decode(PulseTelemetryRecord.self, from: Data($0.utf8)) }
assert(decoded.count == 2 && decoded[0].metrics == record.metrics)
do {
    try PulseTelemetry.append(PulseTelemetryRecord(schema: 1, timestamp: time, source: "../escape", metrics: [:], state: nil), root: root)
    fatalError("invalid source accepted")
} catch {}
print("PulseTelemetry archive and Korgis process matching tests passed")

let now = Date(timeIntervalSince1970: 1_800_000_000)
func power(_ offset: Double, session: String = "test", state: String = "PSTR") -> PulseTelemetryRecord {
    PulseTelemetryRecord(schema: 1, timestamp: now.addingTimeInterval(offset), source: "powerpulse",
        metrics: ["watts": 36, "uptime_seconds": 100 + offset, "tariff_eur_per_kwh": 0.30, "calibration": 1],
        state: state, session: session)
}
func process(_ offset: Double, state: String = "running") -> PulseTelemetryRecord {
    PulseTelemetryRecord(schema: 1, timestamp: now.addingTimeInterval(offset), source: "llmpulse-korgis", metrics: [:], state: state)
}
let energy = KorgisEnergyCorrelation.calculate(power: [power(0), power(5), power(10)], process: [process(2), process(7), process(12)])!
assert(abs(energy.wattHours - 0.08) < 0.000001 && energy.observedSeconds == 8)
assert(abs(energy.cost! - 0.000024) < 0.000001)
assert(KorgisEnergyCorrelation.calculate(power: [power(0), power(5, session: "restart")], process: [process(0), process(5)]) == nil)
assert(KorgisEnergyCorrelation.calculate(power: [power(0), power(30)], process: [process(0), process(5)]) == nil)
assert(KorgisEnergyCorrelation.calculate(power: [power(0), power(5)], process: [process(0), process(5, state: "offline")]) == nil)
try PulseTelemetry.append(power(0), root: root)
try PulseTelemetry.append(power(5), root: root)
assert(PulseTelemetry.recent("powerpulse", since: now, now: now.addingTimeInterval(10), root: root).count == 2)
print("Power correlation and bounded archive reader tests passed")

var resourceSample = result
assert(resourceSample.gpuSystemPercent == nil && resourceSample.ramPercent == nil)
resourceSample.gpuSystemPercent = 72
resourceSample.physicalRAMBytes = 620 * 1024 * 4
assert(resourceSample.gpuSystemPercent == 72 && resourceSample.ramPercent == 25)
resourceSample.physicalRAMBytes = 0
assert(resourceSample.ramPercent == nil)
assert(offline.ramPercent == nil)
print("Korgis resource scope and missing-value tests passed")
