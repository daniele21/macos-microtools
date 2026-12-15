import AppKit
import WebKit
import UserNotifications
import Darwin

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

@MainActor
private final class WhatsPulseViewController: NSViewController, WKNavigationDelegate, WKUIDelegate {
    private let status = NSTextField(labelWithString: "Ready")
    private let progress = NSProgressIndicator()
    private var progressObservation: NSKeyValueObservation?
    private var titleObservation: NSKeyValueObservation?
    private var samplePending = false
    private var started = false
    private var failed = false
    private var monitorTimer: Timer?
    private var sampleInFlight = false
    private var monitorGeneration = 0
    private var unread: Int?
    private var notificationPending = false
    private let preferences = UserDefaults.standard
    private lazy var notificationButton = button("bell", help: "Enable unread activity notifications", action: #selector(toggleNotifications))
    var onUnread: ((Int?) -> Void)?
    var onResize: (() -> Void)?
    var panelVisible: () -> Bool = { false }
    var compact: Bool { preferences.bool(forKey: "compactMode") }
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

    private lazy var webPanel = PulseWebPanel(content: webView)

    func panelDidShow() {
        webPanel.didShow()
        sampleUnread()
    }

    func panelWillClose() { webPanel.willClose() }

    override func loadView() {
        let root = NSView()
        let title = NSTextField(labelWithString: "WhatsPulse")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let labels = NSStackView(views: [title, status])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2

        let reload = button("arrow.clockwise", help: "Reload WhatsApp Web", action: #selector(reloadPage))
        let browser = button("safari", help: "Open WhatsApp Web in browser (separate session)", action: #selector(openBrowser))
        let quit = button("power", help: "Quit WhatsPulse", action: #selector(quitApp))
        let resize = button("arrow.left.and.right", help: "Toggle compact / full view", action: #selector(toggleCompact))
        let reply = button("arrowshape.turn.up.left", help: "Focus reply in selected chat (⌘⇧R)", action: #selector(focusReply))
        reply.keyEquivalent = "r"
        reply.keyEquivalentModifierMask = [.command, .shift]
        updateNotificationButton()
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [labels, spacer, reply, resize, notificationButton, reload, browser, quit])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        header.translatesAutoresizingMaskIntoConstraints = false

        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.isHidden = true
        progress.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(header)
        root.addSubview(progress)
        root.addSubview(webView)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 54),
            progress.topAnchor.constraint(equalTo: header.bottomAnchor),
            progress.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            progress.heightAnchor.constraint(equalToConstant: 3),
            webView.topAnchor.constraint(equalTo: progress.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        view = root
        applyCompactMode()
        titleObservation = webView.observe(\.title, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.sampleUnread() }
        }
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, change in
            let value = change.newValue ?? 0
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.failed else { return }
                self.progress.doubleValue = value
                self.progress.isHidden = value >= 1
            }
        }
    }

    private func button(_ symbol: String, help: String, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: help) ?? NSImage(size: NSSize(width: 16, height: 16))
        let button = NSButton(image: image, target: self, action: action)
        button.bezelStyle = .texturedRounded
        button.toolTip = help
        button.setAccessibilityLabel(help)
        return button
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

    private func applyCompactMode() {
        webView.pageZoom = compact ? 0.85 : 1.0
    }

    @objc private func toggleCompact() {
        preferences.set(!compact, forKey: "compactMode")
        applyCompactMode()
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
                if (result as? Bool) != true { self.status.stringValue = "Select a conversation, then click its reply field" }
            }
        }
    }

    private func resetSignal() {
        monitorGeneration += 1
        sampleInFlight = false
        samplePending = false
        unread = nil
        onUnread?(nil)
    }

