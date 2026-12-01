import AppKit

final class ThermalDashboard: NSViewController {
    private let cpu = PulseMetricTile(title: "CPU", symbol: "cpu", tint: PulseUI.cpu)
    private let gpu = PulseMetricTile(title: "GPU", symbol: "square.stack.3d.up", tint: PulseUI.gpu)
    private let state = NSTextField(labelWithString: "Rilevamento…")
    private let fans = NSTextField(labelWithString: "—")
    private let fanContext = NSTextField(labelWithString: "Velocità attuale")
    private let details = NSTextField(wrappingLabelWithString: "")
    private let stats = NSTextField(wrappingLabelWithString: "")
    private let chart = ThermalHistoryView()
    private let chartFan = ThermalHistoryView()
    private let disclosure = NSButton(title: "Dettagli sensori e ventole  ›", target: nil, action: nil)
    private let advanced = NSStackView()
    private var history: [(TimeInterval, ThermalSnapshot)] = []
    private var expanded = false
    private(set) var metricRow = NSStackView()
    private(set) var contentStack = NSStackView()
    var onResize: (() -> Void)?

    override func loadView() {
        let root = NSView()
        let title = NSTextField(labelWithString: "ThermalPulse")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        let settings = NSButton(title: "⋯", target: self, action: #selector(settingsClicked(_:)))
        settings.bezelStyle = .recessed
        settings.toolTip = "Opzioni"
        let header = PulsePanel.row([title, PulsePanel.spacer(), settings])
        state.font = .systemFont(ofSize: 12, weight: .medium)
        state.alignment = .left
        metricRow = PulsePanel.row([cpu, gpu])
        metricRow.distribution = .fillEqually
        cpu.widthAnchor.constraint(equalTo: gpu.widthAnchor).isActive = true
        for tile in [cpu, gpu] { tile.heightAnchor.constraint(equalToConstant: 84).isActive = true }
        let fanTitle = NSTextField(labelWithString: "Ventole")
        fanTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        let fanIcon = NSImageView(image: NSImage(systemSymbolName: "fan", accessibilityDescription: "Ventole") ?? NSImage())
        fanIcon.contentTintColor = .secondaryLabelColor
        fanIcon.translatesAutoresizingMaskIntoConstraints = false
        fanIcon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        fanIcon.heightAnchor.constraint(equalToConstant: 20).isActive = true
        fans.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        fans.alignment = .right
        fans.lineBreakMode = .byTruncatingTail
        fanContext.font = .systemFont(ofSize: 10)
        fanContext.textColor = .secondaryLabelColor
        fanContext.alignment = .left
        let fanText = PulsePanel.column([fanTitle, fanContext], spacing: 3)
        let fanRow = PulsePanel.row([fanIcon, fanText, PulsePanel.spacer(), fans])
        let fanCard = PulsePanel.inset(fanRow, padding: 10)

        let trend = NSTextField(labelWithString: "Andamento termico")
        trend.font = .systemFont(ofSize: 13, weight: .semibold)
        let interval = NSTextField(labelWithString: "5 min")
        interval.font = .systemFont(ofSize: 11)
        interval.textColor = .secondaryLabelColor
        let trendHeader = PulsePanel.row([trend, PulsePanel.spacer(), interval])
        chart.tint = PulseUI.cpu; chart.secondaryTint = PulseUI.gpu
        chartFan.tint = .systemTeal
        for (c, h) in [(chart, CGFloat(88)), (chartFan, CGFloat(52))] {
            c.translatesAutoresizingMaskIntoConstraints = false
            c.heightAnchor.constraint(equalToConstant: h).isActive = true
        }
        let scale = NSTextField(labelWithString: "0–125 °C · 5 min fa → adesso")
        scale.font = .systemFont(ofSize: 10)
        scale.textColor = .secondaryLabelColor
        scale.alignment = .left
        let legend = PulsePanel.row([PulsePanel.legend("CPU", tint: PulseUI.cpu), PulsePanel.legend("GPU", tint: PulseUI.gpu), PulsePanel.spacer()])
        let chartCard = PulsePanel.inset(PulsePanel.column([trendHeader, chart, scale, legend], spacing: 5), padding: 10)
        for label in [details, stats] {
            label.font = .systemFont(ofSize: 11); label.textColor = .secondaryLabelColor
            label.alignment = .left; label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let fanChartTitle = NSTextField(labelWithString: "Andamento ventola più veloce · RPM")
        fanChartTitle.font = .systemFont(ofSize: 11, weight: .medium)
        advanced.orientation = .vertical; advanced.alignment = .leading; advanced.spacing = PulseUI.spacing
        for v in [details, stats, fanChartTitle, chartFan] {
            advanced.addArrangedSubview(v)
            v.leadingAnchor.constraint(equalTo: advanced.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: advanced.trailingAnchor).isActive = true
        }
        advanced.isHidden = true
        disclosure.target = self; disclosure.action = #selector(toggleDetails)
        disclosure.bezelStyle = .recessed
        let discloseRow = PulsePanel.row([disclosure, PulsePanel.spacer()])
        contentStack = PulsePanel.column([header, state, metricRow, fanCard, chartCard, discloseRow, advanced], spacing: 12)
        PulsePanel.pin(contentStack, in: root, width: 390, padding: 16)
        view = root
    }

    @objc func toggleDetails() {
        expanded.toggle()
        advanced.isHidden = !expanded
        disclosure.title = expanded ? "Nascondi dettagli  ⌄" : "Dettagli sensori e ventole  ›"
        onResize?()
    }
    @objc private func settingsClicked(_ sender: NSButton) {
        let menu = NSMenu()
        let quit = NSMenuItem(title: "Esci da ThermalPulse", action: #selector(quitClicked), keyEquivalent: "")
        quit.target = self; menu.addItem(quit)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }
    @objc private func quitClicked() { NSApp.terminate(nil) }

    func update(_ sample: ThermalSnapshot, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        _ = view
        history.append((now, sample)); history.removeAll { $0.0 < now - 300 }
        cpu.setValue(ThermalSnapshot.temperature(sample.cpu))
        gpu.setValue(ThermalSnapshot.temperature(sample.gpu))
        let thermal = thermalStatus()
        state.stringValue = "Stato termico · " + thermal.text; state.textColor = thermal.color
        fans.stringValue = sample.fanCount == 0 ? "—" : ThermalSnapshot.speed(sample.fans.compactMap { $0.rpm }.max())
        if sample.fanCount == 0 { fanContext.stringValue = "Mac senza ventole" }
        else if let fan = sample.fans.filter({ $0.rpm != nil }).max(by: { ($0.rpm ?? 0) < ($1.rpm ?? 0) }), let percent = fan.percent {
            fanContext.stringValue = String(format: "%.0f%% del massimo · %d ventole", percent, sample.fanCount ?? sample.fans.count)
        } else { fanContext.stringValue = sample.fans.contains { $0.rpm != nil } ? "Velocità massima rilevata" : "Lettura non disponibile" }
        let fanDetails = sample.fans.map { fan in
            "Ventola \(fan.index + 1): \(ThermalSnapshot.speed(fan.rpm)) · min \(ThermalSnapshot.speed(fan.minimum)) · max \(ThermalSnapshot.speed(fan.maximum)) · margine \(ThermalSnapshot.speed(fan.headroom)) · range \(fan.rangePercent.map { String(format: "%.0f%%", $0) } ?? "—")"
        }
        details.stringValue = ([sample.message ?? "", "AppleSMC · massimo sensori rilevati (CPU \(sample.cpuCount), GPU \(sample.gpuCount)) · letture indicative"] + fanDetails).filter { !$0.isEmpty }.joined(separator: "\n")
        func summary(_ name: String, _ values: [Double]) -> String {
            guard let lo = values.min(), let hi = values.max() else { return name + " —" }
            return name + String(format: " %.0f / %.0f / %.0f", lo, values.reduce(0, +) / Double(values.count), hi)
        }
        let rpms = history.map { ($0.0, $0.1.fans.compactMap { $0.rpm }.max()) }
        chart.samples = history.map { ($0.0, $0.1.cpu) }
        chart.secondarySamples = history.map { ($0.0, $0.1.gpu) }
        chartFan.samples = rpms
        chartFan.ceiling = max(1, rpms.compactMap { $0.1 }.max() ?? 0, history.flatMap { $0.1.fans.compactMap { $0.maximum } }.max() ?? 0)
        chartFan.toolTip = "Ventola max · 0–\(Int(chartFan.ceiling)) RPM"
        for c in [chart, chartFan] { c.end = now }
        stats.stringValue = "Min / media campioni / max (5 min)\n" + [
            summary("CPU °C", history.compactMap { $0.1.cpu }),
            summary("GPU °C", history.compactMap { $0.1.gpu }),
            summary("RPM", rpms.compactMap { $0.1 })
        ].joined(separator: "\n")
    }
}

final class ThermalPulse: NSObject {
    private let item = PulseMenuBar.make(id: "thermalpulse")
    private let popover = NSPopover()
    private let dashboard = ThermalDashboard()
    private let queue = DispatchQueue(label: "thermalpulse.smc", qos: .utility)
    private let sampler = ThermalSampler()
    private var inFlight = false
    private var last = -Double.infinity
    private var timer: Timer?

    override init() {
        super.init()
        PulseMenuBar.apply(item, symbol: "thermometer.medium", label: "—")
        item.button?.target = self; item.button?.action = #selector(toggle)
        popover.behavior = .transient; popover.contentViewController = dashboard
        dashboard.onResize = { [weak self] in
            guard let self = self, self.popover.isShown else { return }
            self.popover.contentSize = self.dashboard.view.fittingSize
        }
        let t = Timer(timeInterval: 5, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common); timer = t
        tick()
    }
    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item.button else { return }
        popover.contentSize = dashboard.view.fittingSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if ProcessInfo.processInfo.systemUptime - last >= 5 { tick() }
    }
    @objc private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let interval: Double = popover.isShown ? 5 : 15
        guard !inFlight, now - last >= interval else { return }
        inFlight = true; last = now
        queue.async { [weak self] in
            guard let self = self else { return }
            let sample = self.sampler.sample()
            PulseTelemetry.record("thermalpulse", metrics: ["cpu_celsius": sample.cpu, "gpu_celsius": sample.gpu, "fan_max_rpm": sample.fans.compactMap { $0.rpm }.max()], interval: 5)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.inFlight = false
                self.dashboard.update(sample)
                let label = ThermalSnapshot.temperature([sample.cpu, sample.gpu].compactMap { $0 }.max()).replacingOccurrences(of: " °C", with: "°C")
                PulseMenuBar.apply(self.item, symbol: "thermometer.medium", label: label,
                                   metric: [sample.cpu, sample.gpu].compactMap { $0 }.max())
                self.item.button?.setAccessibilityLabel("ThermalPulse · " + label)
                self.item.button?.toolTip = "ThermalPulse · massimo CPU/GPU rilevato"
                if self.popover.isShown { self.popover.contentSize = self.dashboard.view.fittingSize }
            }
        }
    }
}

