import AppKit

// ThermalPulse: read-only sampled hardware data. No AppKit access on the worker.
struct ThermalFan {
    let index: Int
    let rpm: Double?
    let maximum: Double?
    var minimum: Double? = nil
    var rangePercent: Double? {
        guard let rpm = rpm, let minimum = minimum, let maximum = maximum,
              maximum > minimum, rpm >= minimum, rpm <= maximum else { return nil }
        return (rpm - minimum) / (maximum - minimum) * 100
    }
    var headroom: Double? {
        guard let rpm = rpm, let maximum = maximum, rpm <= maximum else { return nil }
        return maximum - rpm
    }
    var percent: Double? {
        guard let rpm = rpm, let maximum = maximum, maximum > 0 else { return nil }
        return rpm / maximum * 100
    }
}
struct ThermalSnapshot {
    var cpu: Double?
    var gpu: Double?
    var cpuCount = 0
    var gpuCount = 0
    var fanCount: Int?
    var fans: [ThermalFan] = []
    var message: String?
    static func temperature(_ value: Double?) -> String {
        value.map { String(format: "%.0f °C", $0) } ?? "—"
    }
    static func speed(_ value: Double?) -> String {
        value.map { String(format: "%.0f RPM", $0) } ?? "—"
    }
    var cooling: String {
        if fanCount == 0 { return "Senza ventole" }
        let available = fans.filter { $0.rpm != nil }
        if available.isEmpty { return "Ventole —" }
        return available.map { Self.speed($0.rpm) }.joined(separator: " / ")
    }
}
final class ThermalSampler {
    // All mutable state belongs to one serial worker queue.
    private var smc: SMC?
    private var cpuKeys: [KeyInfo] = []
    private var gpuKeys: [KeyInfo] = []
    private var fanKeys: [String: KeyInfo] = [:]
    private var count: Int?
    private var lastDiscovery: TimeInterval = -.infinity
    private var partial = false

    static func group(_ key: String) -> Int? {
        if key.hasPrefix("Tp") || key.hasPrefix("Te") { return 0 }
        if key.hasPrefix("Tg") { return 1 }
        return nil
    }
    static func validTemperature(_ n: Double?) -> Double? {
        guard let n = n, n.isFinite, n > 0, n <= 125 else { return nil }
        return n
    }
    static func validRPM(_ n: Double?) -> Double? {
        guard let n = n, n.isFinite, n >= 0, n <= 30000 else { return nil }
        return n
    }
    private func number(_ info: KeyInfo) -> Double? {
        guard let smc = smc, let data = try? smc.raw(info) else { return nil }
        return SMC.number(type: info.type, bytes: data)
    }
    private func discover() throws {
        smc = SMC(transport: try AppleSMCTransport())
        guard let smc = smc else { throw SMCError.unsupported }
        cpuKeys = []; gpuKeys = []; fanKeys = [:]; count = nil; partial = false
        #if arch(arm64)
        if let total = try? smc.count() {
            for i in 0..<total {
                guard let key = try? smc.key(at: i) else { partial = true; continue }
                guard let group = Self.group(key),
                      let info = try? smc.info(key),
                      (info.type == "flt " && info.size == 4) || (info.type == "sp78" && info.size == 2),
                      Self.validTemperature(number(info)) != nil else { continue }
                if group == 0 { cpuKeys.append(info) } else { gpuKeys.append(info) }
            }
        } else { partial = true }
        #endif
        if let info = try? smc.info("FNum"), let n = number(info), n >= 0, n <= 16, n.rounded() == n {
            count = Int(n)
            for i in 0..<Int(n) {
                for suffix in ["Ac", "Mn", "Mx"] {
                    let key = String(format: "F%X%@", i, suffix)
                    if let meta = try? smc.info(key) { fanKeys[key] = meta }
                }
            }
        }
    }
    func sample() -> ThermalSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        let needsDiscovery = smc == nil || (cpuKeys.isEmpty && gpuKeys.isEmpty && count == nil)
        if needsDiscovery && now - lastDiscovery >= 60 {
            lastDiscovery = now
            do { try discover() }
            catch { smc = nil; return ThermalSnapshot(message: "AppleSMC non disponibile") }
        }
        guard smc != nil else { return ThermalSnapshot(message: "AppleSMC non disponibile") }
        let cpu = cpuKeys.compactMap { Self.validTemperature(number($0)) }
        let gpu = gpuKeys.compactMap { Self.validTemperature(number($0)) }
        let fans = (0..<(count ?? 0)).map { i -> ThermalFan in
            let prefix = String(format: "F%X", i)
            let rpm = fanKeys[prefix + "Ac"].flatMap { Self.validRPM(number($0)) }
            let max = fanKeys[prefix + "Mx"].flatMap { Self.validRPM(number($0)) }
            let min = fanKeys[prefix + "Mn"].flatMap { Self.validRPM(number($0)) }
            return ThermalFan(index: i, rpm: rpm, maximum: max, minimum: min)
        }
        let hasData = !cpu.isEmpty || !gpu.isEmpty || count == 0 || fans.contains { $0.rpm != nil }
        let result = ThermalSnapshot(cpu: cpu.max(), gpu: gpu.max(), cpuCount: cpu.count, gpuCount: gpu.count,
                                     fanCount: count, fans: fans,
                                     message: hasData ? (partial ? "Catalogo sensori parziale" : nil) : "Sensori non disponibili")
        // Reconnect on complete loss, but rate-limit discovery attempts.
        if !hasData && now - lastDiscovery >= 60 { smc = nil }
        return result
    }
}

