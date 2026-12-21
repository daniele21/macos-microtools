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

enum PulseAppearanceRuleTarget: String, Codable, CaseIterable {
    case icon, text, both, background
    var title: String {
        switch self {
        case .icon: return "Icon"
        case .text: return "Text"
        case .both: return "Icon + text"
        case .background: return "Background"
        }
    }
}

struct PulseAppearanceRule: Codable, Equatable {
    var first: Double
    var second: Double
    var target: PulseAppearanceRuleTarget = .both
    var lowColor = "34D399"
    var mediumColor = "FACC15"
    var highColor = "F87171"

    func color(for metric: Double?) -> String? {
        guard let metric, metric.isFinite, first.isFinite, second.isFinite, first < second else { return nil }
        let color = metric < first ? lowColor : metric < second ? mediumColor : highColor
        return PulseAppearanceStyle.rgb(color) == nil ? nil : color
    }
}

struct PulseAppearanceMetric {
    let title: String
    let unit: String
    let max: Double
    let sample: Double
    let first: Double
    let second: Double
    var defaultRule: PulseAppearanceRule { .init(first: first, second: second) }
    static func forItem(_ id: String) -> Self? {
        switch id {
        case "networkpulse": return .init(title: "Combined network throughput", unit: "MB/s", max: 10000, sample: 2.5, first: 10, second: 100)
        case "powerpulse": return .init(title: "Internal power", unit: "W", max: 1000, sample: 12, first: 10, second: 25)
        case "thermalpulse": return .init(title: "Highest CPU/GPU temperature", unit: "°C", max: 150, sample: 48, first: 65, second: 85)
        case "menumeter": return .init(title: "CPU utilization", unit: "%", max: 100, sample: 24, first: 50, second: 80)
        case "llmpulse.codex", "llmpulse.claude", "llmpulse.antigravity":
            return .init(title: "5-hour quota consumed", unit: "%", max: 100, sample: 82, first: 60, second: 85)
        case "runnerpulse": return .init(title: "Running jobs", unit: "jobs", max: 100, sample: 2, first: 2, second: 4)
        default: return nil
        }
    }
}

struct PulseAppearanceStyle: Codable, Equatable {
    var symbol: String? = nil
    var iconColor: String? = nil
    var textColor: String? = nil
    var backgroundColor: String? = nil
    var background: PulseAppearanceBackground = .none
    var shape: PulseAppearanceShape = .rounded
    var mode: PulseAppearanceMode = .native
    var rule: PulseAppearanceRule? = nil

    func resolved(metric: Double?) -> Self {
        guard let rule, let color = rule.color(for: metric) else { return self }
        var result = self
        switch rule.target {
        case .icon: result.iconColor = color
        case .text: result.textColor = color
        case .both: result.iconColor = color; result.textColor = color
        case .background:
            result.backgroundColor = color
            if result.background == .none { result.background = .tint }
        }
        return result
    }

    var visualStyle: Self {
        var result = self
        result.rule = nil
        return result
    }

    static func contrastIsDark(_ hex: String?) -> Bool? {
        guard let (r, g, b) = rgb(hex) else { return nil }
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b) > 0.179
    }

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
    var stableReference: String? = nil

    static let networkRateReference = "↓ 999.9K"
    static let known: [PulseAppearanceItem] = [
        .init(id: "menumeter", name: "SystemPulse", symbol: "cpu", sample: "24%  8%  67%", accent: "60A5FA", nativeHasIcon: false),
        .init(id: "powerpulse", name: "PowerPulse", symbol: "bolt", sample: "12 W", accent: "34D399", nativeHasIcon: true),
        .init(id: "thermalpulse", name: "ThermalPulse", symbol: "thermometer.medium", sample: "48°C", accent: "FB923C", nativeHasIcon: true),
        .init(id: "llmpulse.codex", name: "LLMPulse · Codex", symbol: "chevron.left.forwardslash.chevron.right", sample: "82%", accent: "34D399", nativeHasIcon: true),
        .init(id: "llmpulse.claude", name: "LLMPulse · Claude", symbol: "sparkle", sample: "64%", accent: "FB923C", nativeHasIcon: true),
        .init(id: "llmpulse.antigravity", name: "LLMPulse · Antigravity", symbol: "sparkles", sample: "91%", accent: "A78BFA", nativeHasIcon: true),
        .init(id: "llmpulse.korgis", name: "LLMPulse · Korgis", symbol: "cpu", sample: "", accent: "A78BFA", nativeHasIcon: true),
        .init(id: "networkpulse", name: "NetworkPulse", symbol: "arrow.down.arrow.up", sample: "↓  2.4M\n↑  128K", accent: "34D399", nativeHasIcon: false, stableReference: networkRateReference),
        .init(id: "diskpulse", name: "DiskPulse", symbol: "internaldrive", sample: "", accent: "60A5FA", nativeHasIcon: true),
        .init(id: "tunnelpulse", name: "TunnelPulse", symbol: "link", sample: "", accent: "34D399", nativeHasIcon: true),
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

// Percentages deliberately have a bounded range to fit the macOS menu bar.
enum PulseAppearanceSize {
    static let minimum = 75
    static let maximum = 125
    static let standard = 100
    static let step = 5
    static func clamped(_ value: Int) -> Int { min(maximum, max(minimum, value)) }
    static func factor(_ percent: Int) -> Double { Double(clamped(percent)) / 100 }
}

struct PulseAppearanceConfig: Codable, Equatable {
    var version = 1
    var preset: PulseAppearancePreset = .native
    var overrides: [String: PulseAppearanceStyle] = [:]
    // Optional fields keep existing schema-v1 files readable.
    var globalSize: Int? = nil
    var itemSizes: [String: Int]? = nil
    var defaultSize: Int { PulseAppearanceSize.clamped(globalSize ?? PulseAppearanceSize.standard) }
    func size(for id: String) -> Int {
        PulseAppearanceSize.clamped(itemSizes?[id] ?? defaultSize)
    }
    mutating func setSize(_ percent: Int?, for id: String) {
        var sizes = itemSizes ?? [:]
        if let percent { sizes[id] = PulseAppearanceSize.clamped(percent) }
        else { sizes.removeValue(forKey: id) }
        itemSizes = sizes.isEmpty ? nil : sizes
    }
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
        for (id, style) in config.overrides {
            if let rule = style.rule {
                let maximum = PulseAppearanceMetric.forItem(id)?.max ?? 1_000_000
                guard rule.first.isFinite, rule.second.isFinite, rule.first >= 0,
                      rule.second <= maximum, rule.second - rule.first >= 1,
                      [rule.lowColor, rule.mediumColor, rule.highColor].allSatisfy({ PulseAppearanceStyle.rgb($0) != nil }) else {
                    throw NSError(domain: "PulseAppearance", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid dynamic appearance rule for " + id])
                }
            }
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
