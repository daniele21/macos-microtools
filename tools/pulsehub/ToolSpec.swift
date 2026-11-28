import Foundation

struct ToolSpec: Identifiable {
    let id: String
    let name: String
    let detail: String
    let symbol: String
    let bundle: String?
    let loginLabel: String

    static let all: [ToolSpec] = [
        .init(id: "menumeter", name: "MenuMeter", detail: "CPU, memory, GPU and system metrics", symbol: "cpu", bundle: nil, loginLabel: "com.user.menumeter"),
        .init(id: "displaypulse", name: "DisplayPulse", detail: "External display brightness", symbol: "sun.max", bundle: "com.daniele.displaypulse", loginLabel: "com.daniele.displaypulse"),
        .init(id: "portpulse", name: "PortPulse", detail: "Local network listeners", symbol: "network", bundle: "com.daniele.portpulse", loginLabel: "com.daniele.portpulse"),
        .init(id: "llmpulse", name: "LLMPulse", detail: "AI usage and quota limits", symbol: "brain", bundle: "com.daniele.llmpulse", loginLabel: "com.daniele.llmpulse"),
        .init(id: "runnerpulse", name: "RunnerPulse", detail: "GitHub Actions runner monitoring", symbol: "point.3.connected.trianglepath.dotted", bundle: "com.daniele.runnerpulse", loginLabel: "com.daniele.runnerpulse.hub"),
        .init(id: "terminalclip", name: "TerminalClip", detail: "Copy the last terminal output", symbol: "terminal", bundle: "com.terminalclip.local", loginLabel: "com.terminalclip.local")
    ]

    var artifact: String { bundle == nil ? "bin/menumeter" : "bin/\(name).app" }
    var buildTarget: String {
        id == "terminalclip" ? "bin/TerminalClip.app/Contents/MacOS/TerminalClip" : "build-\(id)"
    }
    func installedURL(home: URL) -> URL {
        home.appendingPathComponent(bundle == nil ? ".local/bin/menumeter" : ".local/opt/\(name).app")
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
