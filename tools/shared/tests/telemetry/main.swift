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
