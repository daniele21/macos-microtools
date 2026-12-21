import Foundation

enum DiskKind: String, Codable, CaseIterable, Hashable {
    case models = "AI models", development = "Development", media = "Media"
    case archives = "Archives", containers = "Containers", cache = "Cache", other = "Other"
    static func classify(_ path: String) -> Self {
        let p = path.lowercased(), ext = URL(fileURLWithPath: p).pathExtension
        if ["gguf", "safetensors", "onnx", "ckpt", "mlmodel", "mlpackage"].contains(ext)
            || p.contains("/.ollama/models/") || p.contains("/huggingface/hub/") { return .models }
        if ["raw", "qcow2", "vmdk", "vdi", "pvm"].contains(ext) || p.contains("/com.docker.docker/") { return .containers }
        if ["/node_modules/", "/deriveddata/", "/target/", "/.venv/", "/build/"].contains(where: { p.contains($0) }) { return .development }
        if p.contains("/caches/") || p.contains("/.cache/") { return .cache }
        if ["mov", "mp4", "mkv", "wav", "flac", "mp3", "m4a", "jpg", "png", "tiff", "heic", "webm"].contains(ext) { return .media }
        if ["zip", "tar", "gz", "7z", "rar", "dmg", "iso", "pkg"].contains(ext) { return .archives }
        return .other
    }
}
struct DiskFile: Codable, Identifiable, Hashable {
    let path: String
    let bytes: Int64
    let allocated: Int64?
    let modified: Date?
    let created: Date?
    let accessed: Date?
    let device: UInt64?
    let inode: UInt64?
    let kind: DiskKind
    var id: String { path }
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
    var parent: String { URL(fileURLWithPath: path).deletingLastPathComponent().path }
    var size: Int64 { allocated ?? bytes }
    var protected: Bool {
        let parts = URL(fileURLWithPath: path).pathComponents.map { $0.lowercased() }
        return parts.contains(where: { ["library", "system", "applications", ".trash", ".git", ".ssh", ".gnupg", "cloudstorage", "mobile documents"].contains($0) || $0.hasSuffix(".app") || $0.hasSuffix(".photoslibrary") || $0.hasSuffix(".pvm") })
            || path.hasPrefix("/usr/") || path.hasPrefix("/bin/") || path.hasPrefix("/sbin/") || kind == .containers
    }
}
struct DiskGroup: Codable, Identifiable {
    let path: String
    var bytes: Int64 = 0
    var files: Int = 0
    var id: String { path }
}
struct DiskSnapshot: Codable {
    let root: String
    var files: [DiskFile] = []
    var groups: [DiskGroup] = []
    var visited = 0
    var matching = 0
    var skipped = 0
    var bytes: Int64 = 0
    var allocationUnknown = 0
    var finished: Date?
    var truncated: Bool { matching > files.count }
}
struct DiskOptions {
    let root: URL
    var minimum: Int64 = 100_000_000
    var limit = 5000
}
enum DiskScanner {
    static func scan(_ options: DiskOptions, cancelled: () -> Bool, progress: (DiskSnapshot) -> Void) -> DiskSnapshot {
        let root = options.root.resolvingSymlinksInPath().standardizedFileURL
        let fm = FileManager.default
        var result = DiskSnapshot(root: root.path)
        var groups: [String: DiskGroup] = [:]
        let limit = max(1, options.limit)
        let rootDevice = (try? fm.attributesOfItem(atPath: root.path))?[.systemNumber] as? NSNumber
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .fileAllocatedSizeKey, .contentModificationDateKey, .creationDateKey, .contentAccessDateKey]
        var errors = 0
        guard let iter = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in errors += 1; return true }) else {
            result.skipped = 1; return result
        }
        var lastUpdate = Date()
        func rank(_ a: DiskFile, _ b: DiskFile) -> Bool { a.size == b.size ? a.path < b.path : a.size > b.size }
        func publish() {
            result.files.sort(by: rank)
            if result.files.count > limit { result.files.removeLast(result.files.count - limit) }
            result.groups = groups.values.sorted { $0.bytes == $1.bytes ? $0.path < $1.path : $0.bytes > $1.bytes }
            progress(result)
        }
        for case let url as URL in iter {
            if cancelled() { break }
            result.visited += 1
            if Date().timeIntervalSince(lastUpdate) >= 0.75 {
                publish(); lastUpdate = Date()
            }
            func inspect() {
            do {
                let v = try url.resourceValues(forKeys: keys)
                if v.isSymbolicLink == true { result.skipped += 1; return }
                if v.isDirectory == true {
                    let p = url.path.lowercased()
                    let attrs = try fm.attributesOfItem(atPath: url.path)
                    let device = attrs[.systemNumber] as? NSNumber
                    if (rootDevice != nil && device != rootDevice) || p.hasSuffix("/library/cloudstorage") || p.hasSuffix("/library/mobile documents") || p.hasSuffix("/.trash") || p == "/volumes" {
                        iter.skipDescendants(); result.skipped += 1
                    }
                    return
                }
                guard v.isRegularFile == true, let size = v.fileSize, size >= 0 else { return }
                let allocated = v.fileAllocatedSize.map { Int64($0) }
                let bytes = Int64(size), diskSize = allocated ?? bytes
                if allocated == nil { result.allocationUnknown += 1 }
                result.bytes += diskSize
                // The enumerator can return a different spelling of the same
                // macOS path (e.g. /var versus /private/var). Its depth is
                // relative to the scanned root, unlike a string-prefix offset.
                // Rebuild stored paths from the canonical root; no per-file
                // symlink resolution or additional filesystem lookup is needed.
                let depth = iter.level
                let components = url.pathComponents
                guard depth > 0, depth < components.count else { result.skipped += 1; return }
                let pieces = Array(components.suffix(depth))
                let canonical = pieces.reduce(root) { $0.appendingPathComponent($1) }
                // Root-level files share a single group; no unbounded per-file group dictionary.
                let folder = pieces.count > 1 ? root.appendingPathComponent(pieces[0]).path : root.path
                let groupKey = groups[folder] != nil || groups.count < 1000 ? folder : "(Other folders)"
                groups[groupKey, default: DiskGroup(path: groupKey)].bytes += diskSize
                groups[groupKey, default: DiskGroup(path: groupKey)].files += 1
                guard max(bytes, diskSize) >= options.minimum else { return }
                result.matching += 1
                let a = try? fm.attributesOfItem(atPath: url.path)
                result.files.append(DiskFile(path: canonical.path, bytes: bytes, allocated: allocated,
                    modified: v.contentModificationDate, created: v.creationDate, accessed: v.contentAccessDate,
                    device: (a?[.systemNumber] as? NSNumber)?.uint64Value, inode: (a?[.systemFileNumber] as? NSNumber)?.uint64Value,
                    kind: DiskKind.classify(canonical.path)))
                if result.files.count >= limit * 2 {
                    result.files.sort(by: rank); result.files.removeLast(result.files.count - limit)
                }
            } catch { result.skipped += 1 }
            }
            #if canImport(ObjectiveC)
            autoreleasepool { inspect() }
            #else
            inspect()
            #endif
        }
        result.skipped += errors
        if !cancelled() { result.finished = Date() }
        publish()
        return result
    }
}
enum DiskReview {
    static func filter(_ files: [DiskFile], query: String, category: String, minimum: Int64, olderThanDays: Int, oldestFirst: Bool, folder: String?, root: String? = nil, now: Date = Date()) -> [DiskFile] {
        let cutoff = now.addingTimeInterval(-Double(olderThanDays) * 86400)
        return files.filter { f in
            (query.isEmpty || f.path.localizedCaseInsensitiveContains(query)) &&
            (category == "All" || f.kind.rawValue == category) &&
            max(f.size, f.bytes) >= minimum &&
            (olderThanDays == 0 || f.modified.map { $0 <= cutoff } == true) &&
            (folder.map { selected in selected == root ? f.parent == selected : f.path.hasPrefix((selected == "/" ? "" : selected) + "/") } ?? true)
        }.sorted { a, b in
            if oldestFirst {
                let x = a.modified ?? .distantFuture, y = b.modified ?? .distantFuture
                if x != y { return x < y }
            }
            return a.size == b.size ? a.path < b.path : a.size > b.size
        }
    }
    // Cheap policy checks for UI; the filesystem is touched only on explicit review.
    static func policyBlock(_ file: DiskFile, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let homePath = home.resolvingSymlinksInPath().standardizedFileURL.path
        if file.protected { return "Protected application/system data. Review in Finder." }
        if !file.path.hasPrefix(homePath + "/") { return "Outside your home folder. Review in Finder." }
        if file.device == nil || file.inode == nil || file.modified == nil { return "File identity is unavailable. Review in Finder." }
        return nil
    }
    // Never act on stale metadata, symlinks, system/app data, or files outside home.
    static func canTrash(_ file: DiskFile, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        validationBlock(file, home: home) == nil
    }
    static func validationBlock(_ file: DiskFile, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        if let blocked = policyBlock(file, home: home) { return blocked }
        let url = URL(fileURLWithPath: file.path)
        guard url.resolvingSymlinksInPath().standardizedFileURL.path == file.path else { return "Path now resolves elsewhere (symlink or changed location)." }
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular else { return "Not a regular file." }
            guard (attrs[.systemNumber] as? NSNumber)?.uint64Value == file.device,
                  (attrs[.systemFileNumber] as? NSNumber)?.uint64Value == file.inode else { return "File identity changed since scan." }
            guard (attrs[.size] as? NSNumber)?.int64Value == file.bytes else { return "File size changed since scan." }
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
            guard let date = file.modified, let current = values.contentModificationDate,
                  abs(date.timeIntervalSince(current)) < 0.001 else { return "File modification date changed since scan." }
            return nil
        } catch { return "Cannot verify file: " + error.localizedDescription }
    }
}

