import AppKit
import NetworkExtension
import SystemExtensions

// Explicitly invoked from settings. Passive builds remain fully usable; the
// optional signed bundle is required before requesting system authorization.
final class TrafficControl: NSObject, OSSystemExtensionRequestDelegate {
    static let providerID = "com.daniele.networkpulse.traffic"
    private var manager: NETransparentProxyManager?
    private var rules: [String: TrafficLimit] = [:]
    private var pending = false, activating = false
    private var lastSend = -Double.infinity
    private var requestID = UUID()
    private var lastConnectionStatus: NEVPNStatus?
    private var statusText = "Disabled — no traffic limits."
    private var activation: OSSystemExtensionRequest?
    private var window: NSWindow?
    private var statusLabel: NSTextField?
    private var summaryLabel: NSTextField?
    private lazy var applications = NSPopUpButton(frame: .zero, pullsDown: false)
    private lazy var down = NSTextField(string: "2")
    private lazy var up = NSTextField(string: "2")
    private lazy var duration = NSPopUpButton(frame: .zero, pullsDown: false)
    private var applyButton: NSButton?
    private var enableButton: NSButton?
    private var disableButton: NSButton?
    private var clearButton: NSButton?
    private var removeButton: NSButton?
    private var selectedID: String? { applications.selectedItem?.representedObject as? String }
    private var hasExtension: Bool {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions/\(Self.providerID).systemextension")
        return FileManager.default.fileExists(atPath: url.path)
    }
    private var connected: Bool { manager?.connection.status == .connected }
    private var session: NETunnelProviderSession? { manager?.connection as? NETunnelProviderSession }
    private func button(_ title: String, _ action: Selector) -> NSButton { NSButton(title: title, target: self, action: action) }
    func show() {
        if window == nil {
            let root = NSView()
            let title = NSTextField(labelWithString: "Temporary bandwidth limits")
            title.font = .systemFont(ofSize: 20, weight: .semibold)
            let detail = NSTextField(wrappingLabelWithString: "Optional · TCP connections opened after a cap is active. Limits expire automatically. 0 or blank = unlimited (MB/s). No bandwidth guarantee for other apps.")
            detail.textColor = .secondaryLabelColor
            let appRow = PulsePanel.row([NSTextField(labelWithString: "Application"), applications, button("Refresh", #selector(refreshApps))])
            duration.addItems(withTitles: ["15 minutes", "30 minutes", "1 hour", "2 hours"]); duration.selectItem(at: 1)
            for field in [down, up] { field.widthAnchor.constraint(equalToConstant: 65).isActive = true }
            let inputs = PulsePanel.row([NSTextField(labelWithString: "Download"), down, NSTextField(labelWithString: "Upload"), up, duration])
            let enable = button("Enable traffic control…", #selector(enable)); enableButton = enable
            let disable = button("Disable proxy…", #selector(disable)); disableButton = disable
            let apply = button("Apply temporary limit", #selector(applyRule)); applyButton = apply
            let remove = button("Remove selected limit", #selector(removeRule)); removeButton = remove
            let clear = button("Restore all now", #selector(clearRules)); clearButton = clear
            let status = NSTextField(wrappingLabelWithString: statusText); statusLabel = status
            let summary = NSTextField(wrappingLabelWithString: "No limits"); summaryLabel = summary
            let stack = PulsePanel.column([title, detail, PulsePanel.row([enable, disable]), status, appRow, inputs,
                                           PulsePanel.row([apply, remove, clear]), summary], spacing: 12)
            root.addSubview(stack); stack.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18), stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18), stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -18)])
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 480), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "NetworkPulse · Traffic Control"; w.isReleasedWhenClosed = false; w.contentView = root; w.center(); window = w
        }
        refreshApps(); render(); window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        // Discover only our configuration, never enable it on launch or open.
        if hasExtension && manager == nil && !activating { loadExisting() }
    }
    @objc private func refreshApps() {
        let previous = selectedID
        applications.removeAllItems()
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
        var seen = Set<String>()
        for app in apps.sorted(by: { ($0.localizedName ?? "") < ($1.localizedName ?? "") }) {
            guard let id = app.bundleIdentifier, seen.insert(id).inserted else { continue }
            applications.addItem(withTitle: "\(app.localizedName ?? id) (\(id))")
            applications.lastItem?.representedObject = id
            if id == previous { applications.select(applications.lastItem) }
        }
        for id in rules.keys.sorted() where !seen.contains(id) {
            applications.addItem(withTitle: id); applications.lastItem?.representedObject = id
            if id == previous { applications.select(applications.lastItem) }
        }
        render()
    }
    private func render() {
        statusLabel?.stringValue = !hasExtension ? "Passive build: install the optional signed Traffic Control edition to enable limits. See NetworkPulse README." : statusText
        enableButton?.isEnabled = hasExtension && !activating && !connected
        disableButton?.isEnabled = hasExtension && !activating && manager != nil
        applyButton?.isEnabled = connected && !activating && !pending && session != nil && selectedID != nil
        removeButton?.isEnabled = !rules.isEmpty; clearButton?.isEnabled = !rules.isEmpty
        let now = Date()
        summaryLabel?.stringValue = rules.isEmpty ? "No temporary limits requested." : rules.values.sorted(by: { $0.appID < $1.appID }).map { rule in
            func rate(_ bytes: Int?) -> String { bytes.map { String(format: "%.2f MB/s", Double($0) / 1e6) } ?? "unlimited" }
            return "\(rule.appID): ↓ \(rate(rule.download)) ↑ \(rate(rule.upload)) · \(max(0, Int(rule.expires.timeIntervalSince(now))))s remaining"
        }.joined(separator: "\n")
    }
    private func loadExisting() {
        activating = true
        NETransparentProxyManager.loadAllFromPreferences { managers, error in DispatchQueue.main.async {
            self.activating = false
            self.manager = managers?.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.providerID }
            self.statusText = error.map { "Cannot read proxy configuration: \($0.localizedDescription)" } ?? (self.connected ? "Proxy connected · no limits until requested." : "Disabled — no traffic limits.")
            self.render()
        } }
    }
    @objc private func enable() {
        guard hasExtension && !activating else { return }
        let alert = NSAlert(); alert.messageText = "Enable optional TCP traffic control?"
        alert.informativeText = "macOS will ask you to approve the system extension and network configuration. Only newly opened TCP flows matching an active application limit are proxied locally. VPNs and other proxies may affect coverage. No caps are enabled yet."
        alert.addButton(withTitle: "Continue"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        activating = true; statusText = "Waiting for system extension authorization…"; render()
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: Self.providerID, queue: .main)
        request.delegate = self; activation = request; OSSystemExtensionManager.shared.submitRequest(request)
    }
    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) { statusText = "Approve NetworkPulse in System Settings, then return here."; render() }
    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties, withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }
    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) { activating = false; activation = nil; statusText = "Extension unavailable: \(error.localizedDescription)"; render() }
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        activation = nil
        guard result == .completed else { activating = false; statusText = "Reboot required before enabling control."; render(); return }
        configure()
    }
    private func configure() {
        NETransparentProxyManager.loadAllFromPreferences { managers, error in DispatchQueue.main.async {
            if let error = error { self.failed(error); return }
            let found = managers?.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.providerID }
            let manager = found ?? NETransparentProxyManager()
            let proto = NETunnelProviderProtocol(); proto.providerBundleIdentifier = Self.providerID; proto.serverAddress = "NetworkPulse local TCP proxy"
            manager.protocolConfiguration = proto; manager.localizedDescription = "NetworkPulse Traffic Control"; manager.isEnabled = true; manager.isOnDemandEnabled = false
            manager.saveToPreferences { error in DispatchQueue.main.async {
                if let error = error { self.failed(error); return }
                manager.loadFromPreferences { error in DispatchQueue.main.async {
                    if let error = error { self.failed(error); return }
                    self.manager = manager; self.activating = false
                    do { try manager.connection.startVPNTunnel(); self.statusText = "Connecting proxy…"; self.render() } catch { self.failed(error) }
                } }
            } }
        } }
    }
    private func failed(_ error: Error) { activating = false; statusText = error.localizedDescription; render() }
    @objc private func disable() {
        let alert = NSAlert(); alert.messageText = "Disable TCP proxy?"; alert.informativeText = "All limits will be removed. Existing proxied connections may reconnect when the proxy stops."
        alert.addButton(withTitle: "Disable"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        clearRules(); guard let manager = manager else { return }; manager.connection.stopVPNTunnel(); manager.isEnabled = false
        activating = true
        manager.saveToPreferences { error in DispatchQueue.main.async {
            self.activating = false; self.statusText = error.map { "Disable configuration failed: \($0.localizedDescription)" } ?? "Disabled — no traffic limits."; self.render()
        } }
    }
    @objc private func applyRule() {
        guard connected, let app = selectedID, !pending else { return }
        func parse(_ field: NSTextField) -> Int?? {
            let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
            if raw.isEmpty || raw == "0" { return .some(nil) }
            guard let value = Double(raw), value.isFinite, (0.1...1000).contains(value) else { return nil }
            return .some(Int((value * 1e6).rounded()))
        }
        guard let download = parse(down), let upload = parse(up) else { statusText = "Use 0 (unlimited) or 0.1–1000 MB/s."; render(); return }
        let seconds = [900, 1800, 3600, 7200][max(0, duration.indexOfSelectedItem)]
        let rule = TrafficLimit(appID: app, download: download, upload: upload, expires: Date().addingTimeInterval(Double(seconds)))
        guard rule.valid(at: Date()), rules[app] != nil || rules.count < 32 else { statusText = "Choose at least one valid cap (up to 32 apps)."; render(); return }
        rules[app] = rule; send(); render()
    }
    @objc private func removeRule() { if let app = selectedID { rules.removeValue(forKey: app); send() }; render() }
    @objc private func clearRules() { rules.removeAll(); send(); render() }
    func tick() {
        guard hasExtension, manager != nil else { return }
        let now = Date(), uptime = ProcessInfo.processInfo.systemUptime
        let prior = rules.count; rules = rules.filter { $0.value.expires > now }
        if pending && uptime - lastSend > 4 { requestID = UUID(); pending = false; rules.removeAll(); statusText = "Provider not responding — any prior limits expire within 8 seconds of last accepted heartbeat." }
        let current = manager?.connection.status
        if !connected {
            rules.removeAll()
            if !activating && current != lastConnectionStatus { statusText = current == .connecting ? "Connecting proxy…" : "Proxy disconnected — no active limits." }
        } else if !pending && (prior != rules.count || uptime - lastSend >= 2 && !rules.isEmpty) { send() }
        else if !pending && rules.isEmpty && current != lastConnectionStatus { statusText = "Proxy connected · no active limits." }
        lastConnectionStatus = current
        render()
    }
    private func send() {
        guard connected, let session = session, !pending else { return }
        let now = Date(); rules = rules.filter { $0.value.expires > now }; let message = TrafficPolicyMessage(issued: now, rules: Array(rules.values))
        guard let data = try? JSONEncoder().encode(message) else { return }
        pending = true; lastSend = ProcessInfo.processInfo.systemUptime; let id = UUID(); requestID = id
        statusText = "Waiting for provider acknowledgment…"
        do { try session.sendProviderMessage(data) { reply in DispatchQueue.main.async {
            guard self.requestID == id else { return }; self.pending = false
            let response = reply.flatMap { try? JSONDecoder().decode(TrafficPolicyReply.self, from: $0) }
            guard let response = response, response.accepted, response.active == message.rules.count else {
                self.rules.removeAll(); self.statusText = "Provider rejected limits; any previous caps expire automatically."; self.render(); return
            }
            if Set(self.rules.values.map(\.appID)) != Set(message.rules.map(\.appID)) { self.send() }
            else { self.statusText = response.active == 0 ? "All limits removed." : "\(response.active) temporary limit(s) acknowledged · new TCP connections only." }
            self.render()
        } } } catch { pending = false; rules.removeAll(); statusText = "Could not reach provider; limits expire automatically." }
    }
    // Quit/sleep do not forcibly disconnect existing proxied TCP streams. Send
    // empty policy when possible; provider independently expires the lease.
    func restore() { clearRules() }
}
