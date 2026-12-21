import Foundation

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("diskpulse-\(UUID().uuidString)")
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }
func fixture(_ path: String, _ bytes: Int, _ age: TimeInterval) throws {
    let url = root.appendingPathComponent(path)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 7, count: bytes).write(to: url)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
}
try fixture("models/model.gguf", 100_000, 100 * 86400)
try fixture("Downloads/archive.zip", 60_000, 200 * 86400)
try fixture("Downloads/small.txt", 8, 0)
try fixture("Library/Caches/cache.bin", 20_000, 0)
try fixture("direct.mov", 36_000, 0)
try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("models/model.gguf"))
let result = DiskScanner.scan(DiskOptions(root: root, minimum: 10_000, limit: 3), cancelled: { false }, progress: { _ in })
precondition(result.finished != nil && result.matching == 4 && result.files.count == 3 && result.truncated)
precondition(result.files.first?.kind == .models && result.skipped >= 1)
precondition(result.groups.contains { $0.path.hasSuffix("/Downloads") && $0.files == 2 })
let all = DiskScanner.scan(DiskOptions(root: root, minimum: 10_000), cancelled: { false }, progress: { _ in })
let old = DiskReview.filter(all.files, query: "", category: "All", minimum: 10_000, olderThanDays: 90, oldestFirst: true, folder: nil)
precondition(old.count == 2 && old.first?.kind == .archives)
let direct = DiskReview.filter(all.files, query: "", category: "All", minimum: 10_000, olderThanDays: 0, oldestFirst: false, folder: all.root, root: all.root)
precondition(direct.count == 1 && direct[0].name == "direct.mov")
let model = all.files.first { $0.kind == .models }!
precondition(DiskReview.canTrash(model, home: root))
try fixture("models/model.gguf", 100_001, 0)
precondition(!DiskReview.canTrash(model, home: root))
precondition(all.files.first { $0.kind == .cache }!.protected)
let cancelled = DiskScanner.scan(DiskOptions(root: root), cancelled: { true }, progress: { _ in })
precondition(cancelled.finished == nil && cancelled.visited == 0)
let decoded = try JSONDecoder().decode(DiskSnapshot.self, from: JSONEncoder().encode(all))
precondition(decoded.files == all.files)
print("DiskPulse scanner, ranking, filtering, grouping, cancellation, stale-file safety and snapshot tests passed")
