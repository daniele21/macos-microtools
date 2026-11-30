import AppKit

// Reuses the existing read-only SMC transport. No privilege prompt or writes.
final class PowerSampler {
    private var smc: SMC?
    private var metadata: [PowerSource: KeyInfo] = [:]
    private var lastDiscovery = -Double.infinity
    private let session = UUID()

    func sample() -> PowerReading {
        let uptime = ProcessInfo.processInfo.systemUptime
        if uptime - lastDiscovery >= 60 {
            lastDiscovery = uptime
            smc = try? SMC(transport: AppleSMCTransport())
            metadata = [:]
            if let smc = smc {
                for source in PowerSource.allCases { metadata[source] = try? smc.info(source.rawValue) }
            }
        }
        if let smc = smc {
            for source in PowerSource.allCases {
                guard let info = metadata[source], let bytes = try? smc.raw(info),
                      let watts = PowerReading.valid(SMC.number(type: info.type, bytes: bytes)) else { continue }
                return PowerReading(time: Date(), uptime: uptime, session: session, source: source, watts: watts)
            }
        }
        return PowerReading(time: Date(), uptime: uptime, session: session, source: nil, watts: nil)
    }
}

struct PowerPresentation {
    let reading: PowerReading
    let today: PowerAggregate?
    let recent: [(TimeInterval, Double?)]
    let history: String
    let error: String?
    var costs: PowerCostHistory? = nil
}
final class PowerWorker {
    private let sampler = PowerSampler()
    private var archive: PowerArchive?
    private let directory: URL
    init(directory: URL) { self.directory = directory }
    func tick() -> PowerPresentation {
        let sample = sampler.sample()
        let defaults = UserDefaults.standard
        let price = PowerPricing(tariff: (defaults.object(forKey: "powerpulse.tariff") as? NSNumber)?.doubleValue ?? PowerPricing.defaultTariff,
                                 calibration: (defaults.object(forKey: "powerpulse.calibration") as? NSNumber)?.doubleValue ?? PowerPricing.defaultCalibration)
        PulseTelemetry.record("powerpulse", metrics: ["watts": sample.watts, "uptime_seconds": sample.uptime,
            "tariff_eur_per_kwh": price.tariff, "calibration": price.calibration],
            state: sample.source?.rawValue ?? "unavailable", interval: 0, at: sample.time, session: sample.session.uuidString)
        var archiveError: String?
        do {
            if archive == nil { archive = try PowerArchive(directory: directory, now: sample.time) }
            try archive?.append(sample)
        } catch { archiveError = "Storico non salvato: " + error.localizedDescription }
        guard let source = sample.source, let archive = archive else {
            return PowerPresentation(reading: sample, today: nil, recent: [], history: "Nessuna fonte di potenza disponibile", error: archiveError)
        }
        let today = archive.aggregate(day: archive.dayKey(sample.time), source: source)
        let rows = archive.lastDays(now: sample.time).map { day -> String in
            guard let a = archive.aggregate(day: day, source: source), a.observedSeconds > 0 else { return day + "   —" }
            return day + String(format: "   %.2f Wh · %.1f W medi · %.0f min", a.wattHours, a.averageWatts ?? 0, a.observedSeconds / 60)
        }
        return PowerPresentation(reading: sample, today: today, recent: archive.recent(now: sample.time, seconds: 3600, source: source), history: rows.joined(separator: "\n"), error: archiveError, costs: archive.costHistory(now: sample.time, source: source))
    }
}
final class PowerCostChart: NSView {
    var values: [Double?] = [] { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !values.isEmpty, bounds.width > 0, bounds.height > 4 else { return }
        let maxValue = max(0.01, values.compactMap { $0 }.max() ?? 0)
        let step = bounds.width / CGFloat(values.count)
        for (i, value) in values.enumerated() {
            let width = max(1, step * 0.65)
            let x = CGFloat(i) * step + (step - width) / 2
            let height = value.map { max(1, CGFloat($0 / maxValue) * (bounds.height - 3)) } ?? 2
            (value == nil ? NSColor.tertiaryLabelColor : NSColor.systemTeal).setFill()
            NSBezierPath(rect: NSRect(x: x, y: 1, width: width, height: height)).fill()
        }
    }
}
final class PowerDashboard: NSViewController {
    private let live = PulseMetricTile(title: "Potenza istantanea", symbol: "bolt", tint: .systemTeal)
    private let energy = PulseMetricTile(title: "Energia oggi", symbol: "calendar", tint: .systemTeal)
    private let costToday = PulseMetricTile(title: "Costo oggi · stima", symbol: "eurosign.circle", tint: .systemTeal)
    private let costSummary = NSTextField(wrappingLabelWithString: "")
    private let projection = NSTextField(wrappingLabelWithString: "")
    private let tariffLabel = NSTextField(wrappingLabelWithString: "")
    private let costRange = NSSegmentedControl(labels: ["7g", "30g"], trackingMode: .selectOne, target: nil, action: nil)
    private let costChart = PowerCostChart()
    private let costScale = NSTextField(wrappingLabelWithString: "")
    private let defaults: UserDefaults
    private var pricing: PowerPricing
    private var latest: PowerPresentation?
    private let mean = PulseMetricTile(title: "Media osservata", symbol: "chart.bar", tint: .systemTeal)
    private let source = NSTextField(labelWithString: "Rilevamento sensore…")
    private let coverage = NSTextField(labelWithString: "Copertura oggi —")
    private let warning = NSTextField(wrappingLabelWithString: "")
    private let chart = ThermalHistoryView()
    private let scale = NSTextField(labelWithString: "Ultimi 60 min · —")
    private let history = NSTextField(wrappingLabelWithString: "")
    private let disclosure = NSButton(title: "Storico giornaliero  ›", target: nil, action: nil)
    private let advanced = NSStackView()
    private let directory: URL
    private var expanded = false
    var onResize: (() -> Void)?

