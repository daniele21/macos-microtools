import AppKit

@main
struct PulseMenuLayoutTests {
    static func main() {
        let inset = PulseMenuBar.side
        let gap = PulseMenuBar.gap
        let title = PulseMenuBar.text("0")
        let titleWidth = ceil(title.size().width)
        let width = PulseMenuBar.width(["0"])
        precondition(width == 2 * inset + PulseMenuBar.iconWidth + gap + titleWidth)
        let size = NSSize(width: 12, height: 12)
        let bounds = NSRect(x: 0, y: 0, width: width, height: PulseMenuBar.height)
        let colored = PulseMenuBar.layout(in: bounds, iconSize: size, titleSize: title.size(), iconSlot: PulseMenuBar.iconWidth, padding: inset)
        let template = PulseMenuBar.layout(in: bounds.insetBy(dx: inset, dy: 0), iconSize: size, titleSize: title.size(), iconSlot: PulseMenuBar.iconWidth, padding: 0)
        precondition(colored.contentRect == template.contentRect)
        precondition(colored.iconRect == template.iconRect)
        precondition(colored.titleOrigin == template.titleOrigin)
        precondition(colored.contentRect.minX == inset && colored.contentRect.maxX == width - inset)
        precondition(colored.titleOrigin.x - colored.iconRect!.maxX == gap)
        let textOnlyWidth = PulseMenuBar.nativeWidth([title])
        let textOnly = PulseMenuBar.layout(in: NSRect(x: 0, y: 0, width: textOnlyWidth, height: PulseMenuBar.height), iconSize: nil, titleSize: title.size(), iconSlot: 0, padding: inset)
        precondition(textOnly.contentRect.minX == inset && textOnly.contentRect.maxX == textOnlyWidth - inset)
        let item = PulseMenuBar.make()
        defer { NSStatusBar.system.removeStatusItem(item) }
        for label in ["0", "99+", "—", "1000 W", "4/4", "125°C", ""] {
            PulseMenuBar.apply(item, symbol: "message", label: label)
            precondition(item.length == PulseMenuBar.width([label]))
            precondition(item.button?.image?.size.width == item.length - 2 * inset)
            precondition(item.button?.title.isEmpty == true)
        }
        let icon = NSImage(size: NSSize(width: 17, height: 17))
        icon.isTemplate = true
        PulseMenuBar.applyIcon(item, image: icon)
        precondition(item.length == 17 + 2 * inset)
        PulseMenuBar.applyNativeTitle(item, title)
        precondition(item.length == textOnlyWidth)
        PulseMenuBar.applyMixed(item, icon: NSImage(size: size), label: "0")
        precondition(item.length == width)
        PulseMenuBar.apply(item, symbol: "message", label: "0")
        precondition(item.length == width && item.button?.image != nil)
        let badge = NSView()
        PulseMenuBar.attachBadge(badge, to: item)
        precondition(item.length == width)
        precondition(badge.superview === item.button)
        let payload = PulseMenuBar.Content(icon: PulseMenuBar.symbol("bolt"), title: PulseMenuBar.text("0"), native: .template, metric: 20, unread: true)
        let custom = PulseAppearanceStyle(symbol: "flame", iconColor: "FFFFFF", textColor: "FFFFFF",
                                          backgroundColor: "123456", background: .solid, shape: .pill)
        PulseMenuBar.render(item, content: payload, id: "powerpulse", style: custom)
        precondition(item.length == width)
        precondition(item.button?.image == nil)
        precondition(badge.superview === item.button)
        var iconOnly = custom
        iconOnly.mode = .icon
        PulseMenuBar.render(item, content: payload, id: "powerpulse", style: iconOnly)
        precondition(item.length == PulseMenuBar.nativeInsets + PulseMenuBar.iconWidth)
        var valueOnly = custom
        valueOnly.mode = .value
        PulseMenuBar.render(item, content: payload, id: "powerpulse", style: valueOnly)
        precondition(item.length == textOnlyWidth)
        PulseMenuBar.render(item, content: payload, id: "powerpulse", style: .init())
        precondition(item.length == width && item.button?.image?.isTemplate == true)
        precondition(badge.superview === item.button)
        let original = PulseMenuBar.text("1000 W")
        let small = PulseMenuBar.scaledTitle(original, percent: 75)
        let large = PulseMenuBar.scaledTitle(original, percent: 125)
        precondition(small.size().width < original.size().width && large.size().width > original.size().width)
        let sizedPayload = PulseMenuBar.Content(icon: PulseMenuBar.symbol("bolt"), title: original, native: .template)
        for style in [PulseAppearanceStyle(), custom] {
            var widths: [CGFloat] = []
            for percent in [75, 100, 125] {
                PulseMenuBar.render(item, content: sizedPayload, id: "powerpulse", style: style, percent: percent)
                let title = PulseMenuBar.scaledTitle(original, percent: percent)
                let slot = PulseMenuBar.scaledIconWidth(percent)
                precondition(item.length == PulseMenuBar.nativeWidth([title], icon: slot))
                let bounds = NSRect(x: 0, y: 0, width: item.length, height: PulseMenuBar.scaledHeight(percent))
                let geometry = PulseMenuBar.layout(in: bounds, iconSize: size, titleSize: title.size(), iconSlot: slot, padding: inset, percent: percent)
                precondition(geometry.contentRect.minX == inset && geometry.contentRect.maxX == item.length - inset)
                precondition(badge.superview === item.button)
                widths.append(item.length)
            }
            precondition(widths[0] < widths[1] && widths[1] < widths[2])
        }
        let iconPayload = PulseMenuBar.Content(icon: icon, title: NSAttributedString(string: ""), native: .icon)
        PulseMenuBar.render(item, content: iconPayload, id: "displaypulse", style: .init(), percent: 75)
        let smallIcon = item.length
        PulseMenuBar.render(item, content: iconPayload, id: "displaypulse", style: .init(), percent: 125)
        precondition(smallIcon < PulseMenuBar.iconOnlyWidth(icon) && item.length > PulseMenuBar.iconOnlyWidth(icon))
        print("Shared menu layout: native, colored, custom styles, scaling, icon-only, value-only and badge tests passed")
    }
}
