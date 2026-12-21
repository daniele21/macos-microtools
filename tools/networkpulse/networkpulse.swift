import AppKit
import Foundation

// Presentation units are decimal (MB = 1,000,000 bytes), as in the shared appearance rule.
enum NetworkFormatting {
    static func bytes(_ value: Double, compact: Bool = false) -> String {
        guard value.isFinite, value >= 0 else { return "—" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var amount = value, index = 0
        while amount >= 1000 && index < units.count - 1 { amount /= 1000; index += 1 }
        let number = String(format: index == 0 || amount >= 100 ? "%.0f" : "%.1f", amount)
        return number + (compact ? "" : " ") + units[index]
    }
    static func rate(_ value: Double, compact: Bool = false) -> String {
        bytes(value, compact: compact) + "/s"
    }
    static func size(_ value: UInt64) -> String { bytes(Double(value)) }
    static func total(_ row: NetworkTraffic) -> Double { row.rate.download + row.rate.upload }
}

private struct NetworkGraphPoint {
    let time: Date
    let rate: NetworkRate?
}
private final class NetworkGraph: NSView {
    var points: [NetworkGraphPoint] = [] { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let area = bounds.insetBy(dx: 2, dy: 3)
        guard area.width > 0, area.height > 0, let end = points.last?.time else { return }
        let recent = points.filter { (0...60).contains(end.timeIntervalSince($0.time)) }
        let maximum = max(1, recent.compactMap { point in point.rate.map { max($0.download, $0.upload) } }.max() ?? 1)
        NSColor.separatorColor.withAlphaComponent(0.65).setStroke()
        for step in 0...3 {
            let y = area.minY + CGFloat(step) * area.height / 3
            let line = NSBezierPath(); line.move(to: NSPoint(x: area.minX, y: y)); line.line(to: NSPoint(x: area.maxX, y: y)); line.lineWidth = 0.5; line.stroke()
        }
        for (color, key) in [(NSColor.systemGreen, \NetworkRate.download), (.systemBlue, \NetworkRate.upload)] {
            color.setStroke(); let path = NSBezierPath(); path.lineWidth = 1.7
            var previous: Date?
            for point in recent {
                guard let rate = point.rate else { previous = nil; continue }
                let x = area.maxX - CGFloat(end.timeIntervalSince(point.time) / 60) * area.width
                let y = area.minY + CGFloat(rate[keyPath: key] / maximum) * area.height
                let location = NSPoint(x: x, y: y)
                if let before = previous, point.time.timeIntervalSince(before) <= 3.5 { path.line(to: location) }
                else { path.move(to: location) }
                previous = point.time
            }
            path.stroke()
        }
    }
}

private func networkLabel(_ title: String, size: CGFloat = 11, bold: Bool = false, secondary: Bool = false) -> NSTextField {
    let label = NSTextField(labelWithString: title)
    label.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    if secondary { label.textColor = .secondaryLabelColor }
    label.lineBreakMode = .byTruncatingTail
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
}
private final class NetworkTopRow: NSView {
    private let name = networkLabel("—", size: 12, bold: true)
    private let amount = networkLabel("", size: 11)
    private let bar = NSLevelIndicator(frame: .zero)
    override init(frame: NSRect) {
        super.init(frame: frame)
        amount.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        amount.alignment = .right
        bar.levelIndicatorStyle = .continuousCapacity
        bar.minValue = 0; bar.maxValue = 1; bar.doubleValue = 0
        bar.isEditable = false; bar.fillColor = .systemGreen
        bar.heightAnchor.constraint(equalToConstant: 5).isActive = true
        let stack = PulsePanel.column([PulsePanel.row([name, PulsePanel.spacer(), amount]), bar], spacing: 3)
        addSubview(stack); stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor), stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:)") }
    func update(_ traffic: NetworkTraffic?, maximum: Double) {
        guard let traffic = traffic else { isHidden = true; return }
        isHidden = false; name.stringValue = traffic.name; name.toolTip = traffic.name
        amount.stringValue = "↓ " + NetworkFormatting.rate(traffic.rate.download) + "  ↑ " + NetworkFormatting.rate(traffic.rate.upload)
        bar.doubleValue = min(1, NetworkFormatting.total(traffic) / max(1, maximum))
    }
}

