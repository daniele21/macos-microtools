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
        let prefix = root.path == "/" ? "/" : root.path + "/"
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
                let relative = String(url.path.dropFirst(prefix.count))
                let pieces = relative.split(separator: "/")
                // Root-level files share a single group; no unbounded per-file group dictionary.
                let folder = pieces.count > 1 ? prefix + String(pieces[0]) : root.path
                let groupKey = groups[folder] != nil || groups.count < 1000 ? folder : "(Other folders)"
                groups[groupKey, default: DiskGroup(path: groupKey)].bytes += diskSize
                groups[groupKey, default: DiskGroup(path: groupKey)].files += 1
                guard max(bytes, diskSize) >= options.minimum else { return }
                result.matching += 1
                let a = try? fm.attributesOfItem(atPath: url.path)
                result.files.append(DiskFile(path: url.path, bytes: bytes, allocated: allocated,
                    modified: v.contentModificationDate, created: v.creationDate, accessed: v.contentAccessDate,
                    device: (a?[.systemNumber] as? NSNumber)?.uint64Value, inode: (a?[.systemFileNumber] as? NSNumber)?.uint64Value,
                    kind: DiskKind.classify(url.path)))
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
    // Never act on stale metadata, symlinks, system/app data, or files outside home.
    static func canTrash(_ file: DiskFile, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let url = URL(fileURLWithPath: file.path)
        let homePath = home.resolvingSymlinksInPath().standardizedFileURL.path
        guard !file.protected, file.path.hasPrefix(homePath + "/"),
              url.resolvingSymlinksInPath().standardizedFileURL.path == file.path,
              let device = file.device, let inode = file.inode,
              let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.systemNumber] as? NSNumber)?.uint64Value == device,
              (attrs[.systemFileNumber] as? NSNumber)?.uint64Value == inode,
              (attrs[.size] as? NSNumber)?.int64Value == file.bytes,
              let date = file.modified, let current = attrs[.modificationDate] as? Date,
              abs(date.timeIntervalSince(current)) < 0.001 else { return false }
        return true
    }
}
