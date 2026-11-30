import Foundation

enum PulseAppearancePreset: String, Codable, CaseIterable {
    case native, colorful, softTint, colorBlocks, minimal
    var title: String {
        switch self {
        case .native: return "Native"
        case .colorful: return "Colorful"
        case .softTint: return "Soft tint"
        case .colorBlocks: return "Color blocks"
        case .minimal: return "Minimal"
        }
    }
}
enum PulseAppearanceMode: String, Codable, CaseIterable {
    case native, icon, value, both
    var title: String {
        switch self {
        case .native: return "Default"
        case .icon: return "Icon only"
        case .value: return "Value only"
        case .both: return "Icon + value"
        }
    }
}
enum PulseAppearanceBackground: String, Codable, CaseIterable {
    case none, tint, solid
    var title: String { self == .none ? "Transparent" : self == .tint ? "Soft tint" : "Solid" }
}
enum PulseAppearanceShape: String, Codable, CaseIterable {
    case rounded, pill
}

struct PulseAppearanceStyle: Codable, Equatable {
    var symbol: String? = nil
    var iconColor: String? = nil
    var textColor: String? = nil
    var backgroundColor: String? = nil
    var background: PulseAppearanceBackground = .none
    var shape: PulseAppearanceShape = .rounded
    var mode: PulseAppearanceMode = .native

    static func rgb(_ hex: String?) -> (Double, Double, Double)? {
        guard let hex = hex, hex.count == 6, hex.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }), let n = UInt32(hex, radix: 16) else { return nil }
        return (Double((n >> 16) & 255) / 255, Double((n >> 8) & 255) / 255, Double(n & 255) / 255)
    }
}

struct PulseAppearanceItem: Identifiable {
    let id: String
    let name: String
    let symbol: String
    let sample: String
    let accent: String
    let nativeHasIcon: Bool

    static let known: [PulseAppearanceItem] = [
        .init(id: "menumeter", name: "SystemPulse", symbol: "cpu", sample: "24%  8%  67%", accent: "60A5FA", nativeHasIcon: false),
        .init(id: "powerpulse", name: "PowerPulse", symbol: "bolt", sample: "12 W", accent: "34D399", nativeHasIcon: true),
        .init(id: "thermalpulse", name: "ThermalPulse", symbol: "thermometer.medium", sample: "48°C", accent: "FB923C", nativeHasIcon: true),
        .init(id: "llmpulse.codex", name: "LLMPulse · Codex", symbol: "chevron.left.forwardslash.chevron.right", sample: "82%", accent: "34D399", nativeHasIcon: true),
        .init(id: "llmpulse.claude", name: "LLMPulse · Claude", symbol: "sparkle", sample: "64%", accent: "FB923C", nativeHasIcon: true),
        .init(id: "llmpulse.antigravity", name: "LLMPulse · Antigravity", symbol: "sparkles", sample: "91%", accent: "A78BFA", nativeHasIcon: true),
        .init(id: "llmpulse.korgis", name: "LLMPulse · Korgis", symbol: "cpu", sample: "", accent: "A78BFA", nativeHasIcon: true),
        .init(id: "portpulse", name: "PortPulse", symbol: "network", sample: "3", accent: "38BDF8", nativeHasIcon: true),
        .init(id: "runnerpulse", name: "RunnerPulse", symbol: "server.rack", sample: "2/4", accent: "A78BFA", nativeHasIcon: true),
        .init(id: "displaypulse", name: "DisplayPulse", symbol: "sun.max.fill", sample: "", accent: "FACC15", nativeHasIcon: true),
        .init(id: "linkedinpulse", name: "LinkedInPulse", symbol: "bell", sample: "", accent: "60A5FA", nativeHasIcon: true),
        .init(id: "whatspulse", name: "WhatsPulse", symbol: "message", sample: "2", accent: "4ADE80", nativeHasIcon: true),
        .init(id: "terminalclip", name: "TerminalClip", symbol: "terminal", sample: "", accent: "94A3B8", nativeHasIcon: true)
    ]
    static func items(toolID: String, name: String, symbol: String) -> [Self] {
        let matches = known.filter { $0.id == toolID || $0.id.hasPrefix(toolID + ".") }
        return matches.isEmpty ? [.init(id: toolID, name: name, symbol: symbol, sample: "", accent: "60A5FA", nativeHasIcon: true)] : matches
    }
    static func item(_ id: String) -> Self {
        known.first { $0.id == id } ?? .init(id: id, name: id, symbol: "app", sample: "", accent: "60A5FA", nativeHasIcon: true)
    }
}

struct PulseAppearanceConfig: Codable, Equatable {
    var version = 1
    var preset: PulseAppearancePreset = .native
    var overrides: [String: PulseAppearanceStyle] = [:]
    func inherited(_ id: String) -> PulseAppearanceStyle {
        let accent = PulseAppearanceItem.item(id).accent
        switch preset {
        case .native: return .init()
        case .colorful: return .init(iconColor: accent, textColor: accent)
        case .softTint: return .init(iconColor: accent, backgroundColor: accent, background: .tint)
        case .colorBlocks: return .init(backgroundColor: accent, background: .solid)
        case .minimal: return .init(mode: .icon)
        }
    }
    func style(_ id: String) -> PulseAppearanceStyle { overrides[id] ?? inherited(id) }
}

enum PulseAppearanceStore {
    static let changed = Notification.Name("com.pulsehub.appearance.changed.v1")
    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PulseHub", isDirectory: true)
            .appendingPathComponent("appearance.json")
    }
    static func load(from file: URL = url) throws -> PulseAppearanceConfig {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return .init() }
        let config = try JSONDecoder().decode(PulseAppearanceConfig.self, from: data)
        guard config.version == 1 else {
            throw NSError(domain: "PulseAppearance", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unsupported appearance configuration version."])
        }
        return config
    }
    static func save(_ config: PulseAppearanceConfig, to file: URL = url) throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: file, options: .atomic)
        // The file contains UI preferences only, but keep it user-private.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #if os(macOS)
        if file == url {
            DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil, deliverImmediately: true)
        }
        #endif
    }
}
