import Foundation
import ServiceManagement

// Explicit, non-destructive migration of known PulseHub login-only agents.
// Never registers a new service or changes launchctl/BTM authorization.
@main
struct MigratePulseLogin {
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments == ["--dry-run"] || arguments == ["--apply"] else {
            throw HubFailure.message("Usage: migrate-pulse-login --dry-run|--apply")
        }
        let apply = arguments == ["--apply"]
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let root = URL(fileURLWithPath: fm.currentDirectoryPath)
        let backup = home.appendingPathComponent("Library/Application Support/PulseHub/login-backups/\(UUID().uuidString)")
        var changed = 0
        for tool in try ToolSpec.discover(in: root) where tool.bundle != nil {
            let url = tool.agentURL(home: home)
            guard fm.fileExists(atPath: url.path) else { continue }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                print("SKIP \(tool.name): not a regular plist")
                continue
            }
            let old = try Data(contentsOf: url)
            guard let plist = try PropertyListSerialization.propertyList(from: old, format: nil) as? [String: Any],
                  let migrated = tool.migratedLoginPlist(plist, home: home) else {
                print("SKIP \(tool.name): already named or custom configuration")
                continue
            }
            if let conflict = tool.conflictingSessionURL(home: home), fm.fileExists(atPath: conflict.path) {
                print("SKIP \(tool.name): existing session agent; inspect both before consolidating login jobs")
                continue
            }
            guard tool.isInstalled(home: home) else {
                print("SKIP \(tool.name): installed bundle missing or mismatched")
                continue
            }
            guard SMAppService.statusForLegacyPlist(at: url) == .enabled else {
                print("SKIP \(tool.name): macOS does not report enabled; preserve existing authorization")
                continue
            }
            print("\(apply ? "MIGRATE" : "WOULD MIGRATE") \(tool.name): \(tool.executable(in: tool.installedURL(home: home)).path)")
            if apply {
                let new = try PropertyListSerialization.data(fromPropertyList: migrated, format: .xml, options: 0)
                guard try Data(contentsOf: url) == old else {
                    throw HubFailure.message("Agent changed during migration: \(url.path)")
                }
                try fm.createDirectory(at: backup, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try fm.copyItem(at: url, to: backup.appendingPathComponent(url.lastPathComponent))
                let permissions = try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
                try new.write(to: url, options: .atomic)
                if let permissions = permissions {
                    try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
                }
            }
            changed += 1
        }
        print("\(changed) agent(s) \(apply ? "migrated" : "eligible").")
        if apply && changed > 0 {
            print("Original plists: \(backup.path)")
            print("No services restarted. Log out and back in, then verify names and approvals in System Settings.")
        }
    }
}