#if THERMALPULSE_TEST
assert(ThermalSampler.group("Tp01") == 0 && ThermalSampler.group("Te05") == 0)
assert(ThermalSampler.group("Tg0G") == 1 && ThermalSampler.group("TH0A") == nil)
assert(ThermalSampler.validTemperature(0) == nil && ThermalSampler.validTemperature(64) == 64)
assert(ThermalSampler.validTemperature(.infinity) == nil && ThermalSampler.validRPM(0) == 0)
assert(ThermalFan(index: 0, rpm: 1200, maximum: 4800).percent == 25)
assert(ThermalFan(index: 0, rpm: 1000, maximum: 4900, minimum: 1000).rangePercent == 0)
assert(ThermalFan(index: 0, rpm: 1000, maximum: 4900, minimum: 1000).headroom == 3900)
assert(ThermalFan(index: 0, rpm: 4900, maximum: 4900, minimum: 1000).rangePercent == 100)
assert(ThermalFan(index: 0, rpm: 0, maximum: 4900, minimum: 1000).rangePercent == nil)
assert(ThermalFan(index: 0, rpm: 1000, maximum: 1000, minimum: 1000).rangePercent == nil)
assert(ThermalFan(index: 0, rpm: nil, maximum: 4800).percent == nil)
assert(ThermalFan(index: 0, rpm: 100, maximum: 0).percent == nil)
assert(ThermalSnapshot(fanCount: 0).cooling == "Senza ventole")
assert(ThermalSnapshot().cooling == "Ventole —")

