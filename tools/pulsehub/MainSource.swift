import Foundation

struct CatalogSnapshot {
    let commit: String
    let tools: [ToolSpec]
    let fingerprints: [String: String]
}

final class MainSource {
    static let repository = "https://github.com/daniele21/macos-microtools.git"
    let root: URL
    let remote: String
    let run: ([String]) throws -> String
    private let fm = FileManager.default
    init(root: URL, remote: String = MainSource.repository, run: @escaping ([String]) throws -> String) {
        self.root = root; self.remote = remote; self.run = run
    }
    private func git(_ args: [String]) throws -> String {
        try run(["-C", root.path] + args).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var marker: URL { root.deletingLastPathComponent().appendingPathComponent("main-revision.txt") }
    private func validate() throws {
        guard fm.fileExists(atPath: root.appendingPathComponent(".git").path),
              try git(["remote", "get-url", "origin"]) == remote else {
            throw HubFailure.message("Unexpected repository in PulseHub cache.")
        }
        guard try git(["status", "--porcelain", "--untracked-files=no"]).isEmpty else {
            throw HubFailure.message("PulseHub cache has local changes. Refusing to overwrite them.")
        }
    }
    func sync() throws -> CatalogSnapshot {
        if !fm.fileExists(atPath: root.path) {
            let parent = root.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let stage = parent.appendingPathComponent("clone-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: stage) }
            _ = try run(["clone", "--no-tags", "--single-branch", "--branch", "main", remote, stage.path])
            try fm.moveItem(at: stage, to: root)
        }
        try validate()
        _ = try git(["fetch", "--no-tags", "origin", "+refs/heads/main:refs/remotes/origin/main"])
        let commit = try git(["rev-parse", "refs/remotes/origin/main"])
        _ = try git(["checkout", "--detach", commit])
        let snapshot = try read(commit: commit)
        try commit.write(to: marker, atomically: true, encoding: .utf8)
        return snapshot
    }
    func cached() throws -> CatalogSnapshot {
        try validate()
        let commit = try String(contentsOf: marker, encoding: .utf8)
        guard try git(["rev-parse", "HEAD"]) == commit else {
            throw HubFailure.message("Cached main revision is not verified.")
        }
        return try read(commit: commit)
    }
    private func read(commit: String) throws -> CatalogSnapshot {
        let tools = try ToolSpec.discover(in: root)
        let make = try git(["rev-parse", "HEAD:Makefile"])
        let shared = (try? git(["rev-parse", "HEAD:tools/shared"])) ?? ""
        var fingerprints: [String: String] = [:]
        for tool in tools {
            let tree = try git(["rev-parse", "HEAD:tools/\(tool.id)"])
            fingerprints[tool.id] = "\(tree):\(make):\(shared)"
        }
        return .init(commit: commit, tools: tools, fingerprints: fingerprints)
    }
}

enum UpdateState: String {
    case notInstalled, untracked, current, available
}
struct InstallReceipt: Codable {
    let fingerprint: String
    let executableStamp: String

    static func stamp(_ url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date,
              let size = attrs[.size] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber else { return nil }
        return "\(date.timeIntervalSince1970):\(size):\(inode)"
    }
    static func status(installed: Bool, receipt: InstallReceipt?, stamp: String?, fingerprint: String?) -> UpdateState {
        guard installed else { return .notInstalled }
        guard let receipt = receipt, let stamp = stamp, let fingerprint = fingerprint,
              receipt.executableStamp == stamp else { return .untracked }
        return receipt.fingerprint == fingerprint ? .current : .available
    }
}
