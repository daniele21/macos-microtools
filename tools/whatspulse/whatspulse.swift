import AppKit
import WebKit
import UserNotifications

private let homeURL = URL(string: "https://web.whatsapp.com/")!

private enum NavigationPolicy {
    static func isWhatsApp(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https"
            && url.host?.lowercased() == "web.whatsapp.com"
            && url.user == nil && url.password == nil
            && (url.port == nil || url.port == 443)
    }

    static func isExternalWeb(_ url: URL) -> Bool {
        ["https", "http"].contains(url.scheme?.lowercased() ?? "")
            && url.host != nil && url.user == nil && url.password == nil
    }
}

private enum UnreadSignal {
    static func count(title: String, ready: Bool) -> Int? {
        guard ready else { return nil }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title == "WhatsApp" { return 0 }
        let pattern = #"^\(([0-9]{1,6})\)\s+WhatsApp$"#
        guard let range = title.range(of: pattern, options: .regularExpression),
              range == title.startIndex..<title.endIndex,
              let close = title.firstIndex(of: ")") else { return nil }
        return Int(title[title.index(after: title.startIndex)..<close])
    }
    static func badge(_ count: Int?) -> String {
        guard let count else { return "–" }
        return count > 99 ? "99+" : String(count)
    }
    static func shouldNotify(previous: Int?, current: Int?, panelVisible: Bool) -> Bool {
        guard let previous, let current else { return false }
        return !panelVisible && current > previous
    }
}

private enum PanelSize: Int, CaseIterable {
    case compact, standard, large

    var title: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Standard"
        case .large: return "Large"
        }
    }

    var preferred: CGSize {
        switch self {
        case .compact: return CGSize(width: 610, height: 550)
        case .standard: return CGSize(width: 840, height: 640)
        case .large: return CGSize(width: 1080, height: 780)
        }
    }

    var zoom: CGFloat { self == .compact ? 0.85 : 1 }

    func fitting(_ available: CGSize) -> CGSize {
        CGSize(width: max(1, min(preferred.width, available.width - 30)),
               height: max(1, min(preferred.height, available.height - 44)))
    }

    static func resolve(saved: Int?, legacyCompact: Bool) -> PanelSize {
        if let saved, let size = PanelSize(rawValue: saved) { return size }
        return legacyCompact ? .compact : .standard
    }
}

private enum PanelPresentation {
    static func unreadLabel(_ count: Int?) -> String {
        guard let count else { return "Unread status unavailable" }
        if count == 0 { return "No unread activity reported" }
        return "\(count) unread · site indicator"
    }
}