private final class NetworkDashboard: NSViewController {
    private let download = PulseMetricTile(title: "Download", symbol: "arrow.down", tint: .systemGreen)
    private let upload = PulseMetricTile(title: "Upload", symbol: "arrow.up", tint: .systemBlue)
    private let source = networkLabel("Sampling network…", secondary: true)
    private let today = networkLabel("Today —", secondary: true)
    private let processStatus = NSTextField(wrappingLabelWithString: "Waiting for process samples…")
    private let warning = NSTextField(wrappingLabelWithString: "")
    private let graph = NetworkGraph(frame: .zero)
    private let rows = (0..<4).map { _ in NetworkTopRow(frame: .zero) }
    var showExplorer: (() -> Void)?
    var showSettings: ((NSButton) -> Void)?
    var onResize: (() -> Void)?
    override func loadView() {
        let root = NSView()
        let title = networkLabel("NetworkPulse", size: 17, bold: true)
        let settings = NSButton(title: "⋯", target: self, action: #selector(settingsClicked(_:)))
        settings.bezelStyle = .recessed; settings.toolTip = "NetworkPulse settings"
        let header = PulsePanel.row([title, PulsePanel.spacer(), settings])
        let tiles = PulsePanel.row([download, upload]); tiles.distribution = .fillEqually
        for tile in [download, upload] { tile.heightAnchor.constraint(equalToConstant: 80).isActive = true }
        graph.heightAnchor.constraint(equalToConstant: 66).isActive = true
        graph.setAccessibilityLabel("Download and upload history for the last minute")
        let chart = PulsePanel.inset(PulsePanel.column([
            PulsePanel.row([networkLabel("Last 60 seconds", bold: true), PulsePanel.spacer(), PulsePanel.legend("Down", tint: .systemGreen), PulsePanel.legend("Up", tint: .systemBlue)]), graph
        ]), padding: 9)
        for label in [processStatus, warning] {
            label.font = .systemFont(ofSize: 11); label.textColor = .secondaryLabelColor
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        var appViews: [NSView] = [networkLabel("Top applications", size: 12, bold: true)]
        appViews.append(contentsOf: rows); appViews.append(processStatus)
        let apps = PulsePanel.inset(PulsePanel.column(appViews, spacing: 7), padding: 10)
        let explorer = NSButton(title: "Network Explorer ›", target: self, action: #selector(explore)); explorer.bezelStyle = .recessed
        let layout = PulsePanel.column([header, source, tiles, chart, apps, today, warning, PulsePanel.row([PulsePanel.spacer(), explorer])], spacing: 9)
        PulsePanel.pin(layout, in: root, width: 390, padding: 14); view = root
    }
    @objc private func explore() { showExplorer?() }
    @objc private func settingsClicked(_ sender: NSButton) { showSettings?(sender) }
    func update(snapshot: NetworkSnapshot?, processes: [NetworkTraffic], processesStatus: String?, processSampled: Bool,
                recent: [NetworkGraphPoint], totals: NetworkHistoryTotal?, archiveStatus: String?) {
        _ = view
        download.setValue(snapshot?.total.map { NetworkFormatting.rate($0.rate.download) } ?? "—")
        upload.setValue(snapshot?.total.map { NetworkFormatting.rate($0.rate.upload) } ?? "—")
        source.stringValue = snapshot?.interfaceStatus ?? snapshot?.total.map { $0.name + " · physical traffic" } ?? "Waiting for interface samples…"
        source.toolTip = source.stringValue
        graph.points = recent
        let sorted = processes.sorted { NetworkFormatting.total($0) > NetworkFormatting.total($1) }.filter { NetworkFormatting.total($0) > 0 }
        for (i, row) in rows.enumerated() { row.update(i < sorted.count ? sorted[i] : nil, maximum: sorted.first.map(NetworkFormatting.total) ?? 0) }
        processStatus.stringValue = processesStatus ?? (!processSampled ? "Waiting for process samples…" : sorted.isEmpty ? "No attributed traffic in latest sample." : "Best-effort attribution; process and link totals can differ.")
        today.stringValue = totals.map { "Today   ↓ " + NetworkFormatting.size($0.received) + "   ↑ " + NetworkFormatting.size($0.sent) } ?? "Today  —"
        warning.stringValue = archiveStatus ?? ""; warning.isHidden = archiveStatus == nil
        warning.textColor = .systemOrange
        onResize?()
    }
}

// Read-only table with native column resizing, scrolling, selection and copy operations.
private final class NetworkTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll = NSScrollView()
    let table = NSTableView()
    private var rows: [[String]] = []
    private var columns: [String] = []
    override init() {
        super.init()
        table.delegate = self; table.dataSource = self; table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 24; table.allowsMultipleSelection = true; table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
    }
    func configure(_ definitions: [(String, CGFloat)]) {
        let names = definitions.map { $0.0 }
        guard columns != names else { return }
        for column in table.tableColumns { table.removeTableColumn(column) }
        columns = names; rows = []
        for (index, definition) in definitions.enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
            column.title = definition.0; column.width = definition.1; column.minWidth = 70
            table.addTableColumn(column)
        }
    }
    func render(_ values: [[String]]) { guard rows != values else { return }; rows = values; table.reloadData() }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, let index = Int(id.rawValue), rows.indices.contains(row), rows[row].indices.contains(index) else { return nil }
        let field = networkLabel(rows[row][index], size: 12); field.toolTip = field.stringValue
        field.isSelectable = true
        return field
    }
    func copyRows() {
        let selected = table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].joined(separator: "\t") : nil }
        guard !selected.isEmpty else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(selected.joined(separator: "\n"), forType: .string)
    }
}
private enum NetworkExplorerTab: Int { case interfaces, applications, connections, history }
private struct NetworkHistoryRequest: Equatable {
    let scope: Int; let range: Int
}
private struct NetworkHistoryResult {
    let request: NetworkHistoryRequest
    let columns: [(String, CGFloat)]
    let rows: [[String]]
    let state: String
}
private final class NetworkExplorer: NSObject, NSWindowDelegate, NSSearchFieldDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 810, height: 525), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    private let tabs = NSSegmentedControl(labels: ["Interfaces", "Applications", "Connections", "History"], trackingMode: .selectOne, target: nil, action: nil)
    private let scope = NSSegmentedControl(labels: ["Overall", "By application", "By interface"], trackingMode: .selectOne, target: nil, action: nil)
    private let range = NSSegmentedControl(labels: ["24h", "7d", "30d", "90d", "365d"], trackingMode: .selectOne, target: nil, action: nil)
    private let search = NSSearchField(frame: .zero)
    private let table = NetworkTable()
    private let state = NSTextField(wrappingLabelWithString: "Waiting for samples…")
    private lazy var historyControls = PulsePanel.row([scope, PulsePanel.spacer(), range])
    private var rawRows: [[String]] = []
    var changed: (() -> Void)?
    var closed: (() -> Void)?
    var tab: NetworkExplorerTab { NetworkExplorerTab(rawValue: tabs.selectedSegment) ?? .interfaces }
    var historyRequest: NetworkHistoryRequest { .init(scope: scope.selectedSegment, range: range.selectedSegment) }
    override init() {
        super.init()
        window.title = "NetworkPulse · Explorer"; window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 650, height: 340); window.delegate = self
        tabs.selectedSegment = 0; scope.selectedSegment = 0; range.selectedSegment = 0
        for control in [tabs, scope, range] { control.target = self; control.action = #selector(selectionChanged) }
        search.placeholderString = "Filter rows"; search.delegate = self; search.target = self; search.action = #selector(filterChanged)
        search.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        state.font = .systemFont(ofSize: 11); state.textColor = .secondaryLabelColor
        let copy = NSButton(title: "Copy selected", target: self, action: #selector(copyRows)); copy.bezelStyle = .recessed
        let title = networkLabel("Network Explorer", size: 18, bold: true)
        let layout = PulsePanel.column([PulsePanel.row([title, PulsePanel.spacer(), copy]), PulsePanel.row([tabs, PulsePanel.spacer(), search]), historyControls, table.scroll, state], spacing: 12)
        let root = NSView(); root.addSubview(layout); layout.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([layout.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16), layout.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16), layout.topAnchor.constraint(equalTo: root.topAnchor, constant: 16), layout.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16), table.scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 130)])
        window.contentView = root; historyControls.isHidden = true; window.center()
    }
    func show() { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); changed?() }
    func windowWillClose(_ notification: Notification) { closed?() }
    @objc private func selectionChanged() { historyControls.isHidden = tab != .history; search.stringValue = ""; changed?() }
    @objc private func copyRows() { table.copyRows() }
    @objc private func filterChanged() { applyFilter() }
    func controlTextDidChange(_ obj: Notification) { applyFilter() }
    func display(columns: [(String, CGFloat)], rows: [[String]], status: String) {
        guard window.isVisible else { return }
        table.configure(columns); rawRows = rows; state.stringValue = status; applyFilter()
    }
    private func applyFilter() {
        let filter = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        table.render(filter.isEmpty ? rawRows : rawRows.filter { row in row.contains { $0.localizedCaseInsensitiveContains(filter) } })
    }
}

