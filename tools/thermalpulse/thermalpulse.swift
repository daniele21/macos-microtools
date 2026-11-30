import AppKit

final class ThermalDashboard: NSViewController {
    private let cpu = NSTextField(labelWithString: "CPU —")
    private let gpu = NSTextField(labelWithString: "GPU —")
    private let state = NSTextField(labelWithString: "Rilevamento…")
    private let fans = NSTextField(wrappingLabelWithString: "Ventole —")
    private let details = NSTextField(wrappingLabelWithString: "")
    private let stats = NSTextField(wrappingLabelWithString: "")
    private let chartCPU = ThermalHistoryView()
    private let chartGPU = ThermalHistoryView()
    private let chartFan = ThermalHistoryView()
    private let disclosure = NSButton(checkboxWithTitle: "Dettagli sensori e ventole", target: nil, action: nil)
    private let advanced = NSStackView()
    private var history: [(TimeInterval, ThermalSnapshot)] = []
    var onResize: (() -> Void)?

    override func loadView() {
        let root = NSView()
        let title = NSTextField(labelWithString: "ThermalPulse")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        for label in [cpu, gpu] { label.font = .monospacedDigitSystemFont(ofSize: 21, weight: .semibold) }
        cpu.textColor = PulseUI.cpu; gpu.textColor = PulseUI.gpu
        let metrics = NSStackView(views: [cpu, gpu])
        metrics.orientation = .horizontal; metrics.distribution = .fillEqually
        state.font = .systemFont(ofSize: 12, weight: .medium)
        fans.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        for label in [details, stats] { label.font = .systemFont(ofSize: 11); label.textColor = .secondaryLabelColor }
        let trend = NSTextField(labelWithString: "Ultimi 5 min · CPU / GPU")
        trend.font = .systemFont(ofSize: 12, weight: .semibold)
        chartCPU.tint = PulseUI.cpu; chartGPU.tint = PulseUI.gpu; chartFan.tint = .systemTeal
        for chart in [chartCPU, chartGPU, chartFan] {
            chart.translatesAutoresizingMaskIntoConstraints = false
            chart.heightAnchor.constraint(equalToConstant: 40).isActive = true
        }
        chartCPU.toolTip = "CPU · 0–125 °C"; chartGPU.toolTip = "GPU · 0–125 °C"
        advanced.orientation = .vertical; advanced.alignment = .width; advanced.spacing = PulseUI.spacing
        for v in [details, stats, chartFan] { advanced.addArrangedSubview(v) }
        advanced.isHidden = true
        disclosure.target = self; disclosure.action = #selector(toggleDetails)
        let quit = NSButton(title: "Esci", target: self, action: #selector(quitClicked))
        quit.bezelStyle = .recessed
        let stack = NSStackView(views: [title, state, metrics, fans, trend, chartCPU, chartGPU, disclosure, advanced, quit])
        stack.orientation = .vertical; stack.alignment = .width; stack.spacing = PulseUI.spacing
        root.addSubview(stack); stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 370),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16)
        ])
        view = root
    }

    @objc private func toggleDetails() {
        advanced.isHidden = disclosure.state != .on
        onResize?()
    }
    @objc private func quitClicked() { NSApp.terminate(nil) }

    func update(_ sample: ThermalSnapshot, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        _ = view
        history.append((now, sample)); history.removeAll { $0.0 < now - 300 }
        cpu.stringValue = "CPU " + ThermalSnapshot.temperature(sample.cpu)
        gpu.stringValue = "GPU " + ThermalSnapshot.temperature(sample.gpu)
        let thermal = thermalStatus()
        state.stringValue = "Stato termico: " + thermal.text; state.textColor = thermal.color
        fans.stringValue = sample.cooling
        let fanDetails = sample.fans.map { fan in
            "Ventola \(fan.index + 1): \(ThermalSnapshot.speed(fan.rpm)) · min \(ThermalSnapshot.speed(fan.minimum)) · max \(ThermalSnapshot.speed(fan.maximum)) · margine \(ThermalSnapshot.speed(fan.headroom)) · range \(fan.rangePercent.map { String(format: "%.0f%%", $0) } ?? "—")"
        }
        details.stringValue = ([sample.message ?? "", "AppleSMC · massimo sensori rilevati (CPU \(sample.cpuCount), GPU \(sample.gpuCount)) · letture indicative"] + fanDetails).filter { !$0.isEmpty }.joined(separator: "\n")
        func summary(_ name: String, _ values: [Double]) -> String {
            guard let lo = values.min(), let hi = values.max() else { return name + " —" }
            return name + String(format: " %.0f / %.0f / %.0f", lo, values.reduce(0, +) / Double(values.count), hi)
        }
        let rpms = history.map { ($0.0, $0.1.fans.compactMap { $0.rpm }.max()) }
        chartCPU.samples = history.map { ($0.0, $0.1.cpu) }
        chartGPU.samples = history.map { ($0.0, $0.1.gpu) }
        chartFan.samples = rpms
        chartFan.ceiling = max(1, rpms.compactMap { $0.1 }.max() ?? 0, history.flatMap { $0.1.fans.compactMap { $0.maximum } }.max() ?? 0)
        chartFan.toolTip = "Ventola max · 0–\(Int(chartFan.ceiling)) RPM"
        for chart in [chartCPU, chartGPU, chartFan] { chart.end = now }
        stats.stringValue = "Min / media campioni / max (5 min)\n" + [
            summary("CPU °C", history.compactMap { $0.1.cpu }),
            summary("GPU °C", history.compactMap { $0.1.gpu }),
            summary("RPM", rpms.compactMap { $0.1 })
        ].joined(separator: "\n")
    }
}

final class ThermalPulse: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: 76)
    private let popover = NSPopover()
    private let dashboard = ThermalDashboard()
    private let queue = DispatchQueue(label: "thermalpulse.smc", qos: .utility)
    private let sampler = ThermalSampler()
    private var inFlight = false
    private var last = -Double.infinity
    private var timer: Timer?

    override init() {
        super.init()
        item.button?.title = "—"
        item.button?.image = NSImage(systemSymbolName: "thermometer.medium", accessibilityDescription: "Temperatura")
        item.button?.imagePosition = .imageLeft
        item.button?.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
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
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.inFlight = false
                self.dashboard.update(sample)
                self.item.button?.title = ThermalSnapshot.temperature([sample.cpu, sample.gpu].compactMap { $0 }.max())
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
assert(probe.view.fittingSize.width == 370)
print("ThermalPulse sampler and native dashboard smoke tests passed")
#else
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let monitor = ThermalPulse()
app.run()
#endif