struct DiskSlice: Identifiable {
    let name: String
    let bytes: Int64
    let count: Int
    var id: String { name }
}
enum DiskBreakdown {
    static func byKind(_ files: [DiskFile]) -> [DiskSlice] {
        aggregate(files) { $0.kind.rawValue }
    }
    static func byParent(_ files: [DiskFile]) -> [DiskSlice] {
        aggregate(files) { $0.parent }
    }
    private static func aggregate(_ files: [DiskFile], key: (DiskFile) -> String) -> [DiskSlice] {
        Dictionary(grouping: files, by: key).map { name, rows in
            DiskSlice(name: name, bytes: rows.reduce(0) { $0 + $1.size }, count: rows.count)
        }.sorted { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
    }
}
// Immutable scan + separate review log. Existing v0.1 snapshots decode unchanged.
struct DiskReviewLog: Codable {
    let root: String
    let finished: Date
    var moved: Set<String> = []
    init?(snapshot: DiskSnapshot) {
        guard let date = snapshot.finished else { return nil }
        root = snapshot.root; finished = date
    }
    func matches(_ snapshot: DiskSnapshot) -> Bool { root == snapshot.root && finished == snapshot.finished }
}
struct DiskScanStore {
    let directory: URL
    var scanURL: URL { directory.appendingPathComponent("last-scan.json") }
    var previousURL: URL { directory.appendingPathComponent("previous-scan.json") }
    var reviewURL: URL { directory.appendingPathComponent("review-state.json") }
    func decode(_ url: URL) throws -> DiskSnapshot {
        let data = try Data(contentsOf: url)
        guard data.count <= 20_000_000 else { throw NSError(domain: "DiskPulse", code: 1, userInfo: [NSLocalizedDescriptionKey: "Scan exceeds the 20 MB snapshot limit."]) }
        return try JSONDecoder().decode(DiskSnapshot.self, from: data)
    }
    func load() throws -> DiskSnapshot { try decode(scanURL) }
    func review(for snapshot: DiskSnapshot) -> DiskReviewLog? {
        if let data = try? Data(contentsOf: reviewURL), data.count <= 20_000_000,
           let saved = try? JSONDecoder().decode(DiskReviewLog.self, from: data), saved.matches(snapshot) { return saved }
        return DiskReviewLog(snapshot: snapshot)
    }
    private func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }
    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    func save(_ snapshot: DiskSnapshot) throws {
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= 20_000_000 else { throw NSError(domain: "DiskPulse", code: 1, userInfo: [NSLocalizedDescriptionKey: "Scan exceeds the 20 MB snapshot limit."]) }
        try prepare()
        // Preserve the last completed scan before replacing it. No write when cancelled.
        if FileManager.default.fileExists(atPath: scanURL.path) {
            let old = try Data(contentsOf: scanURL)
            if old != data { try write(old, to: previousURL) }
        }
        try write(data, to: scanURL)
    }
    func saveReview(_ review: DiskReviewLog) throws {
        try prepare()
        try write(JSONEncoder().encode(review), to: reviewURL)
    }
}
