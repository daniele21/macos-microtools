import AppKit
import Foundation
import UniformTypeIdentifiers

private let ranges: [(String, Double)] = [
    ("5 min", 300), ("1 h", 3600), ("24 h", 86400), ("7 d", 604800),
    ("30 d", 2592000), ("1 y", 31536000)
]
private let grains: [(String, Int)] = [
    ("Raw", 0), ("1 min", 60), ("1 h", 3600), ("1 d", 86400),
    ("7 d", 604800), ("30 d", 2592000)
]
private func powerText(_ watts: Double?) -> String {
    watts.map { String(format: "%.1f W", $0) } ?? "—"
}

private final class PowerChart: NSView {
    var points: [PowerPoint] = []
    var since: Double = 0
    var until: Double = 1
    var bucket: Int = 0
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let area = bounds.insetBy(dx: 4, dy: 8)
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        let plot = NSRect(x: area.minX + 42, y: area.minY + 6, width: max(1, area.width - 50), height: max(1, area.height - 30))
        let peak = points.compactMap { $0.maximum }.max() ?? 0
        let scale = max(5, (peak / 5).rounded(.up) * 5)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]
        for fraction in [0.0, 0.5, 1.0] {
            let y = plot.maxY - fraction * plot.height
            NSColor.separatorColor.setStroke()
            let grid = NSBezierPath(); grid.move(to: NSPoint(x: plot.minX,y:y)); grid.line(to: NSPoint(x:plot.maxX,y:y)); grid.lineWidth = 0.5; grid.stroke()
            (String(format: "%.0f W", scale * fraction) as NSString).draw(at: NSPoint(x: area.minX, y: y-6), withAttributes: attrs)
        }
        let duration = max(1, until - since)
        func position(_ time: Double, _ w: Double) -> NSPoint {
            NSPoint(x: plot.minX + min(1,max(0,(time-since)/duration))*plot.width,
                    y: plot.maxY - min(1,max(0,w/scale))*plot.height)
        }
        let path = NSBezierPath()
        var last: Double?
        let maxGap = Double(bucket > 0 ? bucket * 2 : 15)
        for point in points {
            guard let w = point.watts else { last = nil; continue }
            let t = bucket > 0 ? min(until, point.time + Double(bucket)/2) : point.time
            let p = position(t,w)
            if let prev = last, t - prev <= maxGap { path.line(to:p) }
            else { path.move(to:p) }
            if bucket > 0, let lo = point.minimum, let hi = point.maximum {
                NSColor.systemOrange.withAlphaComponent(0.25).setStroke()
                let band = NSBezierPath(); band.move(to:position(t,lo)); band.line(to:position(t,hi)); band.lineWidth = 1; band.stroke()
            }
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: NSRect(x:p.x-1.2,y:p.y-1.2,width:2.4,height:2.4)).fill()
            last = t
        }
        NSColor.systemOrange.setStroke(); path.lineWidth = 1.5; path.stroke()
        if points.allSatisfy({ $0.watts == nil }) {
            let label = "No valid power samples"
            let size = (label as NSString).size(withAttributes:attrs)
            (label as NSString).draw(at:NSPoint(x:plot.midX-size.width/2,y:plot.midY-size.height/2),withAttributes:attrs)
        }
        let formatter = DateFormatter(); formatter.dateFormat = duration <= 86400 ? "HH:mm" : "dd MMM"
        let left = formatter.string(from:Date(timeIntervalSince1970:since))
        let right = formatter.string(from:Date(timeIntervalSince1970:until))
        (left as NSString).draw(at:NSPoint(x:plot.minX,y:plot.maxY+6),withAttributes:attrs)
        let rightSize = (right as NSString).size(withAttributes:attrs)
        (right as NSString).draw(at:NSPoint(x:plot.maxX-rightSize.width,y:plot.maxY+6),withAttributes:attrs)
    }
}