@MainActor
private final class WhatsPulseViewController: NSViewController, WKNavigationDelegate, WKUIDelegate {
    private let status = NSTextField(labelWithString: "Ready")
    private let progress = NSProgressIndicator()
    private let unreadLabel = NSTextField(labelWithString: PanelPresentation.unreadLabel(nil))
    private let retryButton = NSButton(title: "Retry", target: nil, action: nil)
    private lazy var pinButton = button("pin", help: "Pin popover", action: #selector(togglePin))
    private var pinned = false
    private var progressObservation: NSKeyValueObservation?
    private var started = false
    private var failed = false
    private var monitorTimer: Timer?
    private var sampleInFlight = false
    private var monitorGeneration = 0
    private var unread: Int?
    private var notificationPending = false
    private let preferences = UserDefaults.standard
    var onUnread: ((Int?) -> Void)?
    var onResize: (() -> Void)?
    var panelVisible: () -> Bool = { false }
    var onPinChange: ((Bool) -> Void)?
    var sizePreset: PanelSize {
        PanelSize.resolve(saved: preferences.object(forKey: "panelSize") as? Int,
                          legacyCompact: preferences.bool(forKey: "compactMode"))
    }
    private var notificationsEnabled: Bool { preferences.bool(forKey: "notificationsEnabled") }

    private lazy var webView: WKWebView = {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.limitsNavigationsToAppBoundDomains = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        // WKWebView's stock UA does not identify a Safari version. Use the
        // locally installed Safari version when available, not a Chrome UA.
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari"),
           let version = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           version.range(of: #"^\d+(\.\d+){0,3}$"#, options: .regularExpression) != nil {
            web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(version) Safari/605.1.15"
        }
        web.translatesAutoresizingMaskIntoConstraints = false
        return web
    }()

    override func loadView() {
        let root = NSView()
        let mark = NSImageView(image: NSImage(systemSymbolName: "message.circle.fill", accessibilityDescription: nil) ?? NSImage(size: NSSize(width: 22, height: 22)))
        mark.contentTintColor = .systemGreen
        mark.translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(labelWithString: "WhatsPulse")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let reply = button("arrowshape.turn.up.left", help: "Focus reply in selected chat (⌘⇧R)", action: #selector(focusReply))
        reply.keyEquivalent = "r"
        reply.keyEquivalentModifierMask = [.command, .shift]
        let reload = button("arrow.clockwise", help: "Reload WhatsApp Web (⌘R)", action: #selector(reloadPage))
        reload.keyEquivalent = "r"
        reload.keyEquivalentModifierMask = [.command]
        let browser = button("arrow.up.right.square", help: "Open in browser (separate session)", action: #selector(openBrowser))
        let settings = button("gearshape", help: "Settings", action: #selector(showSettings(_:)))
        let header = NSStackView(views: [mark, title, spacer, reply, reload, browser, pinButton, settings])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        header.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)

        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.isHidden = true

        let topRule = NSBox()
        topRule.boxType = .separator
        let bottomRule = NSBox()
        bottomRule.boxType = .separator
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        unreadLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        unreadLabel.textColor = .secondaryLabelColor
        unreadLabel.lineBreakMode = .byTruncatingTail
        unreadLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        retryButton.target = self
        retryButton.action = #selector(reloadPage)
        retryButton.bezelStyle = .rounded
        retryButton.controlSize = .small
        retryButton.isHidden = true
        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [status, retryButton, footerSpacer, unreadLabel])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 6
        footer.edgeInsets = NSEdgeInsets(top: 3, left: 12, bottom: 3, right: 12)

        for child in [header, topRule, progress, webView, bottomRule, footer] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant: 24),
            mark.heightAnchor.constraint(equalToConstant: 24),
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 42),
            topRule.topAnchor.constraint(equalTo: header.bottomAnchor),
            topRule.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topRule.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topRule.heightAnchor.constraint(equalToConstant: 1),
            progress.topAnchor.constraint(equalTo: topRule.bottomAnchor),
            progress.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            progress.heightAnchor.constraint(equalToConstant: 3),
            webView.topAnchor.constraint(equalTo: progress.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomRule.topAnchor),
            bottomRule.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomRule.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomRule.heightAnchor.constraint(equalToConstant: 1),
            bottomRule.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 26)
        ])
        view = root
        applySizePreset()
        updatePin()
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, change in
            let value = change.newValue ?? 0
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.failed else { return }
                self.progress.doubleValue = value
                self.progress.isHidden = value >= 1 || !self.webView.isLoading
            }
        }
    }

    private func button(_ symbol: String, help: String, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: help) ?? NSImage(size: NSSize(width: 16, height: 16))
        let button = NSButton(image: image, target: self, action: action)
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.toolTip = help
        button.setAccessibilityLabel(help)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 30),
            button.heightAnchor.constraint(equalToConstant: 28)
        ])
        return button
    }

    private func updatePin() {
        let hint = pinned ? "Unpin popover" : "Pin popover"
        pinButton.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: hint)
        pinButton.contentTintColor = pinned ? .systemGreen : .secondaryLabelColor
        pinButton.toolTip = hint
        pinButton.setAccessibilityLabel(hint)
    }

    @objc private func togglePin() {
        pinned.toggle()
        updatePin()
        onPinChange?(pinned)
    }

    private func updateStatus(_ message: String, isError: Bool = false) {
        status.stringValue = message
        status.toolTip = message
        status.textColor = isError ? .systemRed : .secondaryLabelColor
        retryButton.isHidden = !failed
    }

    private func updateUnreadLabel() {
        unreadLabel.stringValue = PanelPresentation.unreadLabel(unread)
        unreadLabel.toolTip = unreadLabel.stringValue
        unreadLabel.textColor = (unread ?? 0) > 0 ? .systemGreen : .secondaryLabelColor
    }

    @objc private func showSettings(_ sender: NSButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ title: String, action: Selector, checked: Bool? = nil, tag: Int = 0) -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.tag = tag
            if let checked { entry.state = checked ? .on : .off }
            return entry
        }
        let sizes = NSMenuItem(title: "Panel size", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for size in PanelSize.allCases {
            submenu.addItem(item(size.title, action: #selector(changeSize(_:)), checked: sizePreset == size, tag: size.rawValue))
        }
        sizes.submenu = submenu
        menu.addItem(sizes)
        let notifications = item("Unread activity notifications", action: #selector(toggleNotifications), checked: notificationsEnabled)
        notifications.isEnabled = !notificationPending
        menu.addItem(notifications)
        menu.addItem(.separator())
        menu.addItem(item("Quit WhatsPulse", action: #selector(quitApp)))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        _ = view
        loadHome()
        // Best effort: hidden WebViews can be throttled by WebKit.
        monitorTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.sampleUnread() }
        }
        monitorTimer?.tolerance = 2
    }

    private func applySizePreset() {
        webView.pageZoom = sizePreset.zoom
    }

    @objc private func changeSize(_ sender: NSMenuItem) {
        guard let size = PanelSize(rawValue: sender.tag) else { return }
        preferences.set(size.rawValue, forKey: "panelSize")
        applySizePreset()
        onResize?()
    }

    @objc private func focusReply() {
        guard !failed, let url = webView.url, NavigationPolicy.isWhatsApp(url) else { return }
        // Focus the existing composer only: never insert text or send.
        let js = """
        (() => {
          const nodes = [...document.querySelectorAll('#main footer [contenteditable="true"][role="textbox"]')].filter(e => e.getClientRects().length > 0);
          if (nodes.length !== 1) return false;
          nodes[0].focus();
          return document.activeElement === nodes[0];
        })()
        """
        view.window?.makeFirstResponder(webView)
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if (result as? Bool) != true { self.updateStatus("Select a conversation, then click its reply field") }
            }
        }
    }

    private func resetSignal() {
        monitorGeneration += 1
        sampleInFlight = false
        unread = nil
        updateUnreadLabel()
        onUnread?(nil)
    }

    func sampleUnread() {
        guard started, !failed, !webView.isLoading, !sampleInFlight,
              let url = webView.url, NavigationPolicy.isWhatsApp(url) else { return }
        sampleInFlight = true
        let generation = monitorGeneration
        // No chat/message text, contact names, session data or internal APIs.
        let js = "({title: document.title, ready: !!document.querySelector('#pane-side') && navigator.onLine})"
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            DispatchQueue.main.async {
                guard let self, self.monitorGeneration == generation else { return }
                self.sampleInFlight = false
                guard !self.failed, let url = self.webView.url, NavigationPolicy.isWhatsApp(url) else { return }
                let value = result as? [String: Any]
                let next = UnreadSignal.count(title: value?["title"] as? String ?? "", ready: value?["ready"] as? Bool ?? false)
                let notify = UnreadSignal.shouldNotify(previous: self.unread, current: next, panelVisible: self.panelVisible())
                self.unread = next
                self.updateUnreadLabel()
                self.onUnread?(next)
                if notify && self.notificationsEnabled { self.postNotification() }
            }
        }
    }

    @objc private func toggleNotifications() {
        guard !notificationPending else { return }
        if notificationsEnabled {
            preferences.set(false, forKey: "notificationsEnabled")
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            updateStatus("Activity notifications disabled")
            return
        }
        notificationPending = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.notificationPending = false
                self.preferences.set(granted && error == nil, forKey: "notificationsEnabled")
                self.updateStatus(granted && error == nil
                    ? "Activity notifications enabled"
                    : "Notifications unavailable · check macOS Settings")
            }
        }
    }

    private func postNotification() {
        let content = UNMutableNotificationContent()
        content.title = "WhatsPulse"
        content.body = "New unread activity in WhatsApp. Open WhatsPulse to view it."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "whatspulse.unread", content: content, trigger: nil)) { _ in }
    }

    private func loadHome() {
        resetSignal()
        failed = false
        updateStatus("Loading WhatsApp Web…")
        progress.doubleValue = 0
        progress.isHidden = false
        webView.load(URLRequest(url: homeURL))
    }

    @objc private func reloadPage() {
        failed = false
        if let url = webView.url, NavigationPolicy.isWhatsApp(url) {
            resetSignal()
            updateStatus("Reloading…")
            progress.doubleValue = 0
            progress.isHidden = false
            webView.reload()
        } else {
            loadHome()
        }
    }

    @objc private func openBrowser() { NSWorkspace.shared.open(homeURL) }
    @objc private func quitApp() { NSApp.terminate(nil) }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        // Keep subframe requests in WebKit. Top-level pages stay on WhatsApp.
        if action.targetFrame?.isMainFrame == false {
            decisionHandler(.allow)
            return
        }
        if NavigationPolicy.isWhatsApp(url) {
            if action.targetFrame == nil {
                decisionHandler(.cancel)
                webView.load(action.request)
            } else {
                decisionHandler(.allow)
            }
        } else {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated, NavigationPolicy.isExternalWeb(url) {
                NSWorkspace.shared.open(url)
            } else if action.targetFrame?.isMainFrame == true {
                updateStatus("Navigation blocked · open in browser if needed")
            }
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // Never create a secondary browsing window. Navigation delegate
        // handles explicitly clicked links and same-origin requests.
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        resetSignal()
        failed = false
        updateStatus("Loading WhatsApp Web…")
        progress.isHidden = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        failed = false
        progress.isHidden = true
        updateStatus("WhatsApp Web · local session")
        sampleUnread()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showFailure(error)
    }

    private func showFailure(_ error: Error) {
        if (error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorCancelled { return }
        resetSignal()
        failed = true
        progress.isHidden = true
        // Do not log page contents, URLs with parameters, or session data.
        updateStatus("Could not load WhatsApp Web", isError: true)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        resetSignal()
        failed = true
        progress.isHidden = true
        updateStatus("Web content stopped", isError: true)
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private let controller = WhatsPulseViewController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: 56)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "message", accessibilityDescription: "WhatsPulse")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeft
            button.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            button.title = "–"
            button.toolTip = "WhatsPulse — WhatsApp Web"
            button.target = self
            button.action = #selector(toggle)
        }
        popover.behavior = .transient
        popover.animates = false
        UNUserNotificationCenter.current().delegate = self
        controller.onUnread = { [weak self] count in
            guard let button = self?.item.button else { return }
            button.title = UnreadSignal.badge(count)
            button.toolTip = count.map { "WhatsPulse — unread indicator: \($0)" } ?? "WhatsPulse — unread status unavailable"
            button.setAccessibilityLabel(button.toolTip ?? "WhatsPulse")
        }
        controller.panelVisible = { [weak self] in self?.popover.isShown ?? false }
        controller.onResize = { [weak self] in self?.resizePopover() }
        controller.onPinChange = { [weak self] pinned in
            self?.popover.behavior = pinned ? .applicationDefined : .transient
        }
        controller.startIfNeeded()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let shouldOpenPanel = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        DispatchQueue.main.async { [weak self] in
            if shouldOpenPanel {
                self?.showPanel()
            }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    private func resizePopover() {
        let available = (item.button?.window?.screen ?? NSScreen.main)?.visibleFrame.size
            ?? NSSize(width: 1024, height: 768)
        popover.contentSize = controller.sizePreset.fitting(available)
    }

    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil); return }
        showPanel()
    }

    private func showPanel() {
        guard !popover.isShown, let button = item.button else { return }
        popover.contentViewController = controller
        resizePopover()
        controller.startIfNeeded()
        controller.sampleUnread()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
}

