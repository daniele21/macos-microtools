import AppKit

// Shared native presentation tokens. Semantic system colors adapt to appearance.
enum PulseUI {
    static let popoverWidth: CGFloat = 420
    static let spacing: CGFloat = 8
    static let cornerRadius: CGFloat = 12
    static let cpu = NSColor.systemBlue
    static let gpu = NSColor.systemPurple
    static let memory = NSColor.systemGreen
    static let thermal = NSColor.systemOrange
}


// Single entry point for all menu extras. The tool supplies semantic content,
// never its own padding. Fit live content by default; opt into stable slots for
// rapidly changing metrics that must not move neighboring status items.
// A passive drawing view bypasses native image/title insets for colored content.
enum PulseMenuBar {
    static let side: CGFloat = 2
    static let gap: CGFloat = 2
    static let iconWidth: CGFloat = 12
    static let height: CGFloat = 18
    private static let iconHeight: CGFloat = 14
    private static let badgeSize: CGFloat = 7
    static var nativeInsets: CGFloat { 2 * side }
    private static var initialWidth: CGFloat { nativeInsets + iconWidth }
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    static func sizeFactor(_ percent: Int) -> CGFloat { CGFloat(PulseAppearanceSize.factor(percent)) }
    static func scaledIconWidth(_ percent: Int) -> CGFloat { ceil(iconWidth * sizeFactor(percent)) }
    static func scaledHeight(_ percent: Int) -> CGFloat { min(22, ceil(height * sizeFactor(percent))) }
    static func scaledFontSize(_ percent: Int) -> CGFloat { font.pointSize * sizeFactor(percent) }

    // Preserve each run's font family, weight, monospaced digits and colors.
    static func scaledTitle(_ title: NSAttributedString, percent: Int) -> NSAttributedString {
        guard percent != 100, title.length > 0 else { return title }
        let result = NSMutableAttributedString(attributedString: title)
        let range = NSRange(location: 0, length: title.length)
        let factor = sizeFactor(percent)
        title.enumerateAttribute(.font, in: range, options: []) { value, run, _ in
            let original = value as? NSFont ?? font
            let scaled = NSFont(descriptor: original.fontDescriptor, size: original.pointSize * factor) ?? original
            result.addAttribute(.font, value: scaled, range: run)
        }
        title.enumerateAttribute(.baselineOffset, in: range, options: []) { value, run, _ in
            if let offset = value as? NSNumber {
                result.addAttribute(.baselineOffset, value: offset.doubleValue * Double(factor), range: run)
            }
        }
        return result
    }

