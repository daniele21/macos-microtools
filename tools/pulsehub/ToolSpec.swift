import Foundation

struct ToolSpec: Identifiable {
    let id: String
    let name: String
    let detail: String
    let symbol: String
    let bundle: String?
    let loginLabel: String
    var launchMode: String = "background"
    var manualOnly: Bool { launchMode == "manual" }
    // Launch policy and menu-bar presence are independent capabilities.
    var manualMenuBar: Bool = false
    var hasMenuBar: Bool { !manualOnly || manualMenuBar }

    // Legacy metadata only; never used as the list of available tools.
    private static let legacy: [ToolSpec] = [
        .init(id: "menumeter", name: "SystemPulse", detail: "CPU, GPU, memory pressure and processes", symbol: "cpu", bundle: nil, loginLabel: "com.user.menumeter"),
        .init(id: "displaypulse", name: "DisplayPulse", detail: "External display brightness", symbol: "sun.max", bundle: "com.daniele.displaypulse", loginLabel: "com.daniele.displaypulse"),
        .init(id: "portpulse", name: "PortPulse", detail: "Local network listeners", symbol: "network", bundle: "com.daniele.portpulse", loginLabel: "com.daniele.portpulse"),
        .init(id: "llmpulse", name: "LLMPulse", detail: "AI usage and quota limits", symbol: "brain", bundle: "com.daniele.llmpulse", loginLabel: "com.daniele.llmpulse"),
        .init(id: "runnerpulse", name: "RunnerPulse", detail: "GitHub Actions runner monitoring", symbol: "point.3.connected.trianglepath.dotted", bundle: "com.daniele.runnerpulse", loginLabel: "com.daniele.runnerpulse.hub"),
        .init(id: "terminalclip", name: "TerminalClip", detail: "Copy the last terminal output", symbol: "terminal", bundle: "com.terminalclip.local", loginLabel: "com.terminalclip.local")
    ]

    var artifact: String { bundle == nil ? "bin/\(id)" : "bin/\(name).app" }
    var buildTarget: String {
        id == "terminalclip" ? "bin/TerminalClip.app/Contents/MacOS/TerminalClip" : "build-\(id)"
    }
    func installedURL(home: URL) -> URL {
        home.appendingPathComponent(bundle == nil ? ".local/bin/\(id)" : ".local/opt/\(name).app")
    }
    func executable(in location: URL) -> URL {
        bundle == nil ? location : location.appendingPathComponent("Contents/MacOS/\(name)")
    }
    func agentURL(home: URL) -> URL {
        home.appendingPathComponent("Library/LaunchAgents/\(loginLabel).plist")
    }
    func loginPlist(home: URL) -> [String: Any] {
        let path = installedURL(home: home).path
        let args = bundle == nil ? [path] : ["/usr/bin/open", "-g", "-a", path]
        return ["Label": loginLabel, "ProgramArguments": args, "RunAtLoad": true,
                "KeepAlive": false, "LimitLoadToSessionType": "Aqua"]
    }

    private static func safe(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 100 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
        } && value != "." && value != ".." && !value.hasPrefix("-")
    }

    // Discover conventional root-Makefile app bundles and MenuMeter from the
    // selected immutable main snapshot, not from a compiled catalog.
    static func discover(in root: URL) throws -> [ToolSpec] {
        let fm = FileManager.default
        let make = try String(contentsOf: root.appendingPathComponent("Makefile"), encoding: .utf8)
        let targets = Set(make.split(separator: "\n").compactMap { line -> String? in
            guard let first = line.first, !first.isWhitespace, first != "#",
                  let colon = line.firstIndex(of: ":") else { return nil }
            let target = String(line[..<colon])
            return target.contains(" ") || target.contains("=") ? nil : target
        })
        let dirs = try fm.contentsOfDirectory(at: root.appendingPathComponent("tools"),
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        var result: [ToolSpec] = []
        for dir in dirs {
            let id = dir.lastPathComponent
            let values = try dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard id != "pulsehub", safe(id), values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let old = legacy.first { $0.id == id }
            if id == "menumeter", let old = old, targets.contains("build-menumeter") {
                result.append(old); continue
            }
            let url = dir.appendingPathComponent("Info.plist")
            guard let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let name = plist["CFBundleExecutable"] as? String, safe(name),
                  let bundle = plist["CFBundleIdentifier"] as? String, safe(bundle),
                  plist["CFBundlePackageType"] as? String == "APPL" else { continue }
            let target = id == "terminalclip" ? "bin/TerminalClip.app/Contents/MacOS/TerminalClip" : "build-\(id)"
            guard targets.contains(target) else { continue }
            // Optional descriptive metadata; build/install paths remain conventional.
            let metadataURL = dir.appendingPathComponent("pulsehub.json")
            let metadata = (try? Data(contentsOf: metadataURL)).flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: String]
            } ?? [:]
            let label = metadata["loginLabel"] ?? old?.loginLabel ?? bundle
            guard safe(label), label != "com.daniele.runnerpulse.observer" else {
                throw HubFailure.message("Invalid login label for \(id)")
            }
            result.append(.init(id: id, name: name,
                detail: metadata["detail"] ?? old?.detail ?? "macOS utility",
                symbol: metadata["symbol"] ?? old?.symbol ?? "app",
                bundle: bundle, loginLabel: label, launchMode: metadata["launchMode"] == "manual" ? "manual" : "background",
                manualMenuBar: metadata["menuBar"] == "true"))
        }
        guard Set(result.map(\.name)).count == result.count,
              Set(result.map(\.loginLabel)).count == result.count,
              Set(result.compactMap(\.bundle)).count == result.compactMap(\.bundle).count else {
            throw HubFailure.message("Duplicate tool identities in main catalog.")
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func isAvailable(in root: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: root.appendingPathComponent("Makefile").path)
            && fm.fileExists(atPath: root.appendingPathComponent("tools/\(id)").path)
    }
    func isInstalled(home: URL) -> Bool {
        let location = installedURL(home: home)
        guard FileManager.default.isExecutableFile(atPath: executable(in: location).path) else { return false }
        if let bundle = bundle { return Bundle(url: location)?.bundleIdentifier == bundle }
        return true
    }
    func version(home: URL) -> String? {
        guard bundle != nil else { return nil }
        return Bundle(url: installedURL(home: home))?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }
}
enum HubFailure: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(s) = self { return s }; return nil }
}

