import SwiftUI
import AppKit

enum PulseBrand {
    static func color(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 255) / 255,
              green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255)
    }
    static let navy = color(0x0B1E3A)
    static let blue = color(0x0A84FF)
    static let cyan = color(0x22D3F6)
    static let violet = color(0xA78BFA)
    static let mint = color(0x34D399)
    static let neutral = color(0xF2F5FB)

    static func canvas(_ dark: Bool) -> Color { dark ? color(0x121925) : neutral }
    static func surface(_ dark: Bool) -> Color { dark ? color(0x1C2636) : .white }
    static func sidebar(_ dark: Bool) -> Color { dark ? color(0x151F2E) : color(0xE8EEF8) }
    static func ink(_ dark: Bool) -> Color { dark ? color(0xF0F5FF) : navy }
    static func action(_ dark: Bool) -> Color { dark ? color(0x72B6FF) : color(0x0063CC) }
    static func running(_ dark: Bool) -> Color { dark ? mint : color(0x087A52) }
    static func border(_ dark: Bool) -> Color { dark ? color(0x344259) : color(0xDCE4F0) }
    static func module(_ id: String, dark: Bool) -> Color {
        switch id {
        case "menumeter": return action(dark)
        case "displaypulse": return dark ? cyan : color(0x087B99)
        case "networkpulse": return running(dark)
        case "portpulse": return dark ? violet : color(0x6944BD)
        case "llmpulse": return dark ? color(0xC0ACFF) : color(0x7950BE)
        case "runnerpulse": return running(dark)
        default: return dark ? color(0xADC3E4) : color(0x496487)
        }
    }
}

struct BrandMark: View {
    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "PulseHubMark", withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: "waveform.path").resizable().scaledToFit().foregroundColor(PulseBrand.blue)
            }
        }.accessibilityHidden(true)
    }
}

struct BrandPanel: ViewModifier {
    let dark: Bool
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: 14).fill(PulseBrand.surface(dark)))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(PulseBrand.border(dark), lineWidth: 1))
    }
}
