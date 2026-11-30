import Foundation

enum BadgeState: String {
    case unknown, clear, unread, signedOut

    // A generic "(3) LinkedIn" can include messages or network activity.
    // Only an explicitly notification-specific title is evidence.
    static func fromTitle(_ title: String?) -> BadgeState {
        guard let title else { return .unknown }
        let pattern = #"^\s*\(([0-9]+)\)\s*(Notifications|Notifiche)\s*(?:\||–|—|-)\s*LinkedIn\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let range = Range(match.range(at: 1), in: title),
              let count = Int(title[range]) else { return .unknown }
        return count > 0 ? .unread : .clear
    }

    static func trusted(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host?.lowercased(),
              url.port == nil || url.port == 443 else { return false }
        return host == "www.linkedin.com" || host == "linkedin.com"
    }

    static func isAuth(_ url: URL?) -> Bool {
        guard trusted(url), let p = url?.path.lowercased() else { return false }
        return ["/login", "/uas", "/checkpoint", "/signup", "/authwall"].contains {
            p == $0 || p.hasPrefix($0 + "/")
        }
    }

    static func isFeed(_ url: URL?) -> Bool {
        trusted(url) && url?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "feed"
    }
}

#if LINKEDINPULSE_TEST
@main struct LinkedInPulseTests {
    static func main() {
        let cases: [(String?, BadgeState)] = [
            (nil, .unknown), ("LinkedIn", .unknown), ("(2) Feed | LinkedIn", .unknown),
            ("(2) Messaggi | LinkedIn", .unknown), ("(1) Notifications | LinkedIn", .unread),
            ("(8) Notifiche | LinkedIn", .unread), ("(0) Notifications | LinkedIn", .clear),
            ("Notifications | LinkedIn", .unknown), ("(2) Notifications | Other", .unknown),
            ("(999999999999999999999999) Notifications | LinkedIn", .unknown)
        ]
        for (input, expected) in cases {
            precondition(BadgeState.fromTitle(input) == expected, "Unexpected title state: \(String(describing: input))")
        }
        precondition(BadgeState.trusted(URL(string: "https://www.linkedin.com/feed/")))
        precondition(!BadgeState.trusted(URL(string: "https://www.linkedin.com.evil.example/feed/")))
        precondition(!BadgeState.trusted(URL(string: "http://www.linkedin.com/feed/")))
        precondition(!BadgeState.trusted(URL(string: "https://www.linkedin.com:8443/feed/")))
        precondition(BadgeState.isAuth(URL(string: "https://www.linkedin.com/checkpoint/challenge/")))
        precondition(!BadgeState.isAuth(URL(string: "https://www.linkedin.com/in/login")))
        precondition(BadgeState.isFeed(URL(string: "https://www.linkedin.com/feed/?x=1")))
        precondition(!BadgeState.isFeed(URL(string: "https://www.linkedin.com/notifications/")))
        print("LinkedInPulse core tests passed")
    }
}
#else
import AppKit
import WebKit

// Reads only the existing navigation indicator, never notification content.
// Unknown on changed markup, missing nav, ambiguous or unparseable indicators.
// No page modification, requests, clicks, credentials or private APIs.
private let indicatorScript = """
(() => {
    if (location.protocol !== 'https:' ||
        !['www.linkedin.com', 'linkedin.com'].includes(location.hostname)) return 'unknown';
    const links = [...document.querySelectorAll('nav a[href], [role="navigation"] a[href]')];
    const link = links.find(a => {
        try {
            const u = new URL(a.href);
            return u.origin === location.origin && /^\\/notifications\\/?$/.test(u.pathname);
        } catch { return false; }
    });
    if (!link) return 'unknown';
    const badges = [...link.querySelectorAll('.notification-badge, .notification-badge__count, [data-test-notification-badge]')];
    if (!badges.length) return 'unknown';
    const visible = el => {
        for (let node = el; node && node !== link.parentElement; node = node.parentElement) {
            const style = getComputedStyle(node);
            if (node.hidden || style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') return false;
        }
        return el.getClientRects().length > 0;
    };
    let zero = false, ambiguous = false;
    for (const badge of badges) {
        if (!visible(badge)) { zero = true; continue; }
        const count = badge.querySelector('.notification-badge__count') || badge;
        const value = (count.textContent || '').trim();
        if (/^[0-9]+\\+?$/.test(value)) {
            if (parseInt(value, 10) > 0) return 'unread';
            zero = true;
        } else if (badge.classList.contains('notification-badge--show') && value === '') {
            return 'unread';
        } else { ambiguous = true; }
    }
    return zero && !ambiguous ? 'clear' : 'unknown';
})()
"""