final class PowerPulseDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let sourcePicker = NSPopUpButton()
    private let rangePicker = NSPopUpButton()
    private let grainPicker = NSPopUpButton()
    private let live = NSTextField(labelWithString: "—")
    private let sourceNote = NSTextField(wrappingLabelWithString: "")
    private let stats = NSTextField(wrappingLabelWithString: "")
    private let coverage = NSTextField(wrappingLabelWithString: "")
    private let storageNote = NSTextField(wrappingLabelWithString: "")
    private let chart = PowerChart()
    private var sampler: SMCProbe?
    private var store: PowerStore?
    private var dbPath: String?
    private var timer: Timer?
    private var latest: [PowerSource: PowerReading] = [:]
    private var storageError: String?
    private let historyQueue = DispatchQueue(label: "PowerPulse.history", qos: .utility)
    private var generation = 0
    private var historyBusy = false
    private var historyPending = false
    private var lastHistoryRefresh = 0.0

    private var selectedSource: PowerSource {
        sourcePicker.indexOfSelectedItem == 1 ? .pdtr : .pstr
    }
    private var selectedRange: Double { ranges[max(0,rangePicker.indexOfSelectedItem)].1 }
    private var selectedBucket: Int { grains[max(0,grainPicker.indexOfSelectedItem)].1 }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        #if arch(arm64)
        sampler = SMCProbe()
        #endif
        do {
            let folder = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true).appendingPathComponent("PowerPulse",isDirectory:true)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let path = folder.appendingPathComponent("power.sqlite3").path
            dbPath = path
            store = try PowerStore(path:path)
        } catch { storageError = error.localizedDescription }
        buildPopover()
        statusItem = NSStatusBar.system.statusItem(withLength: 86)
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.toolTip = "PowerPulse — internal sensor, not AC wall power"
        tick()
        let timer = Timer(timeInterval:5,repeats:true) { [weak self] _ in self?.tick() }
        self.timer = timer
        RunLoop.main.add(timer,forMode:.common)
    }
    func applicationWillTerminate(_ notification: Notification) { timer?.invalidate() }

    private func buildPopover() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.edgeInsets = NSEdgeInsets(top:14,left:16,bottom:14,right:16)
        func add(_ v: NSView, fill: Bool = true) {
            stack.addArrangedSubview(v)
            if fill { v.widthAnchor.constraint(equalTo:stack.widthAnchor,constant:-32).isActive = true }
        }
        func label(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSTextField {
            let l = NSTextField(labelWithString:text); l.font = .systemFont(ofSize:size,weight:weight); return l
        }
        add(label("PowerPulse",16,.semibold))
        sourcePicker.addItems(withTitles:PowerSource.allCases.map { $0.title })
        sourcePicker.selectItem(at:UserDefaults.standard.string(forKey:"powerSource") == "PDTR" ? 1 : 0)
        sourcePicker.target = self; sourcePicker.action = #selector(selectionChanged)
        add(sourcePicker)
        live.font = .monospacedDigitSystemFont(ofSize:34,weight:.medium)
        add(live)
        sourceNote.font = .systemFont(ofSize:11); sourceNote.textColor = .secondaryLabelColor
        add(sourceNote)
        rangePicker.addItems(withTitles:ranges.map{$0.0}); rangePicker.selectItem(at:1)
        grainPicker.addItems(withTitles:grains.map{$0.0}); grainPicker.selectItem(at:0)
        for picker in [rangePicker,grainPicker] { picker.target = self; picker.action = #selector(selectionChanged) }
        let controls = NSStackView(views:[label("Period",11),rangePicker,label("Resolution",11),grainPicker])
        controls.orientation = .horizontal; controls.spacing = 6; controls.distribution = .fillProportionally
        add(controls)
        add(chart); chart.heightAnchor.constraint(equalToConstant:150).isActive = true
        stats.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        stats.maximumNumberOfLines = 3; add(stats)
        coverage.font = .systemFont(ofSize:11); coverage.textColor = .secondaryLabelColor; add(coverage)
        storageNote.font = .systemFont(ofSize:11); storageNote.textColor = .secondaryLabelColor; add(storageNote)
        let export = NSButton(title:"Export raw CSV…",target:self,action:#selector(exportCSV))
        let folder = NSButton(title:"History folder",target:self,action:#selector(openFolder))
        let quit = NSButton(title:"Quit",target:self,action:#selector(quitApp))
        let actions = NSStackView(views:[export,folder,quit]); actions.orientation = .horizontal; actions.distribution = .fillEqually
        add(actions)
        let vc = NSViewController(); vc.view = stack
        popover.contentViewController = vc
        popover.contentSize = NSSize(width:430,height:410)
        popover.behavior = .transient
    }
    private func tick() {
        let time = Date().timeIntervalSince1970
        let uptime = ProcessInfo.processInfo.systemUptime
        for source in PowerSource.allCases {
            let raw = sampler?.read(source.rawValue,unit:"W")
            let current = PowerReading(time:time,uptime:uptime,watts:raw?.status == "sampled" ? raw?.value : nil)
            let interval = PowerInterval.between(latest[source],current)
            latest[source] = current
            do { try store?.append(source:source,reading:current,interval:interval) }
            catch { storageError = error.localizedDescription }
        }
        updateLive()
        if popover.isShown && time - lastHistoryRefresh >= (selectedRange > 3600 ? 30 : 5) { refreshHistory() }
    }
    private func updateLive() {
        let w = latest[selectedSource]?.watts
        statusItem.button?.title = "⚡ " + powerText(w)
        live.stringValue = powerText(w)
        sourceNote.stringValue = "Internal SMC candidate · unverified against wall meter"
        if w == nil { sourceNote.stringValue += " · sensor unavailable" }
        storageNote.stringValue = storageError.map { "Storage error: " + $0 } ?? "Local SQLite · original samples retained · 5 s"
        storageNote.textColor = storageError == nil ? .secondaryLabelColor : .systemRed
    }
    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        popover.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
        refreshHistory()
    }
    @objc private func selectionChanged() {
        // Limit raw chart to 24h to avoid rendering hundreds of thousands of points.
        // Raw export still works for the entire selected period, with no row limit.
        let duration = selectedRange
        if selectedBucket == 0 && duration > 86400 { grainPicker.selectItem(at:2) }
        if selectedBucket == 60 && duration > 2592000 { grainPicker.selectItem(at:2) }
        if selectedBucket == 3600 && duration > 2592000 { grainPicker.selectItem(at:3) }
        UserDefaults.standard.set(selectedSource.rawValue,forKey:"powerSource")
        updateLive()
        refreshHistory()
    }
    private func refreshHistory() {
        generation += 1
        if historyBusy { historyPending = true; return }
        guard let dbPath = dbPath else { stats.stringValue = "History unavailable"; coverage.stringValue = ""; return }
        historyBusy = true; historyPending = false
        let request = generation, source = selectedSource, bucket = selectedBucket
        let end = Date().timeIntervalSince1970, start = end-selectedRange
        lastHistoryRefresh = end
        historyQueue.async { [weak self] in
            let result = Result { () -> ([PowerPoint], PowerSummary) in
                let reader = try PowerStore(path:dbPath)
                return (try reader.points(source:source,since:start,until:end,bucket:bucket),
                        try reader.summary(source:source,since:start,until:end))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.historyBusy = false
                if request == self.generation {
                    switch result {
                    case .success(let value):
                        self.chart.points = value.0; self.chart.since = start; self.chart.until = end
                        self.chart.bucket = bucket; self.chart.needsDisplay = true
                        let s = value.1
                        let e = s.coveredSeconds > 0 ? String(format:"%.3f kWh",s.energyWh/1000) : "—"
                        self.stats.stringValue = "Avg \(powerText(s.average))  ·  Min \(powerText(s.minimum))\nPeak \(powerText(s.maximum))  ·  Energy \(e)"
                        let pct = min(100,max(0,s.coveredSeconds/(end-start)*100))
                        self.coverage.stringValue = String(format:"%.1f%% time covered · %d valid samples",pct,s.count)
                        if bucket > 0 { self.coverage.stringValue += " · UTC buckets" }
                    case .failure(let error):
                        self.chart.points = []; self.chart.needsDisplay = true
                        self.stats.stringValue = "History unavailable"
                        self.coverage.stringValue = error.localizedDescription
                    }
                }
                if self.historyPending && self.popover.isShown { self.refreshHistory() }
            }
        }
    }
    @objc private func exportCSV() {
        guard let dbPath = dbPath else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "powerpulse-\(selectedSource.rawValue).csv"
        let source = selectedSource, end = Date().timeIntervalSince1970, start = end-selectedRange
        guard panel.runModal() == .OK, let url = panel.url else { return }
        storageNote.stringValue = "Exporting…"
        historyQueue.async { [weak self] in
            let result = Result { try PowerStore(path:dbPath).exportRaw(source:source,since:start,until:end,to:url) }
            DispatchQueue.main.async { [weak self] in
                switch result {
                case .success: self?.storageNote.stringValue = "Raw CSV exported"
                case .failure(let error): self?.storageNote.stringValue = error.localizedDescription
                }
            }
        }
    }
    @objc private func openFolder() {
        if let dbPath = dbPath { NSWorkspace.shared.open(URL(fileURLWithPath:dbPath).deletingLastPathComponent()) }
    }
    @objc private func quitApp() { NSApp.terminate(nil) }
}

@main
struct PowerPulseMain {
    static func main() {
        if CommandLine.arguments.dropFirst() == ["--self-test"] {
            do {
                guard selfTest() else { throw NSError(domain:"PowerPulse",code:1) }
                try powerStoreSelfTest()
                print("PowerPulse tests passed")
            } catch {
                FileHandle.standardError.write(Data("\(error)\n".utf8))
                exit(1)
            }
            return
        }
        let app = NSApplication.shared
        let delegate = PowerPulseDelegate(); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
