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
    private static let initialWidth: CGFloat = 2 * side + iconWidth
    static let nativeInsets: CGFloat = 2 * side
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
        let textWidth = ceil(labels.map { $0.size().width }.max() ?? 0)
        return iconWidth + (textWidth > 0 ? gap + textWidth : 0) + side * 2
    }
    static func nativeWidth(_ labels: [NSAttributedString], icon: CGFloat = 0) -> CGFloat {
        let textWidth = ceil(labels.map { $0.size().width }.max() ?? 0)
        return textWidth + nativeInsets + (icon > 0 ? icon + (textWidth > 0 ? gap : 0) : 0)
    }
    static func symbol(_ name: String, pointSize: CGFloat = 12) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .medium))
    }
    static func image(symbol: String, label: String, width: CGFloat) -> NSImage {
        image(icon: self.symbol(symbol), title: text(label), width: width)
    }
    static func image(icon: NSImage?, title: NSAttributedString, width: CGFloat) -> NSImage {
        let measured = title.size()
        let canvas = NSSize(width: width - side * 2, height: height)
        let hasText = title.length > 0
        let iconSpace = icon == nil ? 0 : iconWidth + (hasText ? gap : 0)
        let image = NSImage(size: canvas, flipped: false) { rect in
            let content = iconSpace + ceil(measured.width)
            let start = max(0, floor((rect.width - content) / 2))
            if let icon = icon, icon.size.width > 0, icon.size.height > 0 {
                let scale = min(iconWidth / icon.size.width, 14 / icon.size.height)
                let w = icon.size.width * scale
                let h = icon.size.height * scale
                icon.draw(in: NSRect(x: start + (iconWidth - w) / 2,
                                     y: (rect.height - h) / 2, width: w, height: h),
                          from: .zero, operation: .sourceOver, fraction: 1)
            }
            if hasText {
                title.draw(at: NSPoint(x: start + iconSpace,
                                      y: floor((rect.height - measured.height) / 2)))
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
    static func apply(_ item: NSStatusItem, symbol: String, label: String) {
        apply(item, icon: self.symbol(symbol), title: text(label))
    }
    static func apply(_ item: NSStatusItem, icon: NSImage?, title: NSAttributedString) {
        let w = icon == nil ? nativeWidth([title]) : width(attributed: [title])
        resize(item, width: w)
        applyImage(item.button, image(icon: icon, title: title, width: w))
    }
    static func iconOnlyWidth(_ image: NSImage) -> CGFloat {
        ceil(image.size.width) + 2 * side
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
        let size = title.size()
        let iconSpace = icon == nil ? 0 : PulseMenuBar.iconWidth + (title.length > 0 ? PulseMenuBar.gap : 0)
        let start = max(0, floor((bounds.width - iconSpace - ceil(size.width)) / 2))
        if let icon = icon, icon.size.width > 0, icon.size.height > 0 {
            let scale = min(PulseMenuBar.iconWidth / icon.size.width, 14 / icon.size.height)
            let w = icon.size.width * scale
            let h = icon.size.height * scale
            icon.draw(in: NSRect(x: start + (PulseMenuBar.iconWidth - w) / 2,
                                 y: (bounds.height - h) / 2, width: w, height: h),
                      from: .zero, operation: .sourceOver, fraction: 1)
        }
        title.draw(at: NSPoint(x: start + iconSpace, y: floor((bounds.height - size.height) / 2)))
    }
}