private final class NetworkArchiveWorker {
    // All database operations execute on this queue. Writes are batched by the main-thread
    // scheduler so a locked database never creates an unbounded async dispatch backlog.
    private var archive: NetworkHistory?
    private func db() throws -> NetworkHistory {
        if let archive = archive { return archive }
        let opened = try NetworkHistory(); archive = opened; return opened
    }
    struct Pending {
        let date: Date
        let deltas: [NetworkHistoryDelta]
    }
    func record(_ pending: [Pending]) throws {
        let archive = try db()
        try archive.record(pending.map { NetworkHistorySample(time: $0.date, deltas: $0.deltas) })
    }
    func today(now: Date) throws -> NetworkHistoryTotal? {
        try db().totals(scope: .total, since: Calendar.current.startOfDay(for: now), until: now).first
    }
    func explore(_ request: NetworkHistoryRequest, now: Date) throws -> NetworkHistoryResult {
        let hours = [24, 168, 720, 2160, 8760][max(0, min(4, request.range))]
        let start = now.addingTimeInterval(-Double(hours * 3600))
        let db = try db()
        let columns: [(String, CGFloat)] = [(request.scope == 0 ? "Bucket start" : request.scope == 1 ? "Application" : "Interface", 300), ("Received", 150), ("Sent", 150)]
        var rows: [[String]] = []
        if request.scope == 0 {
            let formatter = DateFormatter(); formatter.dateFormat = request.range == 0 ? "MMM d, HH:mm" : "MMM d, yyyy"
            if request.range != 0 { formatter.timeZone = TimeZone(secondsFromGMT: 0) }
            let series = try db.series(scope: .total, key: "total", since: start, until: now, granularity: request.range == 0 ? .hour : .day)
            rows = series.sorted { $0.start > $1.start }.map { [formatter.string(from: $0.start), NetworkFormatting.size($0.received), NetworkFormatting.size($0.sent)] }
        } else {
            let totals = try db.totals(scope: request.scope == 1 ? .application : .interface, since: start, until: now)
            rows = totals.sorted { Double($0.received) + Double($0.sent) > Double($1.received) + Double($1.sent) }.map { [$0.label, NetworkFormatting.size($0.received), NetworkFormatting.size($0.sent)] }
        }
        return .init(request: request, columns: columns, rows: rows,
            state: rows.isEmpty ? "No recorded traffic in this period." : "Observed traffic only · daily buckets use UTC. No estimates for gaps. Interface and application totals are separate; do not sum them.")
    }
}