    static func make(id: String? = nil, reconcileAppearance: Bool = true) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: initialWidth)
        item.button?.alignment = .center
        if let id = id { PulseAppearanceRuntime.shared.track(item, id: id, reconcile: reconcileAppearance) }
        return item
    }
    // Event-driven tools can refresh on user interaction without periodic polling.
    static func refreshAppearance() { PulseAppearanceRuntime.shared.reload() }
    private static func resize(_ item: NSStatusItem, width: CGFloat) {
        if item.length != width { item.length = width }
    }

    static func text(_ label: String) -> NSAttributedString {
        NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.black])
    }
    static func width(_ labels: [String]) -> CGFloat {
        width(attributed: labels.map { text($0) })
    }
    static func width(attributed labels: [NSAttributedString]) -> CGFloat {
        nativeWidth(labels, icon: iconWidth)
    }
    static func nativeWidth(_ labels: [NSAttributedString], icon: CGFloat = 0) -> CGFloat {
        let textWidth = ceil(labels.map { $0.size().width }.max() ?? 0)
        return contentWidth(text: textWidth, icon: icon) + nativeInsets
    }

    // One geometry calculation for template images, colored drawing and tests.
    private static func contentWidth(text: CGFloat, icon: CGFloat) -> CGFloat {
        icon + (icon > 0 && text > 0 ? gap : 0) + text
    }
    struct Layout {
        let iconRect: NSRect?
        let titleOrigin: NSPoint
        let contentRect: NSRect
    }
    static func layout(in bounds: NSRect, iconSize: NSSize?, titleSize: NSSize,
                       iconSlot: CGFloat, padding: CGFloat, percent: Int = 100) -> Layout {
        let tw = ceil(titleSize.width)
        let usable = max(0, bounds.width - 2 * padding)
        let total = contentWidth(text: tw, icon: iconSlot)
        let start = bounds.minX + padding + max(0, (usable - total) / 2)
        var iconRect: NSRect?
        if let size = iconSize, size.width > 0, size.height > 0, iconSlot > 0 {
            let scale = min(iconSlot / size.width, iconHeight * sizeFactor(percent) / size.height, bounds.height / size.height)
            let w = size.width * scale, h = size.height * scale
            iconRect = NSRect(x: start + (iconSlot - w) / 2, y: bounds.midY - h / 2, width: w, height: h)
        }
        let titleX = start + iconSlot + (iconSlot > 0 && tw > 0 ? gap : 0)
        return Layout(iconRect: iconRect,
                      titleOrigin: NSPoint(x: titleX, y: floor(bounds.midY - titleSize.height / 2)),
                      contentRect: NSRect(x: start, y: bounds.minY, width: total, height: bounds.height))
    }
    fileprivate static func draw(in bounds: NSRect, icon: NSImage?, title: NSAttributedString, padding: CGFloat, percent: Int = 100) {
        let geometry = layout(in: bounds, iconSize: icon?.size, titleSize: title.size(),
                              iconSlot: icon == nil ? 0 : scaledIconWidth(percent), padding: padding, percent: percent)
        if let icon = icon, let rect = geometry.iconRect {
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        }
        if title.length > 0 { title.draw(at: geometry.titleOrigin) }
    }
    // An opt-in fixed text slot with one or two independently drawn rows.
    // Reserve the reference width, never the instantaneous metric width. Tools
    // provide a bounded semantic label and reference, not a point/padding value.
    struct StableRows {
        let values: [String]
        let reference: String
        init(_ values: [String], reference: String) {
            precondition((1...2).contains(values.count) && !reference.isEmpty)
            self.values = values; self.reference = reference
        }
        private let baseSize: CGFloat = 9
        func height(percent: Int) -> CGFloat {
            values.count == 2 ? min(22, ceil(22 * PulseMenuBar.sizeFactor(percent))) : PulseMenuBar.scaledHeight(percent)
        }
        func font(percent: Int) -> NSFont {
            let requested = baseSize * PulseMenuBar.sizeFactor(percent)
            let initial = NSFont.monospacedSystemFont(ofSize: requested, weight: .medium)
            let measured = NSAttributedString(string: reference, attributes: [.font: initial]).size().height
            let allowed = height(percent: percent) / CGFloat(values.count) - 0.5
            return NSFont.monospacedSystemFont(ofSize: requested * min(1, allowed / max(1, measured)), weight: .medium)
        }
        func width(percent: Int) -> CGFloat {
            let base = NSFont.monospacedSystemFont(ofSize: baseSize, weight: .medium)
            return ceil(NSAttributedString(string: reference, attributes: [.font: base]).size().width * PulseMenuBar.sizeFactor(percent))
        }
        func attributed(_ value: String, percent: Int, color: NSColor) -> NSAttributedString {
            NSAttributedString(string: value, attributes: [.font: font(percent: percent), .foregroundColor: color])
        }
    }
    static func stableWidth(_ rows: StableRows, icon: CGFloat = 0, percent: Int = 100) -> CGFloat {
        contentWidth(text: rows.width(percent: percent), icon: icon) + nativeInsets
    }
    fileprivate static func drawStable(in bounds: NSRect, icon: NSImage?, rows: StableRows,
                                   padding: CGFloat, percent: Int, color: NSColor) {
        let stackHeight = min(bounds.height, rows.height(percent: percent))
        let geometry = layout(in: bounds, iconSize: icon?.size,
                              titleSize: NSSize(width: rows.width(percent: percent), height: stackHeight),
                              iconSlot: icon == nil ? 0 : scaledIconWidth(percent), padding: padding, percent: percent)
        if let icon = icon, let rect = geometry.iconRect {
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        }
        let slot = NSRect(x: geometry.titleOrigin.x, y: bounds.midY - stackHeight / 2,
                          width: rows.width(percent: percent), height: stackHeight)
        let rowHeight = slot.height / CGFloat(rows.values.count)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: slot).addClip()
        for (index, value) in rows.values.enumerated() {
            let title = rows.attributed(value, percent: percent, color: color)
            let size = title.size()
            let centerY = slot.maxY - (CGFloat(index) + 0.5) * rowHeight
            title.draw(at: NSPoint(x: slot.maxX - size.width, y: centerY - size.height / 2))
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    static func symbol(_ name: String, pointSize: CGFloat = 12) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .medium))
    }
    static func image(symbol: String, label: String, width: CGFloat) -> NSImage {
        image(icon: self.symbol(symbol), title: text(label), width: width)
    }
    static func image(icon: NSImage?, title: NSAttributedString, width: CGFloat, percent: Int = 100, rows: StableRows? = nil) -> NSImage {
        let canvas = NSSize(width: max(1, width - nativeInsets), height: rows?.height(percent: percent) ?? scaledHeight(percent))
        let image = NSImage(size: canvas, flipped: false) { rect in
            if let rows = rows {
                drawStable(in: rect, icon: icon, rows: rows, padding: 0, percent: percent, color: .black)
            } else {
                draw(in: rect, icon: icon, title: title, padding: 0, percent: percent)
            }
            return true
        }
        image.isTemplate = true
        return image
    }
    private static func applyImage(_ button: NSStatusBarButton?, _ image: NSImage?) {
        guard let button = button else { return }
        button.subviews.compactMap { $0 as? PulseMenuContentView }.forEach { $0.removeFromSuperview() }
        button.title = ""
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.alignment = .center
        button.image = image
    }
    static func apply(_ item: NSStatusItem, symbol: String, label: String, metric: Double? = nil, unread: Bool = false) {
        apply(item, icon: self.symbol(symbol), title: text(label), metric: metric, unread: unread)
    }
    static func apply(_ item: NSStatusItem, icon: NSImage?, title: NSAttributedString, metric: Double? = nil, unread: Bool = false) {
        submit(item, content: .init(icon: icon, title: title, native: .template, metric: metric, unread: unread))
    }
    static func apply(_ item: NSStatusItem, rows: StableRows, icon: NSImage? = nil, metric: Double? = nil) {
        submit(item, content: .init(icon: icon, title: text(rows.values.joined(separator: " ")), native: .template,
                                    metric: metric, stableRows: rows))
    }
    private static func applyTemplate(_ item: NSStatusItem, icon: NSImage?, title: NSAttributedString, percent: Int = 100,
                                      rows: StableRows? = nil) {
        let title = scaledTitle(title, percent: percent)
        let slot = icon == nil ? 0 : scaledIconWidth(percent)
        let w = rows.map { stableWidth($0, icon: slot, percent: percent) } ?? nativeWidth([title], icon: slot)
        resize(item, width: w)
        applyImage(item.button, image(icon: icon, title: title, width: w, percent: percent, rows: rows))
    }

    private static func scaledNativeIcon(_ source: NSImage, percent: Int) -> NSImage {
        guard percent != 100, source.size.width > 0, source.size.height > 0 else { return source }
        let factor = min(sizeFactor(percent), 22 / source.size.height)
        let size = NSSize(width: source.size.width * factor, height: source.size.height * factor)
        let result = NSImage(size: size, flipped: false) { rect in
            source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        result.isTemplate = source.isTemplate
        return result
    }
    static func iconOnlyWidth(_ image: NSImage) -> CGFloat {
        nativeWidth([], icon: ceil(image.size.width))
    }
    static func applyIcon(_ item: NSStatusItem, symbol: String, preserveSymbol: Bool = false) {
        guard let icon = self.symbol(symbol, pointSize: 14) else { return }
        icon.isTemplate = true
        applyIcon(item, image: icon, preserveSymbol: preserveSymbol)
    }
    static func applyIcon(_ item: NSStatusItem, image: NSImage, preserveSymbol: Bool = false) {
        submit(item, content: .init(icon: image, title: NSAttributedString(string: ""), native: .icon, preserveSymbol: preserveSymbol))
    }
    // Overlay a status badge without reserving width; positioning follows the same inset.
    static func attachBadge(_ badge: NSView, to item: NSStatusItem) {
        guard let button = item.button else { return }
        badge.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: badgeSize),
            badge.heightAnchor.constraint(equalToConstant: badgeSize),
            badge.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -side),
            badge.topAnchor.constraint(equalTo: button.topAnchor, constant: side)
        ])
    }
    static func applyNativeTitle(_ item: NSStatusItem, _ title: NSAttributedString, metric: Double? = nil) {
        submit(item, content: .init(icon: nil, title: title, native: .colored, metric: metric))
    }
    static func applyMixed(_ item: NSStatusItem, icon: NSImage?, label: String) {
        if icon?.isTemplate == true {
            apply(item, icon: icon, title: text(label))
        } else {
            let title = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
            submit(item, content: .init(icon: icon, title: title, native: .colored))
        }
    }
    private static func applyColored(_ item: NSStatusItem, icon: NSImage?, title: NSAttributedString,
                                     style: PulseAppearanceStyle = .init(), tintOriginal: Bool = false,
                                     accent: String? = nil, unread: Bool = false, percent: Int = 100, rows: StableRows? = nil) {
        let title = scaledTitle(title, percent: percent)
        let slot = icon == nil ? 0 : scaledIconWidth(percent)
        resize(item, width: rows.map { stableWidth($0, icon: slot, percent: percent) } ?? nativeWidth([title], icon: slot))
        guard let button = item.button else { return }
        button.title = ""
        button.image = nil
        let view: PulseMenuContentView
        if let existing = button.subviews.compactMap({ $0 as? PulseMenuContentView }).first {
            view = existing
        } else {
            view = PulseMenuContentView(frame: button.bounds)
            view.autoresizingMask = [.width, .height]
            view.setAccessibilityElement(false)
            button.addSubview(view, positioned: .below, relativeTo: nil)
        }
        view.title = title
        view.rows = rows
        view.icon = icon
        view.style = style
        view.tintOriginal = tintOriginal
        view.accent = accent
        view.unread = unread
        view.percent = percent
        view.needsDisplay = true
    }

    struct Content {
        enum Native { case template, icon, colored }
        let icon: NSImage?
        let title: NSAttributedString
        let native: Native
        var preserveSymbol = false
        var metric: Double? = nil
        var unread = false
        var stableRows: StableRows? = nil
    }

    private static func submit(_ item: NSStatusItem, content: Content) {
        if !PulseAppearanceRuntime.shared.submit(item, content: content) {
            render(item, content: content, id: nil, style: .init())
        }
    }

    static func render(_ item: NSStatusItem, content: Content, id: String?, style configured: PulseAppearanceStyle, percent requested: Int = 100) {
        let percent = PulseAppearanceSize.clamped(requested)
        let style = configured.resolved(metric: content.metric).visualStyle
        if style == .init() {
            switch content.native {
            case .template: applyTemplate(item, icon: content.icon, title: content.title, percent: percent, rows: content.stableRows)
            case .colored: applyColored(item, icon: content.icon, title: content.title, percent: percent)
            case .icon:
                if let source = content.icon {
                    let icon = scaledNativeIcon(source, percent: percent)
                    resize(item, width: iconOnlyWidth(icon)); applyImage(item.button, icon)
                }
            }
            return
        }
        let descriptor = id.map { PulseAppearanceItem.item($0) }
        var icon = content.icon
        var title = content.title
        if !content.preserveSymbol, let name = style.symbol, let custom = symbol(name) { icon = custom }
        switch style.mode {
        case .native: break
        case .icon:
            if icon == nil { icon = symbol(descriptor?.symbol ?? "app") ?? symbol("app") }
            if icon != nil { title = NSAttributedString(string: "") }
        case .value:
            if title.length > 0 { icon = nil }
        case .both:
            if icon == nil { icon = symbol(descriptor?.symbol ?? "app") ?? symbol("app") }
        }
        applyColored(item, icon: icon, title: title, style: style,
                     tintOriginal: content.native == .template,
                     accent: descriptor?.accent, unread: content.unread && title.length == 0, percent: percent,
                     rows: title.length > 0 ? content.stableRows : nil)
    }

    fileprivate static func color(_ hex: String?) -> NSColor? {
        guard let (r, g, b) = PulseAppearanceStyle.rgb(hex) else { return nil }
        return NSColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1)
    }
}