    init(directory: URL, defaults: UserDefaults = .standard) {
        self.directory = directory; self.defaults = defaults
        self.pricing = PowerPricing(tariff: (defaults.object(forKey: "powerpulse.tariff") as? NSNumber)?.doubleValue ?? PowerPricing.defaultTariff,
                                    calibration: (defaults.object(forKey: "powerpulse.calibration") as? NSNumber)?.doubleValue ?? PowerPricing.defaultCalibration)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:)") }
    override func loadView() {
        let root = NSView()
        let title = NSTextField(labelWithString: "PowerPulse")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        let settings = NSButton(title: "⋯", target: self, action: #selector(settingsClicked(_:)))
        settings.bezelStyle = .recessed
        let header = PulsePanel.row([title, PulsePanel.spacer(), settings])
        source.font = .systemFont(ofSize: 11, weight: .medium); source.textColor = .secondaryLabelColor
        let totals = PulsePanel.row([energy, mean]); totals.distribution = .fillEqually
        energy.widthAnchor.constraint(equalTo: mean.widthAnchor).isActive = true
        let headline = PulsePanel.row([live, costToday]); headline.distribution = .fillEqually
        for t in [live, energy, mean, costToday] { t.heightAnchor.constraint(equalToConstant: 84).isActive = true }
        for label in [costSummary, projection, tariffLabel, costScale] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        costSummary.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        costSummary.textColor = .labelColor
        let editTariff = NSButton(title: "Modifica", target: self, action: #selector(editPricing))
        editTariff.bezelStyle = .recessed
        let costCard = PulsePanel.inset(PulsePanel.column([costSummary, projection, PulsePanel.row([tariffLabel, editTariff])]), padding: 10)
        costRange.selectedSegment = 0; costRange.target = self; costRange.action = #selector(costRangeChanged)
        costChart.translatesAutoresizingMaskIntoConstraints = false
        costChart.heightAnchor.constraint(equalToConstant: 55).isActive = true
        let costTitle = NSTextField(labelWithString: "Costi giornalieri stimati")
        costTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        let costHistoryCard = PulsePanel.inset(PulsePanel.column([PulsePanel.row([costTitle, PulsePanel.spacer(), costRange]), costChart, costScale]), padding: 10)
        for label in [coverage, scale, warning] {
            label.font = .systemFont(ofSize: 11); label.textColor = .secondaryLabelColor
            label.alignment = .left
        }
        warning.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let chartTitle = NSTextField(labelWithString: "Potenza · storico non aggregato")
        chartTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        chart.tint = .systemTeal; chart.windowSeconds = 3600; chart.maximumGap = 12
        chart.translatesAutoresizingMaskIntoConstraints = false
        chart.heightAnchor.constraint(equalToConstant: 80).isActive = true
        let chartCard = PulsePanel.inset(PulsePanel.column([chartTitle, chart, scale]), padding: 10)
        history.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        history.alignment = .left; history.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let open = NSButton(title: "Apri archivio campioni", target: self, action: #selector(openArchive))
        open.bezelStyle = .recessed
        advanced.orientation = .vertical; advanced.alignment = .leading; advanced.spacing = 8
        for v in [costHistoryCard, history, PulsePanel.row([open, PulsePanel.spacer()])] {
            advanced.addArrangedSubview(v)
            v.leadingAnchor.constraint(equalTo: advanced.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: advanced.trailingAnchor).isActive = true
        }
        advanced.isHidden = true
        disclosure.target = self; disclosure.action = #selector(toggleDetails); disclosure.bezelStyle = .recessed
        let stack = PulsePanel.column([header, source, headline, totals, coverage, costCard, chartCard, warning, PulsePanel.row([disclosure, PulsePanel.spacer()]), advanced], spacing: 10)
        PulsePanel.pin(stack, in: root, width: 390, padding: 16); view = root
    }
    @objc private func toggleDetails() {
        expanded.toggle(); advanced.isHidden = !expanded
        disclosure.title = expanded ? "Nascondi storico  ⌄" : "Storico giornaliero  ›"
        onResize?()
    }
    private func euro(_ n: Double?) -> String {
        guard let n = n else { return "—" }
        let f = NumberFormatter()
        f.locale = .current; f.numberStyle = .decimal
        f.minimumFractionDigits = 2; f.maximumFractionDigits = 2
        if n > 0 && n < 0.01 { return "< " + (f.string(from: 0.01) ?? "0.01") + " €" }
        return (f.string(from: NSNumber(value: n)) ?? String(format: "%.2f", n)) + " €"
    }
    private func renderCosts() {
        let history = latest?.costs
        let week = history?.aggregate(count: 7)
        let month = history?.aggregate(count: 30)
        costToday.setValue(euro(pricing.cost(latest?.today)))
        costSummary.stringValue = "7g  " + euro(pricing.cost(week)) + "    ·    30g  " + euro(pricing.cost(month))
        projection.stringValue = "Proiezione 24/7 · 30g " + euro(pricing.projected(week, days: 30)) + " · anno " + euro(pricing.projected(week, days: 365)) + "\nMedia dei campioni osservati negli ultimi 7g."
        tariffLabel.stringValue = String(format: "%.3f €/kWh · fattore %.2f", pricing.tariff, pricing.calibration)
        let count = costRange.selectedSegment == 1 ? 30 : 7
        let rows = Array((history?.days ?? []).prefix(count).reversed())
        costChart.values = rows.map { pricing.cost($0.aggregate) }
        let observed = rows.filter { ($0.aggregate?.observedSeconds ?? 0) > 0 }.count
        let maxCost = costChart.values.compactMap { $0 }.max()
        let hours = (history?.aggregate(count: count)?.observedSeconds ?? 0) / 3600
        costScale.stringValue = "Max " + euro(maxCost) + " · " + String(format: "%d/%d giorni · %.1f h osservate", observed, count, hours) + "\nDa sinistra: giorni passati → oggi; grigio = nessun dato."
    }
    @objc private func costRangeChanged() { renderCosts(); onResize?() }
    @objc private func editPricing() {
        let alert = NSAlert()
        alert.messageText = "Costo energia"
        alert.informativeText = "Inserisci il costo variabile per kWh (IVA inclusa, senza quote fisse) e il fattore di calibrazione. La tariffa corrente ricalcola anche lo storico. Il sensore non misura la presa AC."
        alert.addButton(withTitle: "Salva"); alert.addButton(withTitle: "Annulla")
        let tariffField = NSTextField(string: String(format: "%.3f", pricing.tariff))
        let factorField = NSTextField(string: String(format: "%.2f", pricing.calibration))
        let accessory = PulsePanel.column([NSTextField(labelWithString: "Tariffa (€/kWh)"), tariffField, NSTextField(labelWithString: "Fattore di calibrazione (1 = nessuna correzione)"), factorField])
        accessory.frame = NSRect(x: 0, y: 0, width: 300, height: 110)
        alert.accessoryView = accessory
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let t = PowerPricing.parse(tariffField.stringValue), PowerPricing.validTariff(t),
              let f = PowerPricing.parse(factorField.stringValue), PowerPricing.validCalibration(f) else {
            let invalid = NSAlert(); invalid.messageText = "Valori non validi"
            invalid.informativeText = "Tariffa da 0 a 10 €/kWh; fattore maggiore di 0 e fino a 5."
            invalid.runModal(); return
        }
        pricing = PowerPricing(tariff: t, calibration: f)
        defaults.set(t, forKey: "powerpulse.tariff")
        defaults.set(f, forKey: "powerpulse.calibration")
        renderCosts(); onResize?()
    }
    @objc private func openArchive() { NSWorkspace.shared.open(directory) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func settingsClicked(_ sender: NSButton) {
        let menu = NSMenu()
        for (title, action) in [("Tariffa e calibrazione", #selector(editPricing)), ("Apri archivio campioni", #selector(openArchive)), ("Esci da PowerPulse", #selector(quit))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }
    func update(_ p: PowerPresentation) {
        _ = view
        latest = p; renderCosts()
        live.setValue(p.reading.watts.map { String(format: "%.1f W", $0) } ?? "—")
        source.stringValue = p.reading.source?.description ?? "Sensore SMC non disponibile"
        energy.setValue(p.today.flatMap { $0.observedSeconds > 0 ? String(format: "%.2f Wh", $0.wattHours) : nil } ?? "—")
        mean.setValue(p.today?.averageWatts.map { String(format: "%.1f W", $0) } ?? "—")
        coverage.stringValue = p.today.map { String(format: "Copertura oggi: %.0f min · solo intervalli osservati", $0.observedSeconds / 60) } ?? "Copertura oggi —"
        chart.samples = p.recent
        chart.end = p.reading.time.timeIntervalSince1970
        chart.ceiling = max(10, ceil((p.recent.compactMap { $0.1 }.max() ?? 0) / 10) * 10)
        scale.stringValue = "Ultimi 60 min · 0–\(Int(chart.ceiling)) W"
        history.stringValue = p.history
        warning.stringValue = p.error ?? "Costi stimati sulla tariffa corrente; misura interna, non AC alla presa."
        warning.textColor = p.error == nil ? .secondaryLabelColor : .systemOrange
    }
}
final class PowerPulse: NSObject {
    private let item = PulseMenuBar.make(id: "powerpulse")
    static func menuLabel(_ watts: Double?) -> String {
        guard let watts = watts else { return "— W" }
        return watts >= 99.95 ? String(format: "%.0f W", watts) : String(format: "%.1f W", watts)
    }
    private let popover = NSPopover()
    private let dashboard: PowerDashboard
    private let worker: PowerWorker
    private let queue = DispatchQueue(label: "powerpulse.sampling", qos: .utility)
    private var inFlight = false
    private var timer: Timer?
    override init() {
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PowerPulse/samples", isDirectory: true)
        dashboard = PowerDashboard(directory: directory); worker = PowerWorker(directory: directory)
        super.init()
        PulseMenuBar.apply(item, symbol: "bolt", label: "— W")
        item.button?.target = self; item.button?.action = #selector(toggle)
        popover.behavior = .transient; popover.contentViewController = dashboard
        dashboard.onResize = { [weak self] in
            guard let self = self, self.popover.isShown else { return }
            self.popover.contentSize = self.dashboard.view.fittingSize
        }
        let t = Timer(timeInterval: 5, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common); timer = t; tick()
    }
    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item.button else { return }
        popover.contentSize = dashboard.view.fittingSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
    @objc private func tick() {
        guard !inFlight else { return }
        inFlight = true
        queue.async { [weak self] in
            guard let self = self else { return }
            let p = self.worker.tick()
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.inFlight = false; self.dashboard.update(p)
                let label = PowerPulse.menuLabel(p.reading.watts)
                PulseMenuBar.apply(self.item, symbol: "bolt", label: label, metric: p.reading.watts)
                let exact = p.reading.watts.map { String(format: "%.1f W", $0) } ?? "— W"
                self.item.button?.toolTip = exact + " · " + (p.reading.source?.description ?? "Sensore non disponibile")
                self.item.button?.setAccessibilityLabel("PowerPulse · " + exact)
                if self.popover.isShown { self.popover.contentSize = self.dashboard.view.fittingSize }
            }
        }
    }
}

#if POWERPULSE_TEST
assert(PowerPulse.menuLabel(9.5) == "9.5 W")
assert(PowerPulse.menuLabel(99.9) == "99.9 W")
assert(PowerPulse.menuLabel(1000) == "1000 W")
assert(PowerPulse.menuLabel(nil) == "— W")
let session = UUID()
let now = Date()
func reading(_ offset: Double, _ value: Double?, _ source: PowerSource? = .board, session id: UUID = session) -> PowerReading {
    PowerReading(time: now.addingTimeInterval(offset), uptime: 100 + offset, session: id, source: source, watts: value)
}
assert(PowerReading.valid(0) == nil && PowerReading.valid(.infinity) == nil)
var bucket = PowerDay()
bucket.add(reading(0, 10)); bucket.add(reading(5, 20))
assert(abs(bucket.aggregates[.board]!.wattHours - 75.0 / 3600) < 0.00001)
bucket.add(reading(30, 20)); bucket.add(reading(35, nil, nil)); bucket.add(reading(40, 20))
assert(bucket.aggregates[.board]!.observedSeconds == 5)
bucket.add(reading(45, 50, .dcInput)); bucket.add(reading(50, 50, .board))
bucket.add(reading(55, 50, .board, session: UUID()))
assert(bucket.aggregates[.board]!.observedSeconds == 5)
assert(bucket.aggregates[.dcInput]!.observedSeconds == 0)
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("powerpulse-test-\(UUID())")
defer { try? FileManager.default.removeItem(at: tmp) }
let start = Calendar.current.startOfDay(for: now).addingTimeInterval(3600)
let sampleA = PowerReading(time: start, uptime: 100, session: session, source: .board, watts: 36)
let sampleB = PowerReading(time: start.addingTimeInterval(5), uptime: 105, session: session, source: .board, watts: 36)
let archive = try PowerArchive(directory: tmp, now: start)
try archive.append(sampleA); try archive.append(sampleB)
let reopened = try PowerArchive(directory: tmp, now: start)
assert(abs(reopened.aggregate(day: reopened.dayKey(start), source: .board)!.wattHours - 0.05) < 0.00001)
assert(reopened.recent(now: sampleB.time, seconds: 3600, source: .board).count == 2)
_ = NSApplication.shared
let pricing = PowerPricing(tariff: 0.30, calibration: 1.2)
assert(abs(pricing.cost(wattHours: 1000) - 0.36) < 0.000001)
assert(pricing.cost(PowerAggregate()) == nil)
assert(PowerPricing(tariff: 0).cost(wattHours: 1000) == 0)
assert(PowerPricing.parse("0,35") == 0.35 && !PowerPricing.validTariff(.infinity))
let old = Calendar.current.date(byAdding: .day, value: -15, to: start)!
let oldA = PowerReading(time: old, uptime: 100, session: session, source: .board, watts: 36)
let oldB = PowerReading(time: old.addingTimeInterval(5), uptime: 105, session: session, source: .board, watts: 36)
let oldArchive = try PowerArchive(directory: tmp, now: old)
try oldArchive.append(oldA); try oldArchive.append(oldB)
let monthArchive = try PowerArchive(directory: tmp, now: start)
let costs = monthArchive.costHistory(now: start, source: .board)
assert(costs.days.count == 30)
assert(abs(costs.aggregate(count: 7)!.wattHours - 0.05) < 0.000001)
assert(abs(costs.aggregate(count: 30)!.wattHours - 0.1) < 0.000001)
assert(monthArchive.costHistory(now: start, source: .dcInput).aggregate(count: 30) == nil)
assert(abs(pricing.projected(costs.aggregate(count: 7), days: 30)! - 9.3312) < 0.000001)
let menuCases: [(String, [String], CGFloat)] = [
    ("bolt", ["99.9 W", "1000 W", "— W", "9.5 W"], 85),
    ("thermometer.medium", ["125°C", "9°C", "—"], 76),
    ("server.rack", ["4/4", "—/4", "99+", ""], 70),
    ("message", ["99+", "–", "0"], 56)
]
for (symbol, labels, oldWidth) in menuCases {
    let width = PulseMenuBar.width(labels)
    assert(width < oldWidth)
    for label in labels {
        assert(PulseMenuBar.width([label]) <= width)
        let glyph = PulseMenuBar.image(symbol: symbol, label: label, width: width)
        assert(glyph.isTemplate && glyph.size.width == width - 2 * PulseMenuBar.side)
    }
}
assert(PulseMenuBar.width(["9.5 W"]) < PulseMenuBar.width(["1000 W"]))
assert(PulseMenuBar.width([""]) < PulseMenuBar.width(["4/4"]))
for symbol in ["sun.max.fill", "terminal", "checkmark.circle.fill"] {
    guard let icon = PulseMenuBar.symbol(symbol, pointSize: 14) else { fatalError("Missing symbol") }
    assert(PulseMenuBar.iconOnlyWidth(icon) == ceil(icon.size.width) + 2 * PulseMenuBar.side)
}
let tightTitle = PulseMenuBar.text("9.5 W")
assert(PulseMenuBar.nativeWidth([tightTitle]) == ceil(tightTitle.size().width) + 2 * PulseMenuBar.side)
// Exercise the real status-item API, not only the sizing helper.
let menuContractItem = PulseMenuBar.make()
PulseMenuBar.apply(menuContractItem, symbol: "bolt", label: "1000 W")
let wideMenuLength = menuContractItem.length
PulseMenuBar.apply(menuContractItem, symbol: "bolt", label: "9.5 W")
assert(menuContractItem.length == PulseMenuBar.width(["9.5 W"]))
assert(menuContractItem.length < wideMenuLength)
let coloredMenuTitle = NSAttributedString(string: "16% 4% 80%", attributes: [
    .font: PulseMenuBar.font, .foregroundColor: NSColor.systemOrange
])
PulseMenuBar.applyNativeTitle(menuContractItem, coloredMenuTitle)
assert(menuContractItem.length == PulseMenuBar.nativeWidth([coloredMenuTitle]))
let contractIcon = NSImage(size: NSSize(width: 17, height: 17))
PulseMenuBar.applyIcon(menuContractItem, image: contractIcon)
assert(menuContractItem.length == PulseMenuBar.iconOnlyWidth(contractIcon))
NSStatusBar.system.removeStatusItem(menuContractItem)
let probe = PowerDashboard(directory: tmp)
probe.update(PowerPresentation(reading: sampleB, today: reopened.aggregate(day: reopened.dayKey(start), source: .board), recent: reopened.recent(now: sampleB.time, seconds: 3600, source: .board), history: "2026-01-01   0.05 Wh", error: nil, costs: costs))
assert(abs(probe.view.fittingSize.width - 390) < 1)
print("PowerPulse gap/source integration, archive round-trip and UI tests passed")
#else
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let monitor = PowerPulse()
app.run()
#endif
