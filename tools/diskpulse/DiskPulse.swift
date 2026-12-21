import Foundation
import AppKit
import SwiftUI
import Combine

private func diskFormat(_ value: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}
private func dateFormat(_ date: Date?) -> String {
    date.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .none) } ?? "—"
}
final class ScanCancellation {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}
final class DiskModel: ObservableObject {
    @Published var snapshot: DiskSnapshot?
    @Published var scanning = false
    @Published var scope = FileManager.default.homeDirectoryForCurrentUser
    @Published var query = "" { didSet { selection = [] } }
    @Published var category = "All" { didSet { selection = [] } }
    @Published var minimum: Int64 = 100_000_000 { didSet { selection = [] } }
    @Published var age = 0 { didSet { selection = [] } }
    @Published var oldest = false { didSet { selection = [] } }
    @Published var folder: String? { didSet { selection = [] } }
    @Published var selection = Set<String>()
    @Published var message = ""
    @Published var fresh = false
    private var token: ScanCancellation?
    private let queue = DispatchQueue(label: "diskpulse.scan", qos: .utility)
    private let cache = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/DiskPulse/last-scan.json")
    init() {
        if let data = try? Data(contentsOf: cache), data.count < 20_000_000,
           let saved = try? JSONDecoder().decode(DiskSnapshot.self, from: data) {
            snapshot = saved
            scope = URL(fileURLWithPath: saved.root)
            message = "Saved scan · scan again before moving files to Trash."
        }
    }
    var visible: [DiskFile] {
        DiskReview.filter(snapshot?.files ?? [], query: query, category: category, minimum: minimum,
                          olderThanDays: age, oldestFirst: oldest, folder: folder, root: snapshot?.root)
    }
    var selected: [DiskFile] { visible.filter { selection.contains($0.id) } }
    var canTrash: Bool { fresh && !scanning && !selected.isEmpty && selected.allSatisfy { !$0.protected && $0.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/") } }
    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = false; panel.directoryURL = scope
        if panel.runModal() == .OK, let url = panel.url {
            scope = url; snapshot = nil; fresh = false; folder = nil; selection = []; message = ""
        }
    }
    func scan() {
        guard !scanning else { return }
        let cancel = ScanCancellation(), options = DiskOptions(root: scope)
        token = cancel; scanning = true; fresh = false; snapshot = nil
        selection = []; folder = nil; message = ""
        let destination = cache
        queue.async { [weak self] in
            let result = DiskScanner.scan(options, cancelled: { cancel.cancelled }) { partial in
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.token === cancel else { return }
                    self.snapshot = partial
                }
            }
            var saveError = false
            if result.finished != nil && !cancel.cancelled {
                do {
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: destination.deletingLastPathComponent().path)
                    try JSONEncoder().encode(result).write(to: destination, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                } catch { saveError = true }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.token === cancel else { return }
                self.snapshot = result; self.scanning = false; self.token = nil
                self.fresh = result.finished != nil && !cancel.cancelled
                self.message = self.fresh ? (saveError ? "Scan complete · unable to save snapshot." : "Scan complete.") : "Scan stopped or unavailable · partial results shown."
            }
        }
    }
    func stop() {
        guard let token = token, scanning else { return }
        token.cancel(); message = "Stopping scan…"
    }
    func reveal() { NSWorkspace.shared.activateFileViewerSelecting(selected.map { URL(fileURLWithPath: $0.path) }) }
    func clearSaved() {
        guard !scanning else { return }
        do {
            if FileManager.default.fileExists(atPath: cache.path) { try FileManager.default.removeItem(at: cache) }
            snapshot = nil; fresh = false; selection = []; folder = nil; message = "Saved results cleared."
        } catch { message = error.localizedDescription }
    }
    func trash() {
        let review = selected
        guard canTrash else { return }
        let alert = NSAlert()
        alert.messageText = "Move \(review.count) selected file(s) to Trash?"
        alert.informativeText = "Selected size: \(diskFormat(review.reduce(0) { $0 + $1.size })). Files are not permanently deleted. Disk space may not be freed until Trash is emptied, and shared APFS blocks can affect the actual space recovered."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Move to Trash")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        var removed = Set<String>(), failures = 0
        for file in review {
            guard DiskReview.canTrash(file) else { failures += 1; continue }
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: file.path), resultingItemURL: nil)
                removed.insert(file.id)
            } catch { failures += 1 }
        }
        snapshot?.files.removeAll { removed.contains($0.id) }
        selection = []; fresh = false
        message = "\(removed.count) moved to Trash · \(failures) skipped/failed. Rescan to update totals."
        try? FileManager.default.removeItem(at: cache)
    }
}