_ = NSApplication.shared
let probe = ThermalDashboard()
probe.update(ThermalSnapshot(cpu: 64, gpu: 71, cpuCount: 2, gpuCount: 1, fanCount: 1, fans: [ThermalFan(index: 0, rpm: 1200, maximum: 4800)]))
let probeWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: probe.view.fittingSize.height), styleMask: [.titled], backing: .buffered, defer: false)
probeWindow.contentView = probe.view
probe.view.layoutSubtreeIfNeeded()
assert(abs(probe.view.fittingSize.width - 390) < 1)
assert(probe.metricRow.frame.width > 345)
let tiles = probe.metricRow.arrangedSubviews
assert(tiles.count == 2 && tiles.allSatisfy { $0.frame.width > 160 })
assert(abs(tiles[0].frame.width - tiles[1].frame.width) < 1)
assert(abs(probe.metricRow.frame.minX - probe.contentStack.bounds.minX) < 1)
let collapsed = probe.view.fittingSize.height
probe.toggleDetails()
probe.view.layoutSubtreeIfNeeded()
assert(probe.view.fittingSize.height > collapsed)
probe.toggleDetails()
print("ThermalPulse sampler and native dashboard smoke tests passed")
#else
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let monitor = ThermalPulse()
app.run()
#endif