@main
struct WhatsPulse {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--self-test") {
            let accepted = ["https://web.whatsapp.com/", "https://web.whatsapp.com:443/a"]
            let rejected = ["http://web.whatsapp.com/", "https://web.whatsapp.com.evil.test/",
                            "https://evil.test/", "https://web.whatsapp.com:444/",
                            "https://user@web.whatsapp.com/", "file:///tmp/test"]
            precondition(accepted.allSatisfy { NavigationPolicy.isWhatsApp(URL(string: $0)!) })
            precondition(rejected.allSatisfy { !NavigationPolicy.isWhatsApp(URL(string: $0)!) })
            precondition(!NavigationPolicy.isExternalWeb(URL(string: "javascript:alert(1)")!))
            precondition(NavigationPolicy.isExternalWeb(URL(string: "https://example.com/")!))
            precondition(UnreadSignal.count(title: "(12) WhatsApp", ready: true) == 12)
            precondition(UnreadSignal.count(title: "WhatsApp", ready: true) == 0)
            precondition(UnreadSignal.count(title: "(12) WhatsApp", ready: false) == nil)
            precondition(UnreadSignal.count(title: "WhatsApp (12)", ready: true) == nil)
            precondition(UnreadSignal.count(title: "(1) WhatsApp other", ready: true) == nil)
            precondition(UnreadSignal.badge(100) == "99+")
            precondition(UnreadSignal.badge(nil) == "–")
            precondition(UnreadSignal.shouldNotify(previous: 1, current: 2, panelVisible: false))
            precondition(!UnreadSignal.shouldNotify(previous: nil, current: 2, panelVisible: false))
            precondition(!UnreadSignal.shouldNotify(previous: 1, current: 2, panelVisible: true))
            precondition(!UnreadSignal.shouldNotify(previous: 2, current: 2, panelVisible: false))
            precondition(PanelSize.resolve(saved: nil, legacyCompact: true) == .compact)
            precondition(PanelSize.resolve(saved: nil, legacyCompact: false) == .standard)
            precondition(PanelSize.resolve(saved: 2, legacyCompact: true) == .large)
            precondition(PanelSize.resolve(saved: 99, legacyCompact: false) == .standard)
            precondition(PanelSize.compact.zoom == 0.85 && PanelSize.large.zoom == 1)
            let standard = PanelSize.standard.fitting(CGSize(width: 1440, height: 900))
            precondition(standard.width == 840 && standard.height == 640)
            let constrained = PanelSize.large.fitting(CGSize(width: 800, height: 600))
            precondition(constrained.width == 770 && constrained.height == 556)
            precondition(PanelPresentation.unreadLabel(nil) != PanelPresentation.unreadLabel(0))
            precondition(PanelPresentation.unreadLabel(3) == "3 unread · site indicator")
            print("WhatsPulse navigation, unread signal and presentation tests passed")
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
