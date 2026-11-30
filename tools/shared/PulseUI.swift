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


#if canImport(AppKit)
// A single template image avoids NSStatusBarButton's native image/title gap.
// Reserve only the widest supported label plus a small, stable outer inset.
enum PulseMenuGlyph {
    static let side: CGFloat = 2
    static let gap: CGFloat = 2
    static let iconWidth: CGFloat = 12
    static let height: CGFloat = 18
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    static func text(_ label: String) -> NSAttributedString {
        NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.black])
    }
    static func width(_ labels: [String]) -> CGFloat {
        iconWidth + gap + ceil(labels.map { text($0).size().width }.max() ?? 0) + side * 2
    }
    static func image(symbol: String, label: String, width: CGFloat) -> NSImage {
        let title = text(label)
        let measured = title.size()
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        let canvas = NSSize(width: width - side * 2, height: height)
        let image = NSImage(size: canvas, flipped: false) { rect in
            let content = iconWidth + (label.isEmpty ? 0 : gap + ceil(measured.width))
            let start = max(0, floor((rect.width - content) / 2))
            if let icon = icon, icon.size.width > 0, icon.size.height > 0 {
                let scale = min(iconWidth / icon.size.width, 14 / icon.size.height)
                let w = icon.size.width * scale
                let h = icon.size.height * scale
                icon.draw(in: NSRect(x: start + (iconWidth - w) / 2,
                                     y: (rect.height - h) / 2, width: w, height: h),
                          from: .zero, operation: .sourceOver, fraction: 1)
            }
            if !label.isEmpty {
                title.draw(at: NSPoint(x: start + iconWidth + gap,
                                      y: floor((rect.height - measured.height) / 2)))
            }
            return true
        }
        image.isTemplate = true
        return image
    }
    static func apply(_ button: NSStatusBarButton?, symbol: String, label: String, width: CGFloat) {
        guard let button = button else { return }
        button.title = ""
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.alignment = .center
        button.image = image(symbol: symbol, label: label, width: width)
    }
}
#endif
