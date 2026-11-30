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

enum PulseTab: Int, CaseIterable {
    case notifications, messages, network, feed

    var title: String {
        switch self {
        case .notifications: return "Notifications"
        case .messages: return "Messages"
        case .network: return "Network"
        case .feed: return "Feed"
        }
    }

    var symbol: String {
        switch self {
        case .notifications: return "bell"
        case .messages: return "bubble.left"
        case .network: return "person.2"
        case .feed: return "rectangle.stack"
        }
    }

    var path: String {
        switch self {
        case .notifications: return "/notifications/"
        case .messages: return "/messaging/"
        case .network: return "/mynetwork/"
        case .feed: return "/feed/"
        }
    }

    var url: URL { URL(string: "https://www.linkedin.com" + path)! }

    static func forURL(_ url: URL?) -> PulseTab? {
        guard BadgeState.trusted(url), let url else { return nil }
        return allCases.first {
            let prefix = String($0.path.dropLast())
            return url.path == prefix || url.path.hasPrefix($0.path)
        }
    }

    static func openingTab(remember: Bool, stored: Int?) -> PulseTab {
        guard remember, let stored, let tab = PulseTab(rawValue: stored) else { return .notifications }
        return tab
    }
}

enum PulseSize: Int, CaseIterable {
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
        case .compact: return CGSize(width: 440, height: 480)
        case .standard: return CGSize(width: 480, height: 680)
        case .large: return CGSize(width: 620, height: 800)
        }
    }

    func fitting(_ available: CGSize) -> CGSize {
        CGSize(width: min(preferred.width, max(1, available.width - 24)),
               height: min(preferred.height, max(1, available.height - 44)))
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
        precondition(PulseTab.forURL(URL(string: "https://www.linkedin.com/messaging/thread/123/")) == .messages)
        precondition(PulseTab.forURL(URL(string: "https://www.linkedin.com/notifications?x=1")) == .notifications)
        precondition(PulseTab.forURL(URL(string: "https://www.linkedin.com/feed/update/123")) == .feed)
        precondition(PulseTab.forURL(URL(string: "https://www.linkedin.com/in/feed")) == nil)
        precondition(PulseTab.forURL(URL(string: "https://evil.example/notifications/")) == nil)
        precondition(PulseTab.forURL(URL(string: "https://www.linkedin.com/notifications-extra/")) == nil)
        precondition(PulseTab.openingTab(remember: false, stored: 1) == .notifications)
        precondition(PulseTab.openingTab(remember: true, stored: 1) == .messages)
        precondition(PulseTab.openingTab(remember: true, stored: 99) == .notifications)
        let standardSize = PulseSize.standard.fitting(CGSize(width: 1440, height: 900))
        precondition(standardSize.width == 480 && standardSize.height == 680)
        let constrainedSize = PulseSize.large.fitting(CGSize(width: 500, height: 600))
        precondition(constrainedSize.width == 476 && constrainedSize.height == 556)
        print("LinkedInPulse core and presentation tests passed")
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
    private let defaults = UserDefaults.standard
    private let statusItem = NSStatusBar.system.statusItem(withLength: 28)
    private let popover = NSPopover()
    private let dot = BadgeDot(frame: NSRect(x: 0, y: 0, width: 7, height: 7))
    private let info = NSTextField(labelWithString: "Connecting…")
    private let tabs = NSSegmentedControl()
    private let spinner = NSProgressIndicator()
    private let retry = NSButton(title: "Retry", target: nil, action: nil)
    private let pinButton = NSButton()
    private let settingsButton = NSButton()
    private var keyMonitor: Any?
    private var pinned = false
    private var failedURL: URL?
    private var requestedURL: URL?
    private var activeNavigation: WKNavigation?
    private var rememberSection: Bool { defaults.bool(forKey: "rememberSection") }
    private var sizePreset: PulseSize {
        guard let raw = defaults.object(forKey: "popoverSize") as? Int else { return .standard }
        return PulseSize(rawValue: raw) ?? .standard
    }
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
                self.updatePresentation()
                self.sample()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.sample() }
        }
        timer?.tolerance = 3
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.popover.isShown,
                  event.window === self.popover.contentViewController?.view.window,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
            if let number = Int(key), let tab = PulseTab(rawValue: number - 1) {
                self.open(tab)
                return nil
            }
            if key == "r" { self.refresh(); return nil }
            return event
        }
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

    private func configureIcon(_ button: NSButton, symbol: String, title: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.target = self
        button.action = action
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 30),
            button.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    private func updatePin() {
        popover.behavior = pinned ? .applicationDefined : .transient
        let label = pinned ? "Unpin popover" : "Pin popover"
        pinButton.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: label)
        pinButton.contentTintColor = pinned ? .systemBlue : .secondaryLabelColor
        pinButton.toolTip = label
        pinButton.setAccessibilityLabel(label)
    }

    private func configurePopover() {
        let vc = NSViewController()
        let root = NSView(frame: NSRect(origin: .zero, size: sizePreset.preferred))
        vc.view = root

        let mark = NSTextField(labelWithString: "in")
        mark.font = .systemFont(ofSize: 21, weight: .heavy)
        mark.textColor = .systemBlue
        let heading = NSTextField(labelWithString: "LinkedInPulse")
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let reload = NSButton()
        let external = NSButton()
        configureIcon(reload, symbol: "arrow.clockwise", title: "Refresh (⌘R)", action: #selector(refresh))
        configureIcon(external, symbol: "arrow.up.right.square", title: "Open in browser", action: #selector(openExternal))
        configureIcon(pinButton, symbol: "pin", title: "Pin popover", action: #selector(togglePin))
        configureIcon(settingsButton, symbol: "gearshape", title: "Settings", action: #selector(showSettings(_:)))
        let header = NSStackView(views: [mark, heading, spacer, reload, external, pinButton, settingsButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6

        tabs.segmentCount = PulseTab.allCases.count
        tabs.segmentStyle = .rounded
        tabs.trackingMode = .selectOne
        tabs.controlSize = .regular
        tabs.target = self
        tabs.action = #selector(selectTab)
        tabs.setAccessibilityLabel("LinkedIn sections")
        for tab in PulseTab.allCases {
            tabs.setLabel(tab.title, forSegment: tab.rawValue)
            tabs.setImage(NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title), forSegment: tab.rawValue)
            tabs.setToolTip("\(tab.title) (⌘\(tab.rawValue + 1))", forSegment: tab.rawValue)
        }

        let topRule = NSBox()
        topRule.boxType = .separator
        let bottomRule = NSBox()
        bottomRule.boxType = .separator
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        info.font = .systemFont(ofSize: 11)
        info.textColor = .secondaryLabelColor
        info.lineBreakMode = .byTruncatingTail
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        retry.target = self
        retry.action = #selector(refresh)
        retry.bezelStyle = .rounded
        retry.controlSize = .small
        retry.isHidden = true
        let local = NSTextField(labelWithString: "Local WebView")
        local.font = .systemFont(ofSize: 10, weight: .medium)
        local.textColor = .secondaryLabelColor
        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [spinner, info, retry, footerSpacer, local])
        local.setContentCompressionResistancePriority(.required, for: .horizontal)
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 6

        for child in [header, tabs, topRule, web!, bottomRule, footer] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            header.heightAnchor.constraint(equalToConstant: 30),
            tabs.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            tabs.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            tabs.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            tabs.heightAnchor.constraint(equalToConstant: 28),
            topRule.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8),
            topRule.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topRule.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topRule.heightAnchor.constraint(equalToConstant: 1),
            web.topAnchor.constraint(equalTo: topRule.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: bottomRule.topAnchor),
            bottomRule.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomRule.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomRule.heightAnchor.constraint(equalToConstant: 1),
            bottomRule.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -5),
            footer.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -5),
            footer.heightAnchor.constraint(equalToConstant: 22),
            spinner.widthAnchor.constraint(equalToConstant: 16),
            spinner.heightAnchor.constraint(equalToConstant: 16)
        ])
        popover.contentViewController = vc
        popover.contentSize = sizePreset.preferred
        popover.delegate = self
        updatePin()
        updatePresentation()
    }

    private func fitPopover() {
        let screen = statusItem.button?.window?.screen ?? NSScreen.main
        let fitted = screen.map { sizePreset.fitting($0.visibleFrame.size) } ?? sizePreset.preferred
        popover.contentSize = fitted
        let segmentWidth = max(1, floor((fitted.width - 30) / CGFloat(PulseTab.allCases.count)))
        for tab in PulseTab.allCases {
            tabs.setWidth(segmentWidth, forSegment: tab.rawValue)
            tabs.setLabel(fitted.width < 410 ? "" :
                (fitted.width < 460 && tab == .notifications ? "Alerts" : tab.title),
                forSegment: tab.rawValue)
        }
    }

    private func updatePresentation() {
        guard web != nil, tabs.segmentCount == PulseTab.allCases.count else { return }
        tabs.selectedSegment = PulseTab.forURL(requestedURL ?? web.url)?.rawValue ?? -1
        let busy = !navigationFailed && (web.isLoading || activeNavigation != nil || requestedURL != nil)
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        spinner.isHidden = !busy
        retry.isHidden = !navigationFailed
        if navigationFailed {
            info.stringValue = "Could not load LinkedIn"
            info.textColor = .systemRed
        } else if busy {
            info.stringValue = "Loading…"
            info.textColor = .secondaryLabelColor
        } else {
            info.textColor = .secondaryLabelColor
            switch state {
            case .unread: info.stringValue = "Unread notifications"
            case .clear: info.stringValue = "No unread notifications"
            case .signedOut: info.stringValue = "Sign in to LinkedIn"
            case .unknown: info.stringValue = "Badge unconfirmed"
            }
        }
        info.toolTip = info.stringValue
        tabs.setImage(NSImage(systemSymbolName: state == .unread ? "bell.badge" : "bell",
                              accessibilityDescription: state == .unread ? "Unread notifications" : "Notifications"),
                      forSegment: PulseTab.notifications.rawValue)
    }

    @objc private func togglePin() {
        pinned.toggle()
        updatePin()
    }

    @objc private func selectTab() {
        if let tab = PulseTab(rawValue: tabs.selectedSegment) { open(tab) }
    }

    private func open(_ tab: PulseTab) {
        defaults.set(tab.rawValue, forKey: "lastSection")
        if PulseTab.forURL(requestedURL ?? web.url) != tab || navigationFailed { load(tab.url) }
        else { updatePresentation() }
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
        let sizes = NSMenuItem(title: "Popover size", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for size in PulseSize.allCases {
            submenu.addItem(item(size.title, action: #selector(changeSize(_:)), checked: sizePreset == size, tag: size.rawValue))
        }
        sizes.submenu = submenu
        menu.addItem(sizes)
        menu.addItem(item("Remember last section", action: #selector(toggleRemember), checked: rememberSection))
        menu.addItem(item("Experimental badge", action: #selector(toggleExperimental), checked: experimental))
        menu.addItem(.separator())
        menu.addItem(item("Quit LinkedInPulse", action: #selector(quit)))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    @objc private func changeSize(_ sender: NSMenuItem) {
        guard let size = PulseSize(rawValue: sender.tag) else { return }
        defaults.set(size.rawValue, forKey: "popoverSize")
        fitPopover()
    }

    @objc private func toggleRemember() {
        defaults.set(!rememberSection, forKey: "rememberSection")
        if rememberSection, let tab = PulseTab.forURL(web.url) {
            defaults.set(tab.rawValue, forKey: "lastSection")
        }
    }

    private func setState(_ next: BadgeState) {
        state = next
        dot.isHidden = next != .unread
        let label: String
        switch next {
        case .unread: label = "Unread notifications detected"
        case .clear: label = "No unread notifications detected"
        case .signedOut: label = "Sign in to LinkedIn"
        case .unknown: label = "Badge unavailable / unconfirmed"
        }
        updatePresentation()
        statusItem.button?.toolTip = "LinkedInPulse · " + label
        statusItem.button?.setAccessibilityLabel("LinkedInPulse, " + label)
    }

    private func invalidateProbe() {
        generation += 1
        probing = false
        setState(.unknown)
    }

    private func sample() {
        guard !navigationFailed, !web.isLoading, requestedURL == nil, activeNavigation == nil, BadgeState.trusted(web.url) else {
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
        navigationFailed = false
        failedURL = nil
        requestedURL = url
        invalidateProbe()
        activeNavigation = web.load(URLRequest(url: url))
        if activeNavigation == nil { showNavigationFailure() }
        updatePresentation()
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        guard let anchor = statusItem.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        fitPopover()
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        // Only a user click may open the notification page. Preserve login flow.
        if BadgeState.isFeed(web.url) && !web.isLoading && requestedURL == nil && !navigationFailed {
            open(PulseTab.openingTab(remember: rememberSection, stored: defaults.object(forKey: "lastSection") as? Int))
        }
    }
    func popoverDidClose(_ notification: Notification) {
        // Return to the non-reading feed after consulting notifications. Do not
        // leave login, messages, profiles or other user navigation automatically.
        if !navigationFailed, BadgeState.trusted(web.url), web.url?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "notifications" {
            load(feed)
        }
    }
    @objc private func refresh() {
        if let failedURL { load(failedURL); return }
        guard let url = web.url else { load(requestedURL ?? feed); return }
        navigationFailed = false
        requestedURL = url
        invalidateProbe()
        activeNavigation = web.reload()
        if activeNavigation == nil { load(url) }
        updatePresentation()
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openExternal() { NSWorkspace.shared.open(web.url ?? notifications) }

    @objc private func toggleExperimental() {
        if !experimental {
            let alert = NSAlert()
            alert.messageText = "Enable experimental badge detection?"
            alert.informativeText = "This checks only the visible notification indicator locally. LinkedIn restricts automated access and may treat even limited DOM inspection as prohibited. It may stop working when the website changes. No clicks, refreshes or content extraction are automated."
            alert.addButton(withTitle: "Enable")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() != .alertFirstButtonReturn { return }
        }
        defaults.set(!experimental, forKey: "experimentalBadge")
        invalidateProbe()
        sample()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        activeNavigation = navigation
        navigationFailed = false
        invalidateProbe()
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard activeNavigation == nil || activeNavigation === navigation else { return }
        activeNavigation = nil
        requestedURL = nil
        failedURL = nil
        navigationFailed = false
        if popover.isShown, let tab = PulseTab.forURL(web.url) {
            defaults.set(tab.rawValue, forKey: "lastSection")
        }
        updatePresentation()
        sample()
    }

    private func showNavigationFailure(_ error: Error? = nil) {
        let errorURL = error.map { $0 as NSError }?.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        activeNavigation = nil
        failedURL = [errorURL, requestedURL, web.url].compactMap { $0 }.first { BadgeState.trusted($0) }
        requestedURL = nil
        navigationFailed = true
        invalidateProbe()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard activeNavigation == nil || activeNavigation === navigation else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            activeNavigation = nil
            requestedURL = nil
            updatePresentation()
            return
        }
        showNavigationFailure(error)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard activeNavigation == nil || activeNavigation === navigation else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            activeNavigation = nil
            requestedURL = nil
            updatePresentation()
            return
        }
        showNavigationFailure(error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        showNavigationFailure()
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
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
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