    func sampleUnread() {
        guard started, !failed, !webView.isLoading,
              let url = webView.url, NavigationPolicy.isWhatsApp(url) else { return }
        if sampleInFlight { samplePending = true; return }
        sampleInFlight = true
        let generation = monitorGeneration
        // No chat/message text, contact names, session data or internal APIs.
        let js = "({title: document.title, ready: !!document.querySelector('#pane-side') && navigator.onLine})"
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            DispatchQueue.main.async {
                guard let self, self.monitorGeneration == generation else { return }
                self.sampleInFlight = false
                let pending = self.samplePending
                self.samplePending = false
                defer { if pending { self.sampleUnread() } }
                guard !self.failed, let url = self.webView.url, NavigationPolicy.isWhatsApp(url) else { return }
                let value = result as? [String: Any]
                let next = UnreadSignal.count(title: value?["title"] as? String ?? "", ready: value?["ready"] as? Bool ?? false)
                let notify = UnreadSignal.shouldNotify(previous: self.unread, current: next, panelVisible: self.panelVisible())
                self.unread = next
                PulseTelemetry.record("whatspulse", metrics: ["unread_indicator": next.map(Double.init)], state: next == nil ? "unavailable" : "observed", interval: 15)
                self.onUnread?(next)
                if notify && self.notificationsEnabled { self.postNotification() }
            }
        }
    }

    private func updateNotificationButton() {
        let enabled = notificationsEnabled
        let hint = enabled ? "Disable unread activity notifications" : "Enable unread activity notifications"
        notificationButton.image = NSImage(systemSymbolName: enabled ? "bell.fill" : "bell", accessibilityDescription: hint)
        notificationButton.toolTip = hint
        notificationButton.setAccessibilityLabel(hint)
    }

    @objc private func toggleNotifications() {
        guard !notificationPending else { return }
        if notificationsEnabled {
            preferences.set(false, forKey: "notificationsEnabled")
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            updateNotificationButton()
            return
        }
        notificationPending = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.notificationPending = false
                self.preferences.set(granted && error == nil, forKey: "notificationsEnabled")
                self.updateNotificationButton()
                self.status.stringValue = granted && error == nil
                    ? "Unread activity notifications enabled"
                    : "Notifications unavailable · check macOS Settings"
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
        status.stringValue = "Loading WhatsApp Web…"
        progress.doubleValue = 0
        progress.isHidden = false
        webView.load(URLRequest(url: homeURL))
    }

    @objc private func reloadPage() {
        failed = false
        if let url = webView.url, NavigationPolicy.isWhatsApp(url) {
            status.stringValue = "Reloading…"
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
                status.stringValue = "Navigation blocked · open in browser if needed"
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
        status.stringValue = "Loading WhatsApp Web…"
        progress.isHidden = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        failed = false
        progress.isHidden = true
        status.stringValue = "web.whatsapp.com"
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
        status.stringValue = "Could not load · reload or open browser"
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        resetSignal()
        failed = true
        progress.isHidden = true
        status.stringValue = "Web content stopped · click reload"
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSPopoverDelegate {
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private let controller = WhatsPulseViewController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = PulseMenuBar.make(id: "whatspulse")
        if let button = item.button {
            PulseMenuBar.apply(item, symbol: "message", label: "–")
            button.toolTip = "WhatsPulse — WhatsApp Web"
            button.target = self
            button.action = #selector(toggle)
        }
        PulseWebPanel.installEditMenu()
        popover.delegate = self
        popover.behavior = .transient
        popover.animates = false
        UNUserNotificationCenter.current().delegate = self
        controller.onUnread = { [weak self] count in
            guard let self = self, let button = self.item.button else { return }
            PulseMenuBar.apply(self.item, symbol: "message", label: UnreadSignal.badge(count),
                               unread: (count ?? 0) > 0)
            button.toolTip = count.map { "WhatsPulse — unread indicator: \($0)" } ?? "WhatsPulse — unread status unavailable"
            button.setAccessibilityLabel(button.toolTip ?? "WhatsPulse")
        }
        controller.panelVisible = { [weak self] in self?.popover.isShown ?? false }
        controller.onResize = { [weak self] in self?.resizePopover() }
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
        let size = controller.compact ? NSSize(width: 610, height: 550) : NSSize(width: 840, height: 640)
        popover.contentSize = NSSize(width: max(1, min(size.width, available.width - 30)),
                                     height: max(1, min(size.height, available.height - 30)))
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
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func popoverDidShow(_ notification: Notification) { controller.panelDidShow() }
    func popoverWillClose(_ notification: Notification) { controller.panelWillClose() }
    func popoverDidClose(_ notification: Notification) { controller.sampleUnread() }
}

// Hold an advisory lock for the entire app lifetime. The kernel releases it
// on exit or crash; never unlink the lock file while another instance may hold it.
private enum WhatsPulseInstance {
    static func acquire(at url: URL) throws -> Int32? {
        let fd = Darwin.open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return fd }
        let code = errno
        Darwin.close(fd)
        if code == EWOULDBLOCK || code == EAGAIN { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    static func acquire() throws -> Int32? {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/WhatsPulse", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return try acquire(at: folder.appendingPathComponent("instance.lock"))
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
            for (key, flags, expected) in [("v", NSEvent.ModifierFlags.command, "paste:"), ("c", .command, "copy:"), ("x", .command, "cut:"), ("a", .command, "selectAll:"), ("z", .command, "undo:"), ("Z", [.command, .shift], "redo:")] {
                precondition(PulseWebPanel.editAction(characters: key, modifiers: flags) == Selector((expected)))
            }
            precondition(PulseWebPanel.editAction(characters: "v", modifiers: [.command, .option]) == nil)
            precondition(PulseWebPanel.editAction(characters: "v", modifiers: []) == nil)
            precondition(PulseWebPanel.editAction(characters: "r", modifiers: [.command, .shift]) == nil)
            let testLock = FileManager.default.temporaryDirectory.appendingPathComponent("whatspulse-lock-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: testLock) }
            let first = try! WhatsPulseInstance.acquire(at: testLock)!
            let duplicate = try! WhatsPulseInstance.acquire(at: testLock)
            precondition(duplicate == nil)
            Darwin.close(first)
            let reopened = try! WhatsPulseInstance.acquire(at: testLock)!
            Darwin.close(reopened)
            print("WhatsPulse navigation, unread signal and single-instance tests passed")
            return
        }
        let lock: Int32
        do {
            guard let acquired = try WhatsPulseInstance.acquire() else { return }
            lock = acquired
        } catch {
            fputs("WhatsPulse: cannot acquire instance lock: \(error)\n", stderr)
            return
        }
        defer { Darwin.close(lock) }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
