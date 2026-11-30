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
// never its own padding. Native-only paths keep AppKit's necessary cell insets
// for colored attributed titles / mixed template and non-template images.
enum PulseMenuBar {
    static let side: CGFloat = 2
    static let gap: CGFloat = 2
    static let iconWidth: CGFloat = 12
    static let height: CGFloat = 18
    static let iconOnlyWidth: CGFloat = 20 + 2 * side
    static let nativeInsets: CGFloat = 16
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    static func make(width: CGFloat) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: width)
        item.button?.alignment = .center
        return item
    }
    static func makeIcon() -> NSStatusItem { make(width: iconOnlyWidth) }
    static func resize(_ item: NSStatusItem, width: CGFloat) {
        if item.length != width { item.length = width }
    }

    static func text(_ label: String) -> NSAttributedString {
        NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.black])
    }
    static func width(_ labels: [String]) -> CGFloat {
        width(attributed: labels.map { text($0) })
    }
    static func width(attributed labels: [NSAttributedString]) -> CGFloat {
        iconWidth + gap + ceil(labels.map { $0.size().width }.max() ?? 0) + side * 2
    }
    static func nativeWidth(_ labels: [NSAttributedString], icon: CGFloat = 0) -> CGFloat {
        ceil((labels.map { $0.size().width }.max() ?? 0) + nativeInsets + (icon > 0 ? icon + gap : 0))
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
    static func applyImage(_ button: NSStatusBarButton?, _ image: NSImage?) {
        guard let button = button else { return }
        button.title = ""
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.alignment = .center
        button.image = image
    }
    static func apply(_ button: NSStatusBarButton?, symbol: String, label: String, width: CGFloat) {
        applyImage(button, image(symbol: symbol, label: label, width: width))
    }
    static func applyIcon(_ button: NSStatusBarButton?, symbol: String) {
        let icon = self.symbol(symbol, pointSize: 14)
        icon?.isTemplate = true
        applyImage(button, icon)
    }
    static func applyNativeTitle(_ button: NSStatusBarButton?, _ title: NSAttributedString) {
        guard let button = button else { return }
        button.imagePosition = .noImage
        button.attributedTitle = title
    }
    // Preserve independently colored icons while letting macOS tint the count.
    static func applyMixed(_ button: NSStatusBarButton?, icon: NSImage?, label: String) {
        guard let button = button else { return }
        button.imagePosition = .imageLeft
        button.imageScaling = .scaleProportionallyDown
        button.image = icon
        button.font = font
        button.contentTintColor = nil
        button.title = label
    }
}