private final class NetworkPulseApp: NSObject, NSApplicationDelegate {
    private let item = PulseMenuBar.make(id: "networkpulse")
    private let traffic = TrafficControl()
    private let popover = NSPopover()
    private let dashboard = NetworkDashboard(nibName: nil, bundle: nil)
    private let explorer = NetworkExplorer()
    private let linkMonitor = NetworkMonitor()
    private let processMonitor = NetworkMonitor()
    private let connectionMonitor = NetworkMonitor()
    private let archiveWorker = NetworkArchiveWorker()
    private let linkQueue = DispatchQueue(label: "networkpulse.interfaces", qos: .utility)
    private let processQueue = DispatchQueue(label: "networkpulse.processes", qos: .utility)
    private let connectionQueue = DispatchQueue(label: "networkpulse.connections", qos: .utility)
    private let archiveQueue = DispatchQueue(label: "networkpulse.archive", qos: .utility)
    private var timer: Timer?
    private var linkBusy = false, processBusy = false, connectionBusy = false, archiveBusy = false
    private var lastProcess = -Double.infinity, lastConnection = -Double.infinity, lastArchive = -Double.infinity
    private var snapshot: NetworkSnapshot?
    private var processes: [NetworkTraffic] = []
    private var processesStatus: String?
    private var processSampled = false
    private var connections: [NetworkConnection] = []
    private var connectionsStatus: String?
    private var connectionSampled = false
    private var recent: [NetworkGraphPoint] = []
    private var today: NetworkHistoryTotal?
    private var archiveStatus: String?
    private var historyResult: NetworkHistoryResult?
    private var pending: [NetworkArchiveWorker.Pending] = []
    private var archiveDropped = false
    private var sampleGeneration = 0
    private var archiveGeneration = 0
    private var sleeping = false
    private let defaults = UserDefaults.standard
    private var compact: Bool { defaults.bool(forKey: "networkpulse.compact") }
    private var historyEnabled: Bool { defaults.object(forKey: "networkpulse.history") as? Bool ?? true }
    private static let revealNotification = Notification.Name("com.daniele.networkpulse.reveal")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        item.isVisible = !defaults.bool(forKey: "networkpulse.hidden")
        item.button?.target = self; item.button?.action = #selector(togglePopover)
        popover.behavior = .transient; popover.contentViewController = dashboard
        dashboard.showExplorer = { [weak self] in self?.popover.performClose(nil); self?.explorer.show() }
        dashboard.showSettings = { [weak self] sender in self?.settings(sender) }
        dashboard.onResize = { [weak self] in
            guard let self = self, self.popover.isShown else { return }
            self.popover.contentSize = self.dashboard.view.fittingSize
        }
        explorer.changed = { [weak self] in
            guard let self = self else { return }
            if self.explorer.tab == .connections { self.lastConnection = -Double.infinity }
            if self.explorer.tab == .history { self.lastArchive = -Double.infinity }
            self.renderExplorer(); self.tick()
        }
        explorer.closed = { [weak self] in self?.lastConnection = -Double.infinity }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(reveal(_:)), name: Self.revealNotification, object: nil, suspensionBehavior: .deliverImmediately)
        let notifications = NSWorkspace.shared.notificationCenter
        notifications.addObserver(self, selector: #selector(willSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        notifications.addObserver(self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        updateMenu()
        let timer = Timer(timeInterval: 1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        self.timer = timer; RunLoop.main.add(timer, forMode: .common); tick()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        restoreMenu(); return false
    }
    @objc private func reveal(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.restoreMenu() }
    }
    static func sendReveal() {
        DistributedNotificationCenter.default().postNotificationName(revealNotification, object: nil, userInfo: nil, deliverImmediately: true)
    }
    private func restoreMenu() {
        defaults.set(false, forKey: "networkpulse.hidden"); item.isVisible = true; updateMenu()
    }
    @objc private func willSleep(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.traffic.restore(); self.sleeping = true; self.sampleGeneration += 1
            self.linkQueue.async { self.linkMonitor.reset() }
            self.processQueue.async { self.processMonitor.reset() }
            self.connectionQueue.async { self.connectionMonitor.reset() }
        }
    }
    @objc private func didWake(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.sleeping = false; self.snapshot = nil; self.processes = []; self.processSampled = false; self.recent = []
            self.connections = []; self.connectionSampled = false
            self.lastProcess = -.infinity; self.lastConnection = -.infinity
            self.updateMenu(); self.tick()
        }
    }
    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item.button else { return }
        renderDashboard(); popover.contentSize = dashboard.view.fittingSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
    @objc private func tick() {
        traffic.tick()
        guard !sleeping else { return }
        let generation = sampleGeneration
        let now = ProcessInfo.processInfo.systemUptime
        if !linkBusy {
            linkBusy = true
            linkQueue.async {
                let result = self.linkMonitor.sample(includeProcesses: false)
                DispatchQueue.main.async {
                    self.linkBusy = false; guard generation == self.sampleGeneration else { return }
                    self.snapshot = result
                    self.recent.append(.init(time: result.time, rate: result.total?.rate))
                    self.recent.removeAll { result.time.timeIntervalSince($0.time) > 300 }
                    self.enqueue(result, includeLinks: true)
                    self.updateMenu(); self.refreshVisible()
                }
            }
        }
        if !processBusy && now - lastProcess >= 2 {
            processBusy = true; lastProcess = now
            processQueue.async {
                let result = self.processMonitor.sample(includeProcesses: true, includeInterfaces: false)
                DispatchQueue.main.async {
                    self.processBusy = false; guard generation == self.sampleGeneration else { return }
                    self.processes = result.processes; self.processesStatus = result.processStatus; self.processSampled = true
                    self.enqueue(result, includeLinks: false)
                    self.refreshVisible()
                }
            }
        }
        if explorer.window.isVisible && explorer.tab == .connections && !connectionBusy && now - lastConnection >= 5 {
            connectionBusy = true; lastConnection = now
            connectionQueue.async {
                let result = self.connectionMonitor.sample(includeProcesses: false, includeConnections: true, includeInterfaces: false)
                DispatchQueue.main.async {
                    self.connectionBusy = false; guard generation == self.sampleGeneration else { return }
                    self.connections = result.connections ?? []; self.connectionsStatus = result.connectionStatus; self.connectionSampled = true
                    if self.explorer.window.isVisible && self.explorer.tab == .connections { self.renderExplorer() }
                }
            }
        }
        if !archiveBusy, now - lastArchive >= 5 { flushArchive(now: now) }
    }
    private func enqueue(_ snapshot: NetworkSnapshot, includeLinks: Bool) {
        guard historyEnabled else { return }
        var deltas: [NetworkHistoryDelta] = []
        if includeLinks {
            if let total = snapshot.total { deltas.append(.init(scope: .total, key: "total", label: total.name, received: total.bytes.received, sent: total.bytes.sent)) }
            deltas.append(contentsOf: snapshot.interfaces.map { .init(scope: .interface, key: $0.name, label: $0.name, received: $0.bytes.received, sent: $0.bytes.sent) })
        } else {
            deltas = snapshot.processes.map { .init(scope: .application, key: $0.name, label: $0.name, received: $0.bytes.received, sent: $0.bytes.sent) }
        }
        guard !deltas.isEmpty else { return }
        // Bound memory if a disk operation hangs. Failed transactions are surfaced, not silently replayed.
        guard pending.count < 600 else { archiveDropped = true; archiveStatus = "History queue full; some samples omitted."; return }
        pending.append(.init(date: snapshot.time, deltas: deltas))
    }
    private func flushArchive(now: Double) {
        let request = explorer.window.isVisible && explorer.tab == .history ? explorer.historyRequest : nil
        guard historyEnabled || request != nil else { return }
        archiveBusy = true; lastArchive = now
        let batch = pending; pending.removeAll(keepingCapacity: true)
        let generation = archiveGeneration, enabled = historyEnabled, dropped = archiveDropped
        archiveQueue.async {
            var totals: NetworkHistoryTotal?, result: NetworkHistoryResult?, errorMessage: String?
            do {
                if enabled { try self.archiveWorker.record(batch); totals = try self.archiveWorker.today(now: Date()) }
                if let request = request { result = try self.archiveWorker.explore(request, now: Date()) }
            } catch { errorMessage = "History unavailable: " + error.localizedDescription }
            let capturedTotals = totals, capturedResult = result, capturedError = errorMessage
            DispatchQueue.main.async {
                self.archiveBusy = false; guard generation == self.archiveGeneration else { return }
                self.today = capturedTotals
                if let capturedResult = capturedResult { self.historyResult = capturedResult }
                else if capturedError != nil { self.historyResult = nil }
                self.archiveStatus = capturedError ?? (dropped ? "History queue overflowed; some samples were omitted." : !enabled ? "History recording paused." : nil)
                self.refreshVisible()
            }
        }
    }
    private func updateMenu() {
        let rate = snapshot?.total?.rate
        let rows = PulseMenuBar.StableRows(NetworkMenuRate.lines(rate, combined: compact), reference: PulseAppearanceItem.networkRateReference)
        // Direction glyphs already identify the metric; .icon/.both and custom
        // symbols remain available through the shared PulseAppearance renderer.
        PulseMenuBar.apply(item, rows: rows, metric: rate.map { ($0.download + $0.upload) / 1_000_000 })
        let exact = rate.map { "Download " + NetworkFormatting.rate($0.download) + " · Upload " + NetworkFormatting.rate($0.upload) } ?? "Traffic unavailable"
        item.button?.toolTip = "NetworkPulse · " + exact; item.button?.setAccessibilityLabel("NetworkPulse · " + exact)
    }
    private func refreshVisible() {
        if popover.isShown { renderDashboard() }
        if explorer.window.isVisible { renderExplorer() }
    }
    private func renderDashboard() {
        dashboard.update(snapshot: snapshot, processes: processes, processesStatus: processesStatus, processSampled: processSampled,
                         recent: recent, totals: today, archiveStatus: archiveStatus)
    }
    private func renderExplorer() {
        let trafficColumns: [(String, CGFloat)] = [("Name", 230), ("Download/s", 120), ("Upload/s", 120), ("Received (interval)", 155), ("Sent (interval)", 150)]
        func trafficRows(_ values: [NetworkTraffic]) -> [[String]] {
            values.sorted { NetworkFormatting.total($0) > NetworkFormatting.total($1) }.map { [$0.name, NetworkFormatting.rate($0.rate.download), NetworkFormatting.rate($0.rate.upload), NetworkFormatting.size($0.bytes.received), NetworkFormatting.size($0.bytes.sent)] }
        }
        switch explorer.tab {
        case .interfaces:
            explorer.display(columns: trafficColumns, rows: trafficRows(snapshot?.interfaces ?? []), status: snapshot?.interfaceStatus ?? "Physical links form the total. Virtual interfaces, VPN tunnels and loopback are shown separately; do not sum all interfaces.")
        case .applications:
            explorer.display(columns: trafficColumns, rows: trafficRows(processes), status: processesStatus ?? (!processSampled ? "Waiting for process samples…" : "Best-effort application attribution. Short-lived or inaccessible processes may be missing; process and physical-link totals are not directly comparable."))
        case .connections:
            let columns: [(String, CGFloat)] = [("Application", 160), ("PID", 70), ("Protocol", 80), ("Local", 180), ("Remote", 190), ("State", 100), ("Scope", 110)]
            explorer.display(columns: columns, rows: connections.map { [$0.process, String($0.pid), $0.proto, $0.local, $0.remote, $0.state, $0.scope.rawValue] }, status: connectionsStatus ?? (!connectionSampled ? "Waiting for connection snapshot…" : "Observed sockets, not full packet capture; local/Internet classification is a best-effort estimate. Numeric endpoints; no active DNS lookups."))
        case .history:
            if let result = historyResult, result.request == explorer.historyRequest { explorer.display(columns: result.columns, rows: result.rows, status: result.state) }
            else { explorer.display(columns: [("History", 350)], rows: [], status: archiveStatus ?? "Loading history…") }
        }
    }
    private func settings(_ sender: NSButton) {
        let menu = NSMenu()
        for (title, selector) in [(compact ? "Show separate download and upload" : "Use compact total traffic", #selector(toggleCompact)),
                                  (historyEnabled ? "Pause history recording" : "Resume history recording", #selector(toggleHistory)),
                                  ("Temporary bandwidth limits…", #selector(showTrafficControl)),
                                  ("Hide menu item (keep monitoring)", #selector(hideMenu)),
                                  ("Quit NetworkPulse", #selector(quit))] {
            let entry = NSMenuItem(title: title, action: selector, keyEquivalent: ""); entry.target = self; menu.addItem(entry)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }
    @objc private func showTrafficControl() { popover.performClose(nil); traffic.show() }
    @objc private func toggleCompact() { defaults.set(!compact, forKey: "networkpulse.compact"); updateMenu() }
    @objc private func toggleHistory() {
        defaults.set(!historyEnabled, forKey: "networkpulse.history")
        archiveGeneration += 1
        if !historyEnabled { pending.removeAll(); today = nil; archiveStatus = "History recording paused." }
        else { archiveStatus = nil; lastArchive = -.infinity }
        refreshVisible()
    }
    @objc private func hideMenu() {
        popover.performClose(nil)
        let alert = NSAlert(); alert.messageText = "Hide NetworkPulse?"
        alert.informativeText = "Monitoring continues in the background. Reopen NetworkPulse to restore the menu item, or run its executable with --show-menu. You can also stop the app in PulseHub."
        alert.addButton(withTitle: "Hide"); alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        defaults.set(true, forKey: "networkpulse.hidden"); item.isVisible = false
    }
    @objc private func quit() { NSApp.terminate(nil) }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Give normal Quit a bounded attempt to flush recent pending samples.
        traffic.restore(); timer?.invalidate(); sampleGeneration += 1
        let batch = pending; pending.removeAll()
        guard historyEnabled, !batch.isEmpty else { return .terminateNow }
        let group = DispatchGroup(); group.enter()
        archiveQueue.async { defer { group.leave() }; try? self.archiveWorker.record(batch) }
        _ = group.wait(timeout: .now() + 2)
        return .terminateNow
    }
}

@main
private enum NetworkPulseMain {
    static func main() {
        if CommandLine.arguments.contains("--show-menu") {
            // Persist reveal for a stopped app and notify an already running instance.
            if let domain = Bundle.main.bundleIdentifier {
                let prefs = UserDefaults(suiteName: domain) ?? .standard
                prefs.set(false, forKey: "networkpulse.hidden")
            } else { UserDefaults.standard.set(false, forKey: "networkpulse.hidden") }
            NetworkPulseApp.sendReveal(); return
        }
        if CommandLine.arguments.contains("--smoke") {
            let monitor = NetworkMonitor()
            _ = monitor.sample(includeProcesses: false)
            Thread.sleep(forTimeInterval: 1)
            let links = monitor.sample(includeProcesses: false)
            _ = monitor.sample(includeProcesses: true, includeInterfaces: false)
            Thread.sleep(forTimeInterval: 1)
            let processes = monitor.sample(includeProcesses: true, includeInterfaces: false)
            let connections = monitor.sample(includeProcesses: false, includeConnections: true, includeInterfaces: false)
            print("Interfaces: \(links.interfaces.count), physical total: \(links.total == nil ? "unavailable" : "available") · \(links.interfaceStatus ?? "OK")")
            print("Processes: \(processes.processes.count) · \(processes.processStatus ?? "OK (visibility limited to accessible processes)")")
            print("Connections: \(connections.connections?.count ?? 0) · \(connections.connectionStatus ?? "OK")")
            return
        }
        let app = NSApplication.shared; let delegate = NetworkPulseApp(); app.delegate = delegate
        app.run()
    }
}
