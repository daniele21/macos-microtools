import AppKit
import WebKit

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

@MainActor
private final class WhatsPulseViewController: NSViewController, WKNavigationDelegate, WKUIDelegate {
    private let status = NSTextField(labelWithString: "Ready")
    private let progress = NSProgressIndicator()
    private var progressObservation: NSKeyValueObservation?
    private var started = false
    private var failed = false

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
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [labels, spacer, reload, browser, quit])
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
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)!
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
    }

    private func loadHome() {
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
        failed = false
        status.stringValue = "Loading WhatsApp Web…"
        progress.isHidden = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        failed = false
        progress.isHidden = true
        status.stringValue = "web.whatsapp.com"
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showFailure(error)
    }

    private func showFailure(_ error: Error) {
        if (error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorCancelled { return }
        failed = true
        progress.isHidden = true
        // Do not log page contents, URLs with parameters, or session data.
        status.stringValue = "Could not load · reload or open browser"
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failed = true
        progress.isHidden = true
        status.stringValue = "Web content stopped · click reload"
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private let controller = WhatsPulseViewController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: 28)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "message", accessibilityDescription: "WhatsPulse")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "WhatsPulse — WhatsApp Web"
            button.target = self
            button.action = #selector(toggle)
        }
        popover.behavior = .transient
        popover.animates = false
    }

    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item.button else { return }
        let available = (button.window?.screen ?? NSScreen.main)?.visibleFrame.size
            ?? NSSize(width: 1024, height: 768)
        popover.contentViewController = controller
        popover.contentSize = NSSize(width: min(840, available.width - 30),
                                     height: min(640, available.height - 30))
        controller.startIfNeeded()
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
            print("WhatsPulse navigation policy tests passed")
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