// Let the native status button own clicks, highlighting and accessibility.
// Draw directly in its bounds so AppKit's cell does not add another inset.
private final class PulseMenuContentView: NSView {
    var title = NSAttributedString(string: "")
    var rows: PulseMenuBar.StableRows?
    var icon: NSImage?
    var style = PulseAppearanceStyle()
    var tintOriginal = false
    var accent: String?
    var unread = false
    var percent = 100
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let background = PulseMenuBar.color(style.backgroundColor ?? accent) ?? NSColor.controlAccentColor
        var foreground = (superview as? NSStatusBarButton)?.contentTintColor ?? NSColor.labelColor
        if style.background != .none {
            // Keep the existing horizontal inset; the background does not add width.
            let height = min(bounds.height, rows?.height(percent: percent) ?? PulseMenuBar.scaledHeight(percent))
            let rect = NSRect(x: bounds.minX, y: bounds.midY - height / 2,
                              width: bounds.width, height: height)
            let radius = style.shape == .pill ? rect.height / 2 : 4
            background.withAlphaComponent(style.background == .tint ? 0.22 : 1).setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            if style.background == .solid,
               let darkText = PulseAppearanceStyle.contrastIsDark(style.backgroundColor ?? accent) {
                foreground = darkText ? .black : .white
            }
        }
        let custom = style != .init()
        let renderedTitle = NSMutableAttributedString(attributedString: title)
        if title.length > 0, let color = PulseMenuBar.color(style.textColor) ??
            ((custom && (tintOriginal || style.background == .solid)) ? foreground : nil) {
            renderedTitle.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: title.length))
        }
        var renderedIcon = icon
        if let source = icon, let color = PulseMenuBar.color(style.iconColor) ??
            ((custom && (source.isTemplate || tintOriginal || style.background == .solid)) ? foreground : nil) {
            let tinted = NSImage(size: source.size, flipped: false) { rect in
                source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                // Core Graphics exposes the blend operation directly in Swift.
                // Keep the glyph's alpha mask and leave the transparent pixels intact.
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.saveGState()
                context.setBlendMode(.sourceAtop)
                context.setFillColor(color.cgColor)
                context.fill(rect)
                context.restoreGState()
                return true
            }
            tinted.isTemplate = false
            renderedIcon = tinted
        }
        if let rows = rows {
            PulseMenuBar.drawStable(in: bounds, icon: renderedIcon, rows: rows, padding: PulseMenuBar.side,
                                    percent: percent, color: PulseMenuBar.color(style.textColor) ?? foreground)
        } else {
            PulseMenuBar.draw(in: bounds, icon: renderedIcon, title: renderedTitle, padding: PulseMenuBar.side, percent: percent)
        }
        if unread {
            // When the user hides the numeric unread label, keep its signal
            // as a compact dot without reserving any additional width.
            let diameter: CGFloat = max(4, 5 * PulseMenuBar.sizeFactor(percent))
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.maxX - PulseMenuBar.side - diameter,
                                      y: bounds.midY + min(bounds.height, PulseMenuBar.scaledHeight(percent)) / 2 - diameter,
                                      width: diameter, height: diameter)).fill()
        }
    }
}

// All callers are AppKit main-thread status-item owners. Keep the unstyled
// payload so preference changes redraw even tools with no telemetry updates.
private final class PulseAppearanceRuntime: NSObject {
    static let shared = PulseAppearanceRuntime()
    private final class Entry {
        weak var item: NSStatusItem?
        let id: String
        var content: PulseMenuBar.Content?
        init(_ item: NSStatusItem, id: String) { self.item = item; self.id = id }
    }
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var config = PulseAppearanceConfig()
    private var timer: Timer?
    private var observing = false

    func track(_ item: NSStatusItem, id: String, reconcile: Bool) {
        if !observing {
            observing = true
            if let loaded = try? PulseAppearanceStore.load() { config = loaded }
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(changed(_:)),
                name: PulseAppearanceStore.changed, object: nil, suspensionBehavior: .deliverImmediately)
        }
        if reconcile && timer == nil {
            // Reconcile after wake or a dropped/coalesced notification.
            let poll = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.reload() }
            RunLoop.main.add(poll, forMode: .common)
            timer = poll
        }
        entries[ObjectIdentifier(item)] = Entry(item, id: id)
    }
    @objc private func changed(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in self?.reload() }
    }
    fileprivate func reload() {
        guard let next = try? PulseAppearanceStore.load(), next != config else { return }
        config = next
        entries = entries.filter { $0.value.item != nil }
        for entry in entries.values {
            if let item = entry.item, let content = entry.content {
                PulseMenuBar.render(item, content: content, id: entry.id, style: config.style(entry.id), percent: config.size(for: entry.id))
            }
        }
    }
    func submit(_ item: NSStatusItem, content: PulseMenuBar.Content) -> Bool {
        guard let entry = entries[ObjectIdentifier(item)], entry.item === item else { return false }
        entry.content = content
        PulseMenuBar.render(item, content: content, id: entry.id, style: config.style(entry.id), percent: config.size(for: entry.id))
        return true
    }
}
