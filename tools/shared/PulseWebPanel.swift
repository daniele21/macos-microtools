import AppKit

// Accessory apps have no visible Edit menu. Keep the standard responder-chain
// actions available and route shortcuts only while the embedded view has focus.
@MainActor
final class PulseWebPanel {
    private weak var content: NSView?
    private var monitor: Any?

    init(content: NSView) { self.content = content }

    static func editAction(characters: String, modifiers: NSEvent.ModifierFlags) -> Selector? {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        if flags == [.command, .shift], characters.lowercased() == "z" { return Selector(("redo:")) }
        guard flags == [.command] else { return nil }
        switch characters.lowercased() {
        case "x": return Selector(("cut:"))
        case "c": return Selector(("copy:"))
        case "v": return Selector(("paste:"))
        case "a": return Selector(("selectAll:"))
        case "z": return Selector(("undo:"))
        default: return nil
        }
    }

    static func installEditMenu() {
        let main = NSApp.mainMenu ?? NSMenu()
        guard main.items.allSatisfy({ $0.submenu?.title != "Edit" }) else { return }
        if main.items.isEmpty {
            let appItem = NSMenuItem()
            appItem.submenu = NSMenu(title: ProcessInfo.processInfo.processName)
            main.addItem(appItem)
        }
        let edit = NSMenu(title: "Edit")
        for (title, key, flags) in [
            ("Undo", "z", NSEvent.ModifierFlags.command),
            ("Redo", "z", [.command, .shift]),
            ("Cut", "x", .command), ("Copy", "c", .command),
            ("Paste", "v", .command), ("Select All", "a", .command)
        ] {
            let item = NSMenuItem(title: title, action: editAction(characters: key, modifiers: flags), keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            item.target = nil
            edit.addItem(item)
        }
        let item = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        item.submenu = edit
        main.addItem(item)
        NSApp.mainMenu = main
    }

    private func ownsFocus(in window: NSWindow) -> Bool {
        guard let content, content.window === window,
              let responder = window.firstResponder as? NSView else { return false }
        return responder === content || responder.isDescendant(of: content)
    }

    func didShow() {
        guard let content, let window = content.window else { return }
        window.makeKey()
        if !ownsFocus(in: window) { window.makeFirstResponder(content) }
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let window = event.window, window.isKeyWindow,
                      self.ownsFocus(in: window),
                      let key = event.charactersIgnoringModifiers,
                      let action = Self.editAction(characters: key, modifiers: event.modifierFlags)
                else { return event }
                // A failed action falls through to normal AppKit/WebKit handling.
                return NSApp.sendAction(action, to: nil, from: nil) ? nil : event
            }
        }
    }

    func willClose() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        if let window = content?.window, ownsFocus(in: window) {
            window.makeFirstResponder(nil)
        }
    }
}
