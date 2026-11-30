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
// never its own padding. Fit live content rather than reserving empty digit slots.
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

    static func make() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: initialWidth)
        item.button?.alignment = .center
        return item
    }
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
                       iconSlot: CGFloat, padding: CGFloat) -> Layout {
        let tw = ceil(titleSize.width)
        let usable = max(0, bounds.width - 2 * padding)
        let total = contentWidth(text: tw, icon: iconSlot)
        let start = bounds.minX + padding + max(0, (usable - total) / 2)
        var iconRect: NSRect?
        if let size = iconSize, size.width > 0, size.height > 0, iconSlot > 0 {
            let scale = min(iconSlot / size.width, iconHeight / size.height)
            let w = size.width * scale, h = size.height * scale
            iconRect = NSRect(x: start + (iconSlot - w) / 2, y: bounds.midY - h / 2, width: w, height: h)
        }
        let titleX = start + iconSlot + (iconSlot > 0 && tw > 0 ? gap : 0)
        return Layout(iconRect: iconRect,
                      titleOrigin: NSPoint(x: titleX, y: floor(bounds.midY - titleSize.height / 2)),
                      contentRect: NSRect(x: start, y: bounds.minY, width: total, height: bounds.height))
    }
    fileprivate static func draw(in bounds: NSRect, icon: NSImage?, title: NSAttributedString, padding: CGFloat) {
        let geometry = layout(in: bounds, iconSize: icon?.size, titleSize: title.size(),
                              iconSlot: icon == nil ? 0 : iconWidth, padding: padding)
        if let icon = icon, let rect = geometry.iconRect {
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        }
        if title.length > 0 { title.draw(at: geometry.titleOrigin) }
    }
    static func symbol(_ name: String, pointSize: CGFloat = 12) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .medium))
    }
    static func image(symbol: String, label: String, width: CGFloat) -> NSImage {
        image(icon: self.symbol(symbol), title: text(label), width: width)
    }
    static func image(icon: NSImage?, title: NSAttributedString, width: CGFloat) -> NSImage {
        let canvas = NSSize(width: max(1, width - nativeInsets), height: height)
        let image = NSImage(size: canvas, flipped: false) { rect in
            draw(in: rect, icon: icon, title: title, padding: 0)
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
    static func apply(_ item: NSStatusItem, symbol: String, label: String) {
        apply(item, icon: self.symbol(symbol), title: text(label))
    }
    static func apply(_ item: NSStatusItem, icon: NSImage?, title: NSAttributedString) {
        let w = icon == nil ? nativeWidth([title]) : width(attributed: [title])
        resize(item, width: w)
        applyImage(item.button, image(icon: icon, title: title, width: w))
    }
    static func iconOnlyWidth(_ image: NSImage) -> CGFloat {
        nativeWidth([], icon: ceil(image.size.width))
    }
    static func applyIcon(_ item: NSStatusItem, symbol: String) {
        guard let icon = self.symbol(symbol, pointSize: 14) else { return }
        icon.isTemplate = true
        applyIcon(item, image: icon)
    }
    static func applyIcon(_ item: NSStatusItem, image: NSImage) {
        resize(item, width: iconOnlyWidth(image))
        applyImage(item.button, image)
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
    static func applyNativeTitle(_ item: NSStatusItem, _ title: NSAttributedString) {
        applyColored(item, icon: nil, title: title)
    }
    static func applyMixed(_ item: NSStatusItem, icon: NSImage?, label: String) {
        if icon?.isTemplate == true {
            apply(item, icon: icon, title: text(label))
        } else {
            let title = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
            applyColored(item, icon: icon, title: title)
        }
    }
    private static func applyColored(_ item: NSStatusItem, icon: NSImage?, title: NSAttributedString) {
        resize(item, width: nativeWidth([title], icon: icon == nil ? 0 : iconWidth))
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
            button.addSubview(view)
        }
        view.title = title
        view.icon = icon
        view.needsDisplay = true
    }
}

// Let the native status button own clicks, highlighting and accessibility.
// Draw directly in its bounds so AppKit's cell does not add another inset.
private final class PulseMenuContentView: NSView {
    var title = NSAttributedString(string: "")
    var icon: NSImage?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        PulseMenuBar.draw(in: bounds, icon: icon, title: title, padding: PulseMenuBar.side)
    }
}