private final class BadgeDot: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)).fill()
    }
}

@MainActor
private final class LinkedInPulse: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate, NSPopoverDelegate {
    private let feed = URL(string: "https://www.linkedin.com/feed/")!
    private let notifications = URL(string: "https://www.linkedin.com/notifications/")!
    private let messages = URL(string: "https://www.linkedin.com/messaging/")!
    private let network = URL(string: "https://www.linkedin.com/mynetwork/")!
    private let defaults = UserDefaults.standard
    private let statusItem = NSStatusBar.system.statusItem(withLength: 28)
    private let popover = NSPopover()
    private let dot = BadgeDot(frame: NSRect(x: 0, y: 0, width: 7, height: 7))
    private let info = NSTextField(labelWithString: "Connecting…")
    private let probeToggle = NSButton(checkboxWithTitle: "Experimental badge", target: nil, action: nil)
    private var web: WKWebView!
    private var titleObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?
    private var timer: Timer?
    private var generation = 0
    private var probing = false
    private var navigationFailed = false
    private var state: BadgeState = .unknown
    private var experimental: Bool { defaults.bool(forKey: "experimentalBadge") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        configureStatus()
        configurePopover()
        titleObservation = web.observe(\.title, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.sample() }
        }
        urlObservation = web.observe(\.url, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.invalidateProbe()
                self.sample()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.sample() }
        }
        timer?.tolerance = 3
        load(feed)
    }

    private func configureStatus() {
        guard let button = statusItem.button else { return }
        let image = NSImage(size: NSSize(width: 19, height: 19), flipped: false) { rect in
            NSColor.black.setFill()
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 2), xRadius: 2, yRadius: 2)
            path.fill()
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setBlendMode(.clear)
            let font = NSFont.systemFont(ofSize: 12, weight: .heavy)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
            let text = "in" as NSString
            let size = text.size(withAttributes: attrs)
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        image.isTemplate = true
        button.image = image
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(togglePopover)
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.isHidden = true
        button.addSubview(dot)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            dot.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -3),
            dot.topAnchor.constraint(equalTo: button.topAnchor, constant: 2)
        ])
        setState(.unknown)
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        b.controlSize = .small
        return b
    }

    private func configurePopover() {
        let vc = NSViewController()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 650))
        vc.view = root
        let heading = NSTextField(labelWithString: "LinkedInPulse")
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [heading, spacer, button("↗ Open", #selector(openExternal)), button("Quit", #selector(quit))])
        header.orientation = .horizontal
        let tabs = NSStackView(views: [
            button("Notifications", #selector(showNotifications)),
            button("Messages", #selector(showMessages)),
            button("Network", #selector(showNetwork)),
            button("Feed", #selector(showFeed)),
            button("↻", #selector(refresh))
        ])
        tabs.orientation = .horizontal
        tabs.spacing = 5
        info.font = .systemFont(ofSize: 11)
        info.textColor = .secondaryLabelColor
        info.lineBreakMode = .byTruncatingTail
        probeToggle.target = self
        probeToggle.action = #selector(toggleExperimental)
        probeToggle.controlSize = .small
        probeToggle.state = experimental ? .on : .off
        probeToggle.toolTip = "Optional read-only inspection of LinkedIn's visible notification badge. May be restricted by LinkedIn's terms."
        let footer = NSStackView(views: [info, NSView(), probeToggle])
        footer.orientation = .horizontal
        footer.spacing = 5
        for child in [header, tabs, web!, footer] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            tabs.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            tabs.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            tabs.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor),
            web.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8),
            web.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10)
        ])
        popover.contentViewController = vc
        popover.contentSize = NSSize(width: 480, height: 650)
        popover.behavior = .transient
        popover.delegate = self
    }

    private func setState(_ next: BadgeState) {
        state = next
        PulseTelemetry.record("linkedinpulse", metrics: [:], state: next.rawValue, interval: 60)
        dot.isHidden = next != .unread
        let label: String
        switch next {
        case .unread: label = "Unread notifications detected"
        case .clear: label = "No unread notifications detected"
        case .signedOut: label = "Sign in to LinkedIn"
        case .unknown: label = "Badge unavailable / unconfirmed"
        }
        info.stringValue = label
        statusItem.button?.toolTip = "LinkedInPulse · " + label
        statusItem.button?.setAccessibilityLabel("LinkedInPulse, " + label)
    }

    private func invalidateProbe() {
        generation += 1
        probing = false
        setState(.unknown)
    }

    private func sample() {
        guard !navigationFailed, !web.isLoading, BadgeState.trusted(web.url) else {
            setState(.unknown); return
        }
        if BadgeState.isAuth(web.url) { setState(.signedOut); return }
        let titleState = BadgeState.fromTitle(web.title)
        guard experimental else { setState(titleState); return }
        guard !probing else { return }
        probing = true
        let token = generation
        let url = web.url
        web.evaluateJavaScript(indicatorScript, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.generation == token else { return }
            self.probing = false
            guard self.experimental, self.web.url == url, !self.web.isLoading,
                  !self.navigationFailed, BadgeState.trusted(self.web.url) else { return }
            if case .success(let value) = result, let raw = value as? String,
               let detected = BadgeState(rawValue: raw), detected == .unread || detected == .clear {
                self.setState(detected)
            } else {
                self.setState(BadgeState.fromTitle(self.web.title))
            }
        }
    }

    private func load(_ url: URL) {
        invalidateProbe()
        navigationFailed = false
        web.load(URLRequest(url: url))
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        guard let anchor = statusItem.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        // Only a user click may open the notification page. Preserve login flow.
        if BadgeState.isFeed(web.url) && !web.isLoading { load(notifications) }
    }
    func popoverDidClose(_ notification: Notification) {
        // Return to the non-reading feed after consulting notifications. Do not
        // leave login, messages, profiles or other user navigation automatically.
        if BadgeState.trusted(web.url), web.url?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "notifications" {
            load(feed)
        }
    }
    @objc private func showNotifications() { load(notifications) }
    @objc private func showMessages() { load(messages) }
    @objc private func showNetwork() { load(network) }
    @objc private func showFeed() { load(feed) }
    @objc private func refresh() {
        invalidateProbe()
        navigationFailed = false
        if web.url == nil { load(feed) } else { web.reload() }
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openExternal() { NSWorkspace.shared.open(web.url ?? notifications) }

    @objc private func toggleExperimental() {
        if probeToggle.state == .on {
            let alert = NSAlert()
            alert.messageText = "Enable experimental badge detection?"
            alert.informativeText = "This checks only the visible notification indicator locally. LinkedIn restricts automated access and may treat even limited DOM inspection as prohibited. It may stop working when the website changes. No clicks, refreshes or content extraction are automated."
            alert.addButton(withTitle: "Enable")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() != .alertFirstButtonReturn { probeToggle.state = .off; return }
        }
        defaults.set(probeToggle.state == .on, forKey: "experimentalBadge")
        invalidateProbe()
        sample()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationFailed = false
        invalidateProbe()
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { sample() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        navigationFailed = true
        invalidateProbe()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        navigationFailed = true
        invalidateProbe()
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        navigationFailed = true
        invalidateProbe()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if navigationAction.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
        if BadgeState.trusted(url) { decisionHandler(.allow); return }
        // External destinations open only in response to a user link click.
        if navigationAction.navigationType == .linkActivated, ["https", "http", "mailto"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            if BadgeState.trusted(url) { webView.load(navigationAction.request) }
            else if navigationAction.navigationType == .linkActivated,
                    ["https", "http", "mailto"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
        }
        return nil
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        titleObservation?.invalidate()
        urlObservation?.invalidate()
    }
}

@main struct LinkedInPulseMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = LinkedInPulse()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif
