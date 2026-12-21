import AppKit
import Foundation

final class TunnelPulseApp: NSObject, NSApplicationDelegate {
    private let defaults = UserDefaults.standard
    private var config: TunnelConfig {
        TunnelConfig(binary: defaults.string(forKey: "binary") ?? TunnelConfig.defaultBinary,
                     profile: defaults.string(forKey: "profile") ?? "pausio")
    }
    private let item = PulseMenuBar.make(id: "tunnelpulse")
    private let popover = NSPopover()
    private let panel = NSViewController()
    private let heading = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private var connectItem: NSButton!
    private var restartItem: NSButton!
    private var dashboardItem: NSButton!
    private var settingsItem: NSButton!
    private var process: Process?
    private var control: FileHandle?
    private var runDirectory: URL?
    private var currentBase: URL?
    private var timer: Timer?
    private var inFlight = false
    private var generation = UUID()
    private var started: Date?
    private var state: TunnelState = .disconnected
    private var note = ""
    private var restartPending = false
    private var quitting = false
    private var history: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        popover.behavior = .transient
        let root = NSView()
        let title = NSTextField(labelWithString: "TunnelPulse")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        detail.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 11)
        message.textColor = .secondaryLabelColor
        message.maximumNumberOfLines = 4
        connectItem = button("Connetti", #selector(toggle))
        connectItem.keyEquivalent = "\r"
        restartItem = button("Riavvia", #selector(restart))
        dashboardItem = button("Log tunnel", #selector(dashboard))
        settingsItem = button("Impostazioni…", #selector(settings))
        let actions = PulsePanel.row([connectItem, restartItem])
        actions.distribution = .fillEqually
        let logs = PulsePanel.row([dashboardItem, button("Diagnostica", #selector(diagnostics))])
        logs.distribution = .fillEqually
        let layout = PulsePanel.column([
            PulsePanel.row([title, PulsePanel.spacer(), settingsItem]),
            PulsePanel.inset(PulsePanel.column([heading, detail, message], spacing: 5), padding: 10),
            actions, logs, PulsePanel.row([PulsePanel.spacer(), button("Esci", #selector(quit))])
        ], spacing: 9)
        PulsePanel.pin(layout, in: root, width: 310, padding: 12)
        panel.view = root
        popover.contentViewController = panel
        let tick = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
        updateMenu()
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        guard let anchor = item.button else { return }
        updateMenu()
        panel.view.layoutSubtreeIfNeeded()
        popover.contentSize = panel.view.fittingSize
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    private func transition(_ next: TunnelState, _ message: String = "") {
        if next != state || message != note {
            let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
            history.append("\(time)  \(next.rawValue)\(message.isEmpty ? "" : " — " + message)")
            history = Array(history.suffix(40))
        }
        state = next
        note = message
        updateMenu()
    }

    private func updateMenu() {
        let symbols: [TunnelState: String] = [
            .connected: "link", .starting: "circle.dotted", .stopping: "circle.dotted",
            .disconnected: "link.badge.plus", .degraded: "exclamationmark.triangle", .failed: "xmark.circle"
        ]
        let color: NSColor = state == .connected ? .systemGreen :
            state == .failed ? .systemRed :
            (state == .starting || state == .stopping || state == .degraded) ? .systemOrange : .secondaryLabelColor
        PulseMenuBar.applyIcon(item, symbol: symbols[state]!, preserveSymbol: true)
        item.button?.toolTip = "TunnelPulse — " + state.rawValue
        item.button?.setAccessibilityLabel("TunnelPulse, " + state.rawValue)
        heading.stringValue = state.rawValue
        heading.textColor = color
        if let started {
            let elapsed = max(0, Int(Date().timeIntervalSince(started)))
            detail.stringValue = "\(config.profile) · attivo da \(elapsed / 60) min"
        } else {
            detail.stringValue = "Profilo: " + config.profile
        }
        message.stringValue = note.isEmpty ? (state == .connected ? "Polling OpenAI confermato." : state == .disconnected ? "Connessione disponibile su richiesta." : "Controllo della connessione locale.") : note
        connectItem.title = process == nil ? "Connetti" : "Disconnetti"
        connectItem.isEnabled = state != .stopping && !quitting
        restartItem.isEnabled = process != nil && state != .stopping && !quitting
        settingsItem.isEnabled = process == nil && !quitting
        dashboardItem.isEnabled = currentBase != nil && state != .stopping
        if popover.isShown {
            panel.view.layoutSubtreeIfNeeded()
            popover.contentSize = panel.view.fittingSize
        }
    }

    @objc private func toggle() { process == nil ? start() : stop() }

    private func start() {
        guard process == nil, !quitting else { return }
        guard config.valid else {
            transition(.failed, "Configura il percorso del client e il profilo.")
            settings()
            return
        }
        let key: String?
        do { key = try RuntimeKey.read(config.profile) }
        catch { transition(.failed, "Keychain non accessibile. Controlla Impostazioni."); return }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pausio-tunnel-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                   attributes: [.posixPermissions: 0o700])
        } catch { transition(.failed, "Impossibile creare lo spazio temporaneo."); return }
        let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TunnelPulseGuard")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            try? FileManager.default.removeItem(at: directory)
            transition(.failed, "Applicazione non valida.")
            return
        }
        let child = Process()
        let pipe = Pipe()
        child.executableURL = executable
        child.arguments = ["--worker", config.binary, config.profile, directory.appendingPathComponent("health.url").path]
        child.environment = config.environment(key: key)
        child.standardInput = pipe
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async { self?.finished(finished) }
        }
        generation = UUID()
        runDirectory = directory
        control = pipe.fileHandleForWriting
        do {
            try child.run()
            process = child
            started = Date()
            transition(.starting)
        } catch {
            try? control?.close()
            control = nil
            try? FileManager.default.removeItem(at: directory)
            runDirectory = nil
            transition(.failed, "Impossibile avviare il client.")
        }
    }

    private func stop() {
        guard process != nil else { return }
        transition(.stopping)
        currentBase = nil
        generation = UUID()
        inFlight = false
        try? control?.close()
        control = nil
    }

    @objc private func restart() {
        guard process != nil, state != .stopping else { return }
        restartPending = true
        stop()
    }

    private func finished(_ child: Process) {
        guard process === child else { return }
        let expected = state == .stopping
        process = nil
        try? control?.close()
        control = nil
        if let directory = runDirectory { try? FileManager.default.removeItem(at: directory) }
        runDirectory = nil
        currentBase = nil
        started = nil
        generation = UUID()
        inFlight = false
        let restart = restartPending
        restartPending = false
        if expected { transition(.disconnected) }
        else if child.terminationStatus == 75 { transition(.failed, "Un altro tunnel gestito da Pulse è già attivo o in arresto.") }
        else if child.terminationStatus == 78 { transition(.failed, "Client non compatibile con il monitoraggio locale. Verifica tunnel-client run --help o aggiorna il client.") }
        else { transition(.failed, "Client terminato (codice \(child.terminationStatus)). Verifica profilo e credenziale.") }
        if quitting { NSApplication.shared.reply(toApplicationShouldTerminate: true) }
        else if restart { start() }
    }

    private func poll() {
        updateMenu()
        guard process?.isRunning == true, state != .stopping, !inFlight,
              let directory = runDirectory else { return }
        let urlFile = directory.appendingPathComponent("health.url")
        guard let attrs = try? urlFile.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink != true, (attrs.fileSize ?? 1000) <= 128,
              let value = try? String(contentsOf: urlFile, encoding: .utf8),
              let base = TunnelHealth.localBase(value) else {
            currentBase = nil
            if let started, Date().timeIntervalSince(started) > 15 {
                transition(.degraded, "Health URL non disponibile. Controlla il profilo o aggiorna tunnel-client.")
            }
            return
        }
        currentBase = base
        inFlight = true
        let epoch = generation
        HealthProbe().get(base) { [weak self] bytes in
            DispatchQueue.main.async {
                guard let self, self.generation == epoch, self.process?.isRunning == true else { return }
                self.inFlight = false
                let status = bytes.map { TunnelHealth.assess($0) } ?? .degraded
                if status == .connected { self.transition(.connected) }
                else if let started = self.started, Date().timeIntervalSince(started) < 15, self.state == .starting {
                    self.transition(.starting)
                } else {
                    self.transition(.degraded, "Polling o readiness non confermati. Apri i log ufficiali.")
                }
            }
        }
    }

    @objc private func dashboard() {
        guard let base = currentBase, state != .stopping,
              let url = URL(string: base.absoluteString + "/ui#logs") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func diagnostics() {
        popover.performClose(nil)
        let alert = NSAlert()
        alert.messageText = state.rawValue
        alert.informativeText = note.isEmpty ? "Eventi locali della sessione. Nessuna credenziale o log grezzo conservato." : note
        let field = NSTextField(wrappingLabelWithString: history.suffix(12).joined(separator: "\n"))
        field.frame = NSRect(x: 0, y: 0, width: 440, height: 190)
        alert.accessoryView = field
        alert.addButton(withTitle: "Chiudi")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func settings() {
        guard process == nil else { return }
        popover.performClose(nil)
        let binary = NSTextField(string: config.binary)
        let profile = NSTextField(string: config.profile)
        let key = NSSecureTextField(string: "")
        key.placeholderString = "Lascia vuoto per mantenere la chiave"
        let remove = NSButton(checkboxWithTitle: "Rimuovi la chiave salvata del profilo inserito", target: nil, action: nil)
        let fields = NSStackView(views: [
            NSTextField(labelWithString: "Percorso assoluto di tunnel-client"), binary,
            NSTextField(labelWithString: "Profilo locale già configurato"), profile,
            NSTextField(labelWithString: "Runtime API key (facoltativa, Keychain)"), key, remove
        ])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 6
        fields.frame = NSRect(x: 0, y: 0, width: 445, height: 170)
        for field in [binary, profile, key] { field.widthAnchor.constraint(equalToConstant: 440).isActive = true }
        let alert = NSAlert()
        alert.messageText = "Impostazioni TunnelPulse"
        alert.informativeText = "Usa un profilo del client ufficiale già configurato per MCP stdio. Arresta prima eventuali tunnel avviati da terminale."
        alert.accessoryView = fields
        alert.addButton(withTitle: "Salva")
        alert.addButton(withTitle: "Annulla")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let candidate = TunnelConfig(binary: binary.stringValue, profile: profile.stringValue)
        guard candidate.valid else { transition(.failed, "Percorso eseguibile o nome profilo non valido."); return }
        do {
            if remove.state == .on { try RuntimeKey.remove(candidate.profile) }
            else if !key.stringValue.isEmpty { try RuntimeKey.save(key.stringValue, profile: candidate.profile) }
        } catch { transition(.failed, "Impossibile aggiornare il Keychain."); return }
        defaults.set(candidate.binary, forKey: "binary")
        defaults.set(candidate.profile, forKey: "profile")
        transition(.disconnected)
    }

    @objc private func quit() { NSApplication.shared.terminate(nil) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard process != nil else { return .terminateNow }
        quitting = true
        restartPending = false
        stop()
        return .terminateLater
    }
}

@main
private enum TunnelPulseMain {
    static func main() {
        let application = NSApplication.shared
        let delegate = TunnelPulseApp()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        application.run()
    }
}
