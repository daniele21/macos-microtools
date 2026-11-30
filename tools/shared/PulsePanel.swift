import AppKit

// Explicit full-width constraints: do not rely on NSStackView alignment alone.
enum PulsePanel {
    static func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal; stack.alignment = .centerY
        stack.distribution = .fill; stack.spacing = 8
        return stack
    }
    static func spacer() -> NSView {
        let v = NSView()
        v.setContentHuggingPriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return v
    }
    static func column(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading
        stack.distribution = .fill; stack.spacing = spacing
        for v in views {
            v.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        }
        return stack
    }
    static func pin(_ stack: NSView, in root: NSView, width: CGFloat, padding: CGFloat) {
        root.addSubview(stack); stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: width),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: padding),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -padding),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: padding),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -padding)
        ])
    }
    static func inset(_ child: NSView, padding: CGFloat) -> NSView {
        let card = PulseSurface()
        card.addSubview(child); child.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: padding),
            child.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -padding),
            child.topAnchor.constraint(equalTo: card.topAnchor, constant: padding),
            child.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -padding)
        ])
        return card
    }
    static func legend(_ name: String, tint: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: "● " + name)
        label.font = .systemFont(ofSize: 10, weight: .medium); label.textColor = tint
        return label
    }
}
final class PulseSurface: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; refresh() }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:)") }
    private func refresh() {
        layer?.cornerRadius = 10
        layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.55).cgColor
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        layer?.borderWidth = 0.75
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }
}
final class PulseMetricTile: NSView {
    private let value = NSTextField(labelWithString: "—")
    init(title: String, symbol: String, tint: NSColor) {
        super.init(frame: .zero)
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage())
        icon.contentTintColor = tint
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 14).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 14).isActive = true
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .medium); label.textColor = .secondaryLabelColor
        value.font = .monospacedDigitSystemFont(ofSize: 25, weight: .semibold)
        value.textColor = .labelColor; value.alignment = .left
        let card = PulsePanel.inset(PulsePanel.column([PulsePanel.row([icon, label, PulsePanel.spacer()]), value], spacing: 6), padding: 11)
        addSubview(card); card.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor), card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor), card.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:)") }
    func setValue(_ text: String) { value.stringValue = text }
}
