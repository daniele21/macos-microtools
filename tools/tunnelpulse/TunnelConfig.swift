import Foundation
import Security

struct TunnelConfig {
    let binary: String
    let profile: String

    static var defaultBinary: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/tunnel-client", "/usr/local/bin/tunnel-client",
                home + "/.local/bin/tunnel-client", home + "/bin/tunnel-client"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/opt/homebrew/bin/tunnel-client"
    }

    var valid: Bool {
        binary.hasPrefix("/") && binary.utf8.count <= 4096 &&
        FileManager.default.isExecutableFile(atPath: binary) &&
        profile.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$", options: .regularExpression) == (profile.startIndex..<profile.endIndex)
    }

    func arguments(healthPath: String) -> [String] {
        ["run", "--profile", profile, "--health.listen-addr", "127.0.0.1:0",
         "--health.url-file", healthPath, "--admin-ui.enabled", "--health.show-details=true",
         "--allow-remote-ui=false", "--open-web-ui=false", "--admin-ui.base-path="]
    }

    // Only the explicit runtime credential + standard local execution environment.
    func environment(key: String?) -> [String: String] {
        let source = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        for name in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "TUNNEL_CLIENT_PROFILE_DIR"] {
            env[name] = source[name]
        }
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["CONTROL_PLANE_API_KEY"] = key
        return env
    }
}

enum RuntimeKey {
    private static func query(_ profile: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "it.pausio.tunnel.runtime",
         kSecAttrAccount as String: profile]
    }

    struct Failure: Error { let status: OSStatus }

    static func read(_ profile: String) throws -> String? {
        var q = query(profile)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data,
              let key = String(data: bytes, encoding: .utf8) else { throw Failure(status: status) }
        return key
    }

    static func save(_ key: String, profile: String) throws {
        let q = query(profile)
        let data = Data(key.utf8)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = q
            item[kSecValueData as String] = data
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw Failure(status: added) }
        } else if status != errSecSuccess { throw Failure(status: status) }
    }

    static func remove(_ profile: String) throws {
        let status = SecItemDelete(query(profile) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