struct DiskView: View {
    @ObservedObject var model: DiskModel
    @Environment(\.colorScheme) var scheme
    var dark: Bool { scheme == .dark }
    var accent: Color { PulseBrand.action(dark) }
    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let result = model.snapshot {
                summary(result)
                Divider()
                HSplitView {
                    sidebar(result).frame(minWidth: 200, idealWidth: 230, maxWidth: 300)
                    VStack(spacing: 0) {
                        filters
                        Divider()
                        results
                        Divider()
                        footer
                    }.frame(minWidth: 490)
                    if let file = model.selected.count == 1 ? model.selected.first : nil {
                        inspector(file).frame(minWidth: 220, idealWidth: 250, maxWidth: 310)
                    }
                }
            } else {
                Spacer()
                VStack(spacing: 14) {
                    Image(systemName: "internaldrive").font(.system(size: 48, weight: .light)).foregroundColor(accent)
                    Text(model.scanning ? "Preparing scan…" : "Find what is using your disk").font(.title2.weight(.semibold))
                    Text("Choose a folder and scan its metadata. Nothing is deleted automatically.")
                        .foregroundColor(.secondary).multilineTextAlignment(.center)
                    if model.scanning { ProgressView() }
                    else { Button("Scan selected folder") { model.scan() }.buttonStyle(.borderedProminent).tint(accent) }
                }.padding(30)
                Spacer()
            }
        }.frame(minWidth: 980, minHeight: 540)
         .background(PulseBrand.canvas(dark))
    }
    var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "internaldrive.fill").font(.system(size: 23)).foregroundColor(accent)
                .frame(width: 40, height: 40).background(accent.opacity(0.10)).cornerRadius(10)
            VStack(alignment: .leading, spacing: 3) {
                Text("DiskPulse").font(.title2.weight(.semibold))
                Text(model.scope.path).font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button("Choose folder…") { model.choose() }.disabled(model.scanning)
            Menu {
                Button("Clear saved scan") { model.clearSaved() }.disabled(model.scanning)
            } label: { Image(systemName: "ellipsis.circle") }.fixedSize()
            if model.scanning {
                ProgressView().controlSize(.small)
                Button("Stop") { model.stop() }
            } else {
                Button { model.scan() } label: { Label("Scan", systemImage: "magnifyingglass") }
                    .buttonStyle(.borderedProminent).tint(accent)
            }
        }.padding(18)
    }
    func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Text(label).font(.caption).foregroundColor(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    func summary(_ result: DiskSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                metric(diskFormat(result.bytes), "Scanned footprint (estimate)")
                metric(result.matching.formatted(), "Large files ≥ 100 MB")
                metric(result.visited.formatted(), "Entries inspected")
                metric(result.skipped.formatted(), "Skipped / inaccessible")
            }
            HStack {
                if model.scanning { ProgressView().controlSize(.small); Text("Scanning metadata…") }
                else { Text(model.message.isEmpty ? "Last scan" : model.message) }
                Spacer()
                if let finished = result.finished { Text(dateFormat(finished)) }
            }.font(.caption).foregroundColor(.secondary)
            if result.truncated || result.allocationUnknown > 0 {
                Text("Top \(result.files.count) retained. \(result.allocationUnknown) entries have no allocated-size estimate.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }.padding(16).background(PulseBrand.surface(dark))
    }
    func sidebar(_ result: DiskSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Folders").font(.headline).padding(.horizontal, 12).padding(.top, 14)
            Button { model.folder = nil } label: {
                HStack { Label("All files", systemImage: "folder"); Spacer() }
                    .padding(8).background(model.folder == nil ? accent.opacity(0.12) : Color.clear).cornerRadius(7)
            }.buttonStyle(.plain).padding(.horizontal, 6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(result.groups.filter { $0.path != "(Other folders)" }) { group in
                        Button { model.folder = group.path } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(group.path == result.root ? "Root files" : URL(fileURLWithPath: group.path).lastPathComponent).lineLimit(1)
                                    Spacer()
                                    Text(diskFormat(group.bytes)).font(.caption).monospacedDigit().foregroundColor(.secondary)
                                }
                                GeometryReader { geo in
                                    RoundedRectangle(cornerRadius: 2).fill(accent.opacity(0.6))
                                        .frame(width: geo.size.width * CGFloat(min(1, Double(group.bytes) / Double(max(1, result.bytes)))))
                                }.frame(height: 3)
                            }.padding(8).background(model.folder == group.path ? accent.opacity(0.12) : Color.clear).cornerRadius(7)
                        }.buttonStyle(.plain).help(group.path)
                    }
                }.padding(.horizontal, 6)
            }
            Text("Folder totals include smaller files. Select a folder to filter retained results.")
                .font(.caption).foregroundColor(.secondary).padding(10)
        }
    }
    var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search file name or path", text: $model.query).textFieldStyle(.roundedBorder)
            HStack {
                Picker("Category", selection: $model.category) {
                    Text("All types").tag("All")
                    ForEach(DiskKind.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                }.labelsHidden()
                Picker("Minimum size", selection: $model.minimum) {
                    Text("100 MB+").tag(Int64(100_000_000))
                    Text("1 GB+").tag(Int64(1_000_000_000))
                    Text("5 GB+").tag(Int64(5_000_000_000))
                    Text("10 GB+").tag(Int64(10_000_000_000))
                }.labelsHidden()
                Picker("Last modified", selection: $model.age) {
                    Text("Any date").tag(0); Text("30+ days").tag(30); Text("90+ days").tag(90); Text("180+ days").tag(180)
                }.labelsHidden()
                Picker("Sort", selection: $model.oldest) {
                    Text("Largest first").tag(false); Text("Oldest first").tag(true)
                }.labelsHidden()
            }.controlSize(.small)
        }.padding(12)
    }
    var results: some View {
        let files = model.visible
        return VStack(spacing: 0) {
            HStack {
                Text("File").frame(maxWidth: .infinity, alignment: .leading)
                Text("On disk").frame(width: 88, alignment: .trailing)
                Text("Modified").frame(width: 98, alignment: .trailing)
            }.font(.caption.weight(.medium)).foregroundColor(.secondary).padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
            if files.isEmpty {
                Spacer()
                Text(model.scanning ? "Looking for large files…" : "No files match these filters.").foregroundColor(.secondary)
                Spacer()
            } else {
                List(selection: $model.selection) {
                    ForEach(files) { file in
                        HStack(spacing: 8) {
                            Image(systemName: file.kind == .models ? "brain" : file.kind == .media ? "film" : "doc")
                                .foregroundColor(.secondary).frame(width: 19)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name).fontWeight(.medium).lineLimit(1)
                                Text(file.parent).font(.caption2).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Text(file.allocated.map(diskFormat) ?? "—").monospacedDigit().frame(width: 88, alignment: .trailing)
                            Text(dateFormat(file.modified)).font(.caption).frame(width: 98, alignment: .trailing)
                        }.padding(.vertical, 3).tag(file.id).help(file.path)
                    }
                }.listStyle(.plain)
            }
        }
    }
    var footer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(model.visible.count) files · \(model.selected.count) selected").font(.caption.weight(.medium))
                Text(diskFormat(model.selected.reduce(0) { $0 + $1.size }) + " selected (estimate)").font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Button("Show in Finder") { model.reveal() }.disabled(model.selected.isEmpty)
            Button("Move to Trash") { model.trash() }.disabled(!model.canTrash)
        }.padding(12)
    }
    func inspector(_ file: DiskFile) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "doc").font(.system(size: 34)).foregroundColor(accent)
                Text(file.name).font(.headline).textSelection(.enabled)
                Text(file.path).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                Divider()
                detail("Type", file.kind.rawValue)
                detail("Logical size", diskFormat(file.bytes))
                detail("Allocated size", file.allocated.map(diskFormat) ?? "Unavailable")
                detail("Last modified", dateFormat(file.modified))
                detail("Created", dateFormat(file.created))
                detail("Last access (may be unreliable)", dateFormat(file.accessed))
                Divider()
                if file.protected {
                    Label("Protected location or application data. Review in Finder.", systemImage: "lock.shield").foregroundColor(.secondary).font(.caption)
                } else {
                    Text("Age alone does not indicate whether a file is safe to remove. Allocated size is not guaranteed reclaimable space.").font(.caption).foregroundColor(.secondary)
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }.background(PulseBrand.surface(dark))
    }
    func detail(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(key).font(.caption).foregroundColor(.secondary)
            Text(value).font(.system(size: 13, weight: .medium)).textSelection(.enabled)
        }
    }
}
@main
final class DiskPulseApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var model: DiskModel?
    private var statusItem: NSStatusItem?
    static func main() {
        let app = NSApplication.shared
        let delegate = DiskPulseApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
        withExtendedLifetime(delegate) {}
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = DiskModel(); self.model = model
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 690),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        win.title = "DiskPulse"; win.minSize = NSSize(width: 980, height: 540)
        win.contentView = NSHostingView(rootView: DiskView(model: model))
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center(); window = win
        installMenuShortcut()
        installApplicationMenu()
        showWindow(nil)
    }
    private func installMenuShortcut() {
        // Shared rendering, spacing, size, colors and symbol overrides. This
        // passive shortcut needs notifications only, not appearance polling.
        let item = PulseMenuBar.make(id: "diskpulse", reconcileAppearance: false)
        PulseMenuBar.applyIcon(item, symbol: "internaldrive")
        statusItem = item
        item.button?.target = self
        item.button?.action = #selector(menuClicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.toolTip = "DiskPulse · Open disk analysis · Right-click for Quit"
        item.button?.setAccessibilityLabel("DiskPulse: Open disk analysis")
    }
    private func installApplicationMenu() {
        let bar = NSMenu(), appItem = NSMenuItem()
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open DiskPulse", action: #selector(showWindow(_:)), keyEquivalent: "o")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit DiskPulse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApplication.shared
        menu.addItem(quit)
        appItem.submenu = menu; bar.addItem(appItem)
        NSApplication.shared.mainMenu = bar
    }
    @objc private func menuClicked(_ sender: NSStatusBarButton) {
        if let event = NSApplication.shared.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            let menu = NSMenu()
            let open = NSMenuItem(title: "Open DiskPulse", action: #selector(showWindow(_:)), keyEquivalent: "")
            open.target = self; menu.addItem(open)
            menu.addItem(.separator())
            let quit = NSMenuItem(title: "Quit DiskPulse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
            quit.target = NSApplication.shared; menu.addItem(quit)
            NSMenu.popUpContextMenu(menu, with: event, for: sender)
        } else {
            showWindow(sender)
        }
    }
    @objc private func showWindow(_ sender: Any?) {
        PulseMenuBar.refreshAppearance()
        guard let window = window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    // Close the analysis window but retain the passive shortcut. Cancel any
    // requested scan when hiding it; only an explicit Scan starts work again.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model?.stop()
        sender.orderOut(nil)
        return false
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow(nil)
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        model?.stop()
        if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
        statusItem = nil
    }
}
