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
    private let serviceLabel = NSTextField(wrappingLabelWithString: "")
    private var serviceItem: NSButton!
    private var openServiceItem: NSButton!
    private var startServiceItem: NSButton!
    private var stopServiceItem: NSButton!
    private var serviceStopping = false
    // The tunnel and the local service have independent lifecycles. The gate
    // runs either from its own button or, only when opted in, before the tunnel.
    private var servicePreparing = false
    private var tunnelAfterService = false
    private var serviceWatched = false
    private var serviceGeneration = UUID()
    private var serviceNote = ""
    private var serviceInFlight = false
    private var servicePhase: LocalServicePhase = .disabled
    private var serviceConfig: LocalServiceConfig {
        LocalServiceConfig.load(profile: config.profile, defaults: defaults)
    }
    private let serviceLauncher = LocalServiceLauncher()
    private lazy var serviceGate = LocalServiceGate(probe: { config, completion in
        LocalServiceProbe().get(config) { reply in
            DispatchQueue.main.async { completion(reply) }
        }
    }, launch: { [weak self] config in self?.serviceLauncher.launch(config) ?? false }, exited: { [weak self] in self?.serviceLauncher.exited ?? false })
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
        serviceItem = button("Servizio locale…", #selector(serviceSettings))
        openServiceItem = button("Apri servizio", #selector(openService))
        startServiceItem = button("Avvia servizio", #selector(toggleService))
        stopServiceItem = button("Arresta servizio", #selector(stopService))
        serviceLabel.font = .systemFont(ofSize: 11)
        serviceLabel.textColor = .secondaryLabelColor
        serviceLabel.maximumNumberOfLines = 3
        servicePhase = serviceConfig.enabled ? .unchecked : .disabled
        let actions = PulsePanel.row([connectItem, restartItem])
        actions.distribution = .fillEqually
        let logs = PulsePanel.row([dashboardItem, button("Diagnostica", #selector(diagnostics))])
        logs.distribution = .fillEqually
        let serviceActions = PulsePanel.row([startServiceItem, stopServiceItem])
        serviceActions.distribution = .fillEqually
        let serviceTools = PulsePanel.row([openServiceItem, button("Log servizio", #selector(serviceDiagnostics))])
        serviceTools.distribution = .fillEqually
        let layout = PulsePanel.column([
            PulsePanel.row([title, PulsePanel.spacer(), settingsItem]),
            PulsePanel.inset(PulsePanel.column([heading, detail, message], spacing: 5), padding: 10),
            actions, logs,
            PulsePanel.inset(serviceLabel, padding: 8),
            serviceActions, serviceTools,
            PulsePanel.row([serviceItem, PulsePanel.spacer(), button("Esci", #selector(quit))])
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
        let service = serviceConfig
        let phase = service.enabled ? servicePhase : .disabled
        var serviceText = "Servizio locale: " + phase.rawValue
        if service.startsWithTunnel { serviceText += " · avvio con il tunnel" }
        if service.enabled && !serviceNote.isEmpty { serviceText += "\n" + serviceNote }
        serviceLabel.stringValue = serviceText
        serviceLabel.textColor = phase == .ready ? .systemGreen : phase == .stopping ? .systemOrange :
            (phase == .conflict || phase == .launchFailed || phase == .timeout) ? .systemOrange : .secondaryLabelColor
        let chained = servicePreparing && tunnelAfterService
        connectItem.title = chained ? "Annulla" : (process == nil ? "Connetti" : "Disconnetti")
        connectItem.isEnabled = state != .stopping && !quitting
        restartItem.isEnabled = process != nil && state != .stopping && !quitting
        settingsItem.isEnabled = process == nil && !servicePreparing && !serviceStopping && !quitting
        serviceItem.isEnabled = !servicePreparing && !serviceStopping && !quitting
        startServiceItem.title = servicePreparing ? "Annulla avvio" : (phase == .ready ? "Verifica servizio" : "Avvia servizio")
        startServiceItem.isEnabled = service.enabled && !serviceStopping && !quitting
        stopServiceItem.isEnabled = service.enabled && !servicePreparing && !serviceStopping && !quitting
        openServiceItem.isEnabled = service.enabled && service.discoveredEndpoint.0 != nil && !quitting
        dashboardItem.isEnabled = currentBase != nil && state != .stopping
        if popover.isShown {
            panel.view.layoutSubtreeIfNeeded()
            popover.contentSize = panel.view.fittingSize
        }
    }

    @objc private func toggle() {
        if process != nil { stop() }
        else if servicePreparing && tunnelAfterService { cancelService() }
        else { start() }
    }

    // Connetti starts only the tunnel unless the profile explicitly opted in
    // to bring the local service up first.
    private func start() {
        guard process == nil, !(servicePreparing && tunnelAfterService), !quitting else { return }
        guard config.valid else {
            transition(.failed, "Configura il percorso del client e il profilo.")
            settings()
            return
        }
        let service = serviceConfig
        guard service.startsWithTunnel else { startTunnel(); return }
        tunnelAfterService = true
        transition(.starting, "Verifica del servizio locale prima del tunnel…")
        if !servicePreparing { prepareService(service) }
    }

    @objc private func toggleService() {
        if servicePreparing { cancelService(); return }
        let service = serviceConfig
        guard service.enabled, !serviceStopping, !quitting else { return }
        prepareService(service)
    }

    private func serviceMessage(_ phase: LocalServicePhase) -> String {
        switch phase {
        case .ready: return ""
        case .conflict: return "La porta risponde ma il servizio non corrisponde. Nessun avvio."
        case .launchFailed: return "Il servizio non è partito o è terminato. Apri Log servizio."
        case .disabled: return ""
        default: return "Servizio non raggiungibile entro il timeout. Verifica discovery, endpoint e log del servizio."
        }
    }

    private func prepareService(_ service: LocalServiceConfig) {
        guard !servicePreparing, !serviceStopping, !quitting else { return }
        servicePreparing = true
        serviceInFlight = false
        serviceWatched = true
        serviceGeneration = UUID()
        serviceNote = ""
        serviceGate.prepare(service, progress: { [weak self] phase in
            guard let self, self.servicePreparing else { return }
            self.servicePhase = phase
            if self.tunnelAfterService && self.process == nil {
                self.transition(.starting, phase == .starting ? "Avvio del servizio locale…" : "Verifica dell'endpoint locale…")
            } else { self.updateMenu() }
        }, completion: { [weak self] phase in
            guard let self, self.servicePreparing, !self.quitting else { return }
            self.servicePreparing = false
            self.servicePhase = phase
            self.serviceNote = self.serviceMessage(phase)
            self.log("Servizio locale: " + phase.rawValue)
            let chained = self.tunnelAfterService
            self.tunnelAfterService = false
            guard chained, self.process == nil else { self.updateMenu(); return }
            if phase == .ready { self.startTunnel() }
            else { self.transition(.failed, "Tunnel non avviato: servizio locale non pronto. Disattiva «Avvia insieme al tunnel» per collegare solo il tunnel.") }
        })
    }

    @objc private func stopService() {
        let service = serviceConfig
        guard service.enabled, !servicePreparing, !serviceStopping, !quitting else { return }
        popover.performClose(nil)
        let pids = LocalServiceProcess.find(service)
        guard !pids.isEmpty else {
            serviceNote = "Nessun processo con il comando configurato. Un servizio avviato con un comando diverso non viene toccato."
            log("Arresto servizio: nessun processo corrispondente")
            updateMenu()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Arrestare il servizio locale?"
        let list = pids.map(String.init).joined(separator: ", ")
        alert.informativeText = "Verrà inviato SIGTERM a PID \(list) (\(([service.executable] + service.arguments).joined(separator: " "))), poi SIGKILL dopo 5 secondi se ancora attivo." +
            (process != nil ? " Il tunnel resta connesso, ma gli strumenti che usano il servizio non risponderanno." : "")
        alert.addButton(withTitle: "Arresta")
        alert.addButton(withTitle: "Annulla")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn, !servicePreparing, !serviceStopping else { return }
        serviceStopping = true
        serviceGeneration = UUID()
        serviceInFlight = false
        servicePhase = .stopping
        serviceNote = ""
        log("Arresto servizio locale (PID \(list))")
        updateMenu()
        LocalServiceProcess.stop(pids, service) { [weak self] stopped in
            guard let self else { return }
            self.serviceStopping = false
            self.serviceWatched = false
            self.serviceGeneration = UUID()
            self.servicePhase = stopped ? .stopped : .unchecked
            self.serviceNote = stopped ? "" : "Il processo non si è arrestato. Controlla Log servizio."
            self.log("Servizio locale: " + (stopped ? "arrestato" : "arresto non riuscito"))
            self.updateMenu()
        }
    }

    // Cancels callbacks and retries only; a launched service keeps running.
    private func cancelService() {
        guard servicePreparing else { return }
        servicePreparing = false
        serviceGate.cancel()
        serviceGeneration = UUID()
        servicePhase = serviceConfig.enabled ? .unchecked : .disabled
        serviceNote = "Avvio annullato. Un servizio già lanciato non viene arrestato."
        let chained = tunnelAfterService
        tunnelAfterService = false
        if chained && process == nil { transition(.disconnected, "Avvio del tunnel annullato.") }
        else { updateMenu() }
    }

    private func log(_ entry: String) {
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        history.append("\(time)  \(entry)")
        history = Array(history.suffix(40))
    }

    private func startTunnel() {
        guard process == nil, !quitting else { return }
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

    // Stops only the tunnel. The local service is never stopped here.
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
        // Monitoring piggybacked on the tunnel ends with it; do not show a stale phase.
        if !serviceWatched && !servicePreparing { resetServiceState(enabled: serviceConfig.enabled) }
        let restart = restartPending
        restartPending = false
        if expected { transition(.disconnected) }
        else if child.terminationStatus == 75 { transition(.failed, "Un altro tunnel gestito da Pulse è già attivo o in arresto.") }
        else if child.terminationStatus == 78 { transition(.failed, "Client non compatibile con il monitoraggio locale. Verifica tunnel-client run --help o aggiorna il client.") }
        else { transition(.failed, "Client terminato (codice \(child.terminationStatus)). Verifica profilo e credenziale.") }
        if quitting { NSApplication.shared.reply(toApplicationShouldTerminate: true) }
        else if restart { start() }
    }

    // Service status is informational and never changes the tunnel state.
    // Checked only while the tunnel runs or after the user acted on the service.
    private func pollService() {
        let config = serviceConfig
        guard config.enabled, process?.isRunning == true || serviceWatched,
              !servicePreparing, !serviceStopping, !serviceInFlight, !quitting else { return }
        serviceInFlight = true
        let epoch = serviceGeneration
        LocalServiceProbe().get(config) { [weak self] reply in
            DispatchQueue.main.async {
                guard let self, self.serviceGeneration == epoch, !self.servicePreparing, !self.serviceStopping else { return }
                self.serviceInFlight = false
                let phase: LocalServicePhase = reply == .ready ? .ready : (reply == .unexpected ? .conflict : .timeout)
                if self.servicePhase == .stopped && phase != .ready { self.updateMenu(); return }
                if phase != self.servicePhase {
                    self.log("Servizio locale: " + phase.rawValue)
                    self.serviceNote = phase == .ready ? "" : (phase == .conflict ? self.serviceMessage(.conflict) : "Servizio locale non raggiungibile.")
                }
                self.servicePhase = phase
                self.updateMenu()
            }
        }
    }

    private func poll() {
        updateMenu()
        pollService()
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

    @objc private func serviceDiagnostics() {
        popover.performClose(nil)
        let alert = NSAlert()
        alert.messageText = "Servizio locale · " + config.profile
        alert.informativeText = "Log locali della sessione (ultimi 16 KiB). Possono contenere percorsi o informazioni private."
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 220))
        view.isEditable = false
        view.isSelectable = true
        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        view.string = serviceLauncher.diagnostic()
        let scroll = NSScrollView(frame: view.frame)
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Chiudi")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func openService() {
        guard serviceConfig.enabled, let url = serviceConfig.discoveredEndpoint.0 else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func serviceSettings() {
        guard !servicePreparing, !serviceStopping else { return }
        popover.performClose(nil)
        let saved = serviceConfig
        let enabled = NSButton(checkboxWithTitle: "Gestisci il servizio locale da TunnelPulse", target: nil, action: nil)
        enabled.state = saved.enabled ? .on : .off
        let coupled = NSButton(checkboxWithTitle: "Avvia insieme al tunnel (Connetti attende il servizio)", target: nil, action: nil)
        coupled.state = saved.startsWithTunnel ? .on : .off
        let executable = NSTextField(string: saved.executable)
        let directory = NSTextField(string: saved.directory)
        let endpoint = NSTextField(string: saved.endpoint)
        let marker = NSTextField(string: saved.marker)
        let discovery = NSTextField(string: saved.discoveryFile ?? "")
        let timeout = NSTextField(string: String(saved.timeoutSeconds ?? 30))
        discovery.placeholderString = "Percorso assoluto service.json (facoltativo)"
        endpoint.placeholderString = "http://127.0.0.1:8765/"
        marker.placeholderString = "Testo identificativo della risposta HTTP"
        let args = NSTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 74))
        args.isRichText = false
        args.isAutomaticQuoteSubstitutionEnabled = false
        args.isAutomaticDashSubstitutionEnabled = false
        args.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        args.string = saved.arguments.joined(separator: "\n")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 74))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = args
        let fields = NSStackView(views: [
            enabled, coupled, NSTextField(labelWithString: "Eseguibile (percorso assoluto)"), executable,
            NSTextField(labelWithString: "Argomenti (uno per riga, senza virgolette di shell)"), scroll,
            NSTextField(labelWithString: "Cartella di lavoro (percorso assoluto)"), directory,
            NSTextField(labelWithString: "Endpoint HTTP locale (porta fissa o modello)"), endpoint,
            NSTextField(labelWithString: "File discovery locale (vuoto = porta fissa)"), discovery,
            NSTextField(labelWithString: "Timeout avvio (10–180 secondi)"), timeout,
            NSTextField(labelWithString: "Testo identificativo del servizio"), marker
        ])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 5
        fields.frame = NSRect(x: 0, y: 0, width: 445, height: 450)
        for field in [executable, directory, endpoint, marker, discovery, timeout] {
            field.widthAnchor.constraint(equalToConstant: 440).isActive = true
        }
        scroll.widthAnchor.constraint(equalToConstant: 440).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 74).isActive = true
        let alert = NSAlert()
        alert.messageText = "Servizio locale · " + config.profile
        alert.informativeText = "Opzionale e indipendente dal tunnel: avvialo con «Avvia servizio» e fermalo con «Arresta servizio». Se già attivo, non lo riavvia. Connetti avvia solo il tunnel, salvo «Avvia insieme al tunnel». Disconnettere il tunnel non chiude il servizio. Non inserire credenziali negli argomenti."
        alert.accessoryView = fields
        alert.addButton(withTitle: "Salva")
        alert.addButton(withTitle: "Annulla")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let candidate = LocalServiceConfig(enabled: enabled.state == .on,
                                           executable: executable.stringValue,
                                           arguments: args.string.components(separatedBy: .newlines).filter { !$0.isEmpty },
                                           directory: directory.stringValue, endpoint: endpoint.stringValue,
                                           marker: marker.stringValue,
                                           discoveryFile: discovery.stringValue.isEmpty ? nil : discovery.stringValue,
                                           timeoutSeconds: Int(timeout.stringValue) ?? 0,
                                           startWithTunnel: coupled.state == .on)
        guard !servicePreparing else { return }
        guard !candidate.enabled || candidate.valid else {
            serviceNote = "Configurazione servizio non valida. Usa percorsi assoluti esistenti, endpoint 127.0.0.1 con porta e testo identificativo."
            log(serviceNote)
            updateMenu()
            return
        }
        candidate.save(profile: config.profile, defaults: defaults)
        resetServiceState(enabled: candidate.enabled)
        updateMenu()
    }

    private func resetServiceState(enabled: Bool) {
        serviceGeneration = UUID()
        serviceInFlight = false
        serviceWatched = false
        serviceNote = ""
        servicePhase = enabled ? .unchecked : .disabled
    }

    @objc private func settings() {
        guard process == nil, !servicePreparing, !serviceStopping else { return }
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
        resetServiceState(enabled: serviceConfig.enabled)
        transition(.disconnected)
    }

    @objc private func quit() { NSApplication.shared.terminate(nil) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if servicePreparing {
            servicePreparing = false
            tunnelAfterService = false
            serviceGate.cancel()
        }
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