// Timestamp-based chart, no interpolation across unavailable readings or long gaps.
final class ThermalHistoryView: NSView {
    var samples: [(TimeInterval, Double?)] = [] { didSet { needsDisplay = true } }
    var end: TimeInterval = 0 { didSet { needsDisplay = true } }
    var ceiling: Double = 125 { didSet { needsDisplay = true } }
    var tint: NSColor = .systemOrange
    var secondarySamples: [(TimeInterval, Double?)] = [] { didSet { needsDisplay = true } }
    var secondaryTint: NSColor = .systemPurple
    var windowSeconds: TimeInterval = 300 { didSet { needsDisplay = true } }
    var maximumGap: TimeInterval = 30
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let w = bounds.width, h = bounds.height
        guard w > 4, h > 4, ceiling > 0 else { return }
        let grid = NSBezierPath()
        for fraction in [0.0, 0.5, 1.0] {
            let y = 2 + CGFloat(fraction) * (h - 4)
            grid.move(to: NSPoint(x: 0, y: y)); grid.line(to: NSPoint(x: w, y: y))
        }
        NSColor.quaternaryLabelColor.setStroke(); grid.lineWidth = 0.5; grid.stroke()
        func render(_ series: [(TimeInterval, Double?)], _ color: NSColor) {
        let path = NSBezierPath()
        var previous: TimeInterval?
        var points: [NSPoint] = []
        for (time, value) in series {
            guard time >= end - windowSeconds, time <= end, let value = value, value.isFinite,
                  value >= 0, value <= ceiling else { previous = nil; continue }
            let point = NSPoint(x: CGFloat((time - end + windowSeconds) / windowSeconds) * (w - 4) + 2,
                                y: CGFloat(value / ceiling) * (h - 4) + 2)
            if let prev = previous, time - prev <= maximumGap { path.line(to: point) }
            else { path.move(to: point) }
            previous = time
            points.append(point)
        }
        color.setStroke(); path.lineWidth = 1.5; path.lineJoinStyle = .round; path.stroke()
        color.setFill()
        for p in points { NSBezierPath(ovalIn: NSRect(x: p.x-1, y: p.y-1, width: 2, height: 2)).fill() }
        }
        render(samples, tint)
        render(secondarySamples, secondaryTint)
    }
}

func thermalStatus() -> (text: String, color: NSColor) {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal:
        return ("Nominale", .systemGreen)
    case .fair:
        return ("Moderato", .systemYellow)
    case .serious:
        return ("Elevato (strozzamento)", .systemOrange)
    case .critical:
        return ("Critico", .systemRed)
    @unknown default:
        return ("Non disp.", .secondaryLabelColor)
    }
}

