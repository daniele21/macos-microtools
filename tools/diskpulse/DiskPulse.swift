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
    @Published var overview = true
    @Published private var review: DiskReviewLog?
    private var token: ScanCancellation?
    private let queue = DispatchQueue(label: "diskpulse.scan", qos: .utility)
    private let store = DiskScanStore(directory: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/DiskPulse"))
    init() {
        if let saved = try? store.load() { present(saved) }
    }
    private func present(_ saved: DiskSnapshot) {
        snapshot = saved; scope = URL(fileURLWithPath: saved.root)
        review = store.review(for: saved); folder = nil; selection = []; overview = true
        message = "Saved scan · selected files will be checked individually before Trash."
    }
    var remaining: [DiskFile] {
        let moved = !scanning ? (review?.moved ?? []) : []
        return (snapshot?.files ?? []).filter { !moved.contains($0.id) }
    }
    var movedBytes: Int64 {
        guard !scanning, let moved = review?.moved else { return 0 }
        return (snapshot?.files ?? []).filter { moved.contains($0.id) }.reduce(0) { $0 + $1.size }
    }
    var movedCount: Int { scanning ? 0 : (review?.moved.count ?? 0) }
    var visible: [DiskFile] {
        DiskReview.filter(remaining, query: query, category: category, minimum: minimum,
                          olderThanDays: age, oldestFirst: oldest, folder: folder, root: snapshot?.root)
    }
    var selected: [DiskFile] { visible.filter { selection.contains($0.id) } }
    var canTrash: Bool { !scanning && snapshot?.finished != nil && !selected.isEmpty }
    func resetFilters() {
        query = ""; category = "All"; minimum = 100_000_000; age = 0; oldest = false; folder = nil; selection = []
    }
    func drill(folder path: String? = nil, category kind: String = "All", age days: Int = 0) {
        resetFilters(); folder = path; category = kind; age = days; overview = false
    }
    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = false; panel.directoryURL = scope
        if panel.runModal() == .OK, let url = panel.url {
            scope = url
            message = "New scan location selected. Your existing results are retained until a new scan completes."
        }
    }
    func scan() {
        guard !scanning else { return }
        let cancel = ScanCancellation(), options = DiskOptions(root: scope)
        let prior = snapshot
        token = cancel; scanning = true; snapshot = nil
        resetFilters(); message = ""
        let destination = store
        queue.async { [weak self] in
            let result = DiskScanner.scan(options, cancelled: { cancel.cancelled }) { partial in
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.token === cancel else { return }
                    self.snapshot = partial
                }
            }
            var saveError: Error?
            let completed = result.finished != nil && !cancel.cancelled
            if completed {
                do { try destination.save(result) } catch { saveError = error }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.token === cancel else { return }
                self.scanning = false; self.token = nil
                if completed {
                    self.snapshot = result; self.review = DiskReviewLog(snapshot: result)
                    self.overview = true
                    self.message = saveError.map { "Scan complete · save failed: " + $0.localizedDescription + ". Export this scan before quitting." } ?? "Scan complete · saved locally."
                } else {
                    self.snapshot = prior ?? result
                    self.message = prior != nil ? "Scan stopped · previous scan restored." : "Scan stopped or unavailable · partial results shown."
                }
            }
        }
    }
    func stop() {
        guard let token = token, scanning else { return }
        token.cancel(); message = "Stopping scan…"
    }
    func reveal() { NSWorkspace.shared.activateFileViewerSelecting(selected.map { URL(fileURLWithPath: $0.path) }) }
    func exportScan() {
        guard let snapshot = snapshot, !scanning else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "DiskPulse-scan-\(Int((snapshot.finished ?? Date()).timeIntervalSince1970)).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try JSONEncoder().encode(snapshot).write(to: url, options: .atomic); message = "Original scan exported." }
        catch { message = "Export failed: " + error.localizedDescription }
    }
    func importScan() {
        guard !scanning else { return }
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let incoming = try store.decode(url)
            guard incoming.finished != nil else { message = "Only completed scans can be imported."; return }
            try store.save(incoming); present(incoming)
        } catch { message = "Import failed: " + error.localizedDescription }
    }
    func restorePrevious() {
        guard !scanning else { return }
        do {
            let saved = try store.decode(store.previousURL)
            try store.save(saved); present(saved)
        } catch { message = "Previous scan unavailable: " + error.localizedDescription }
    }
    func trash() {
        let requested = selected
        guard !scanning, let snapshot = snapshot, snapshot.finished != nil,
              var log = review ?? DiskReviewLog(snapshot: snapshot), !requested.isEmpty else { return }
        // Check just the requested files rather than rescanning the disk.
        var issues: [String] = []
        let eligible = requested.filter { file in
            if let reason = DiskReview.validationBlock(file) { issues.append("\(file.name): \(reason)"); return false }
            return true
        }
        guard !eligible.isEmpty else {
            showIssues(title: "No selected files can be moved", issues: issues)
            message = "Nothing moved. Original scan retained."
            return
        }
        let alert = NSAlert()
        alert.messageText = "Move \(eligible.count) verified file(s) to Trash?"
        let names = eligible.prefix(6).map(\.path).joined(separator: "\n")
        let skipped = issues.isEmpty ? "" : "\n\n\(issues.count) selected files will be skipped (protected, changed, or unavailable)."
        alert.informativeText = "\(diskFormat(eligible.reduce(0) { $0 + $1.size })) selected (estimated).\n\n\(names)\(eligible.count > 6 ? "\n…" : "")\(skipped)\n\nFiles are not permanently deleted. Actual reclaimable space may differ."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel"); alert.addButton(withTitle: "Move to Trash")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        var removed = 0
        for file in eligible {
            if let reason = DiskReview.validationBlock(file) { issues.append("\(file.name): \(reason)"); continue }
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: file.path), resultingItemURL: nil)
                log.moved.insert(file.id); removed += 1
            } catch { issues.append("\(file.name): \(error.localizedDescription)") }
        }
        review = log; selection = []
        var saved = true
        if removed > 0 {
            do { try store.saveReview(log) } catch { saved = false; issues.append("Review log could not be saved: " + error.localizedDescription) }
        }
        message = "\(removed) moved to Trash · \(requested.count - removed) not moved. Original scan retained." + (saved ? "" : " Review status not saved.")
        if !issues.isEmpty { showIssues(title: "Trash review", issues: issues) }
    }
    private func showIssues(title: String, issues: [String]) {
        let alert = NSAlert(); alert.messageText = title
        alert.informativeText = issues.prefix(8).joined(separator: "\n\n") + (issues.count > 8 ? "\n\n…and \(issues.count - 8) more." : "")
        alert.addButton(withTitle: "OK"); alert.runModal()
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
                HStack {
                    Picker("View", selection: $model.overview) {
                        Text("Overview").tag(true)
                        Text("Files").tag(false)
                    }.pickerStyle(.segmented).frame(width: 210)
                    Spacer()
                    Text("Scan: " + result.root).font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                }.padding(.horizontal, 16).padding(.vertical, 8)
                Divider()
                if model.overview {
                    overview(result)
                } else {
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
                Button("Export original scan…") { model.exportScan() }.disabled(model.scanning || model.snapshot == nil)
                Button("Import saved scan…") { model.importScan() }.disabled(model.scanning)
                Button("Restore previous scan") { model.restorePrevious() }.disabled(model.scanning)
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
                metric(diskFormat(result.bytes), "Space at scan (estimate)")
                metric(result.matching.formatted(), "Large files at scan")
                metric(result.visited.formatted(), "Entries inspected")
                metric(result.skipped.formatted(), "Skipped / inaccessible")
            }
            HStack {
                if model.scanning { ProgressView().controlSize(.small); Text("Scanning metadata…") }
                else { Text(model.message.isEmpty ? "Last scan" : model.message) }
                Spacer()
                if let finished = result.finished { Text(dateFormat(finished)) }
            }.font(.caption).foregroundColor(.secondary)
            if model.movedCount > 0 {
                Label("\(model.movedCount) moved to Trash · \(diskFormat(model.movedBytes)) selected at scan", systemImage: "trash")
                    .font(.caption).foregroundColor(.secondary)
            }
            if result.truncated || result.allocationUnknown > 0 {
                Text("Top \(result.files.count) retained. \(result.allocationUnknown) entries have no allocated-size estimate.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }.padding(16).background(PulseBrand.surface(dark))
    }
    func overview(_ result: DiskSnapshot) -> some View {
        let retained = model.remaining
        let amount = retained.reduce(Int64(0)) { $0 + $1.size }
        let topFolders = result.groups.prefix(10)
        let categories = DiskBreakdown.byKind(retained)
        let paths = DiskBreakdown.byParent(retained)
        let cutoff = Date().addingTimeInterval(-90 * 86400)
        let oldFiles = retained.filter { $0.modified.map { $0 < cutoff } == true }
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    metric(diskFormat(amount), "Retained large files to review")
                    metric(diskFormat(oldFiles.reduce(0) { $0 + $1.size }), "Modified over 90 days ago")
                    Spacer()
                    Button("Review all files") { model.drill() }.buttonStyle(.borderedProminent).tint(accent)
                }.padding(16).modifier(BrandPanel(dark: dark))
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Where space is occupied").font(.headline)
                        Text("All scanned files · original folder totals").font(.caption).foregroundColor(.secondary)
                        ForEach(Array(topFolders)) { group in
                            breakdownRow(group.path == result.root ? "Root files" : (group.path == "(Other folders)" ? group.path : URL(fileURLWithPath: group.path).lastPathComponent),
                                         bytes: group.bytes, total: result.bytes,
                                         subtitle: "\(group.files.formatted()) files", color: accent) {
                                if group.path != "(Other folders)" { model.drill(folder: group.path) }
                            }.disabled(group.path == "(Other folders)")
                        }
                        if result.groups.count > 10 { Text("\(result.groups.count - 10) more folders in Files").font(.caption).foregroundColor(.secondary) }
                    }.padding(16).frame(maxWidth: .infinity, alignment: .topLeading).modifier(BrandPanel(dark: dark))
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Large files by type").font(.headline)
                        Text("Retained results only · excludes smaller or skipped files").font(.caption).foregroundColor(.secondary)
                        ForEach(categories) { slice in
                            breakdownRow(slice.name, bytes: slice.bytes, total: amount, subtitle: "\(slice.count) files", color: .teal) { model.drill(category: slice.name) }
                        }
                        if categories.isEmpty { Text("No retained large files.").foregroundColor(.secondary) }
                        Divider()
                        Button { model.drill(age: 90) } label: { Label("Review older large files", systemImage: "calendar") }
                            .buttonStyle(.bordered)
                        Text("Old modification dates do not prove files are unused.").font(.caption).foregroundColor(.secondary)
                    }.padding(16).frame(maxWidth: .infinity, alignment: .topLeading).modifier(BrandPanel(dark: dark))
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Largest concentrations of large files").font(.headline)
                    Text("Grouped by containing folder, using the retained results.").font(.caption).foregroundColor(.secondary)
                    ForEach(Array(paths.prefix(8))) { slice in
                        breakdownRow(URL(fileURLWithPath: slice.name).lastPathComponent, bytes: slice.bytes, total: amount,
                                     subtitle: slice.name, color: accent) { model.drill(folder: slice.name) }
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading).modifier(BrandPanel(dark: dark))
            }.padding(16)
        }
    }
    func breakdownRow(_ name: String, bytes: Int64, total: Int64, subtitle: String, color: Color, action: @escaping () -> Void) -> some View {
        let ratio = min(1, Double(max(0, bytes)) / Double(max(1, total)))
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer()
                    Text(diskFormat(bytes)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                    Text(String(format: "%.1f%%", ratio * 100)).font(.caption).foregroundColor(.secondary).frame(width: 50, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.13))
                        Capsule().fill(color.opacity(0.72)).frame(width: geo.size.width * CGFloat(ratio))
                    }
                }.frame(height: 7)
                Text(subtitle).font(.caption2).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            }.padding(.vertical, 3).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    func sidebar(_ result: DiskSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Folders").font(.headline).padding(.horizontal, 12).padding(.top, 14)
            Button { model.resetFilters() } label: {
                HStack { Label("All files", systemImage: "folder"); Spacer() }
                    .padding(8).background(model.folder == nil ? accent.opacity(0.12) : Color.clear).cornerRadius(7)
            }.buttonStyle(.plain).padding(.horizontal, 6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(result.groups.filter { $0.path != "(Other folders)" }) { group in
                        Button { model.drill(folder: group.path) } label: {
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
                            Toggle(isOn: Binding(get: { model.selection.contains(file.id) }, set: { checked in
                                if checked { model.selection.insert(file.id) } else { model.selection.remove(file.id) }
                            })) { EmptyView() }.toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Select " + file.name)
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
                if !model.selected.isEmpty && !model.canTrash {
                    Text(model.scanning ? "Wait for scan to finish" : "A completed scan is required.").font(.caption2).foregroundColor(.secondary)
                }
            }
            Spacer()
            Button("Show in Finder") { model.reveal() }.disabled(model.selected.isEmpty)
            Button("Check & Move to Trash") { model.trash() }.disabled(!model.canTrash)
                .help(model.canTrash ? "Revalidate the selected files; no full scan required." : "Select files from a completed scan. Protected items can be reviewed in Finder.")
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
                if let reason = DiskReview.policyBlock(file) {
                    Label(reason, systemImage: "lock.shield").foregroundColor(.secondary).font(.caption)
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
