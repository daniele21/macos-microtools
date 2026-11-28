import AppKit
import SwiftUI
import Combine
import Darwin

struct ToolStatus {
    var installed = false
    var running = false
    var login = false
    var version: String?
}

final class ToolManager {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let fm = FileManager.default

    @discardableResult
    func command(_ executable: String, _ args: [String], directory: URL? = nil) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        p.currentDirectoryURL = directory
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        guard p.terminationStatus == 0 else {
            throw HubFailure.message("\(executable) exited \(p.terminationStatus)\n\(output)")
        }
        return output
    }

    private func processPath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let count = buffer.withUnsafeMutableBytes { raw in
            proc_pidpath(pid, raw.baseAddress, UInt32(raw.count))
        }
        return count > 0 ? String(cString: buffer) : nil
    }
    private func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
    func processes() throws -> [Int32: String] {
        let rows = try command("/bin/ps", ["-axo", "uid=,pid="])
        var result: [Int32: String] = [:]
        for row in rows.split(separator: "\n") {
            let fields = row.split(whereSeparator: { $0.isWhitespace })
            guard fields.count == 2, UInt32(fields[0]) == getuid(),
                  let pid = Int32(fields[1]), let path = processPath(pid) else { continue }
            result[pid] = canonical(path)
        }
        return result
    }
    func matches(_ tool: ToolSpec, in processes: [Int32: String]) -> [Int32] {
        let path = canonical(tool.executable(in: tool.installedURL(home: home)).path)
        return processes.filter { $0.value == path }.map(\.key)
    }
    func status(_ tool: ToolSpec, processes: [Int32: String]) -> ToolStatus {
        .init(installed: tool.isInstalled(home: home), running: !matches(tool, in: processes).isEmpty,
              login: fm.fileExists(atPath: tool.agentURL(home: home).path), version: tool.version(home: home))
    }
    func start(_ tool: ToolSpec) throws {
        guard tool.isInstalled(home: home) else { throw HubFailure.message("Install the tool first.") }
        guard try matches(tool, in: processes()).isEmpty else { return }
        let location = tool.installedURL(home: home)
        if tool.bundle != nil {
            try command("/usr/bin/open", ["-g", location.path])
        } else {
            let p = Process()
            p.executableURL = location
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
        }
        for _ in 0..<40 {
            if try !matches(tool, in: processes()).isEmpty { return }
            Thread.sleep(forTimeInterval: 0.15)
        }
        throw HubFailure.message("Launch requested, but the installed process did not appear.")
    }
    func stop(_ tool: ToolSpec) throws {
        let target = canonical(tool.executable(in: tool.installedURL(home: home)).path)
        for pid in try matches(tool, in: processes()) {
            guard let current = processPath(pid), canonical(current) == target else { continue }
            if kill(pid, SIGTERM) != 0 && errno != ESRCH {
                throw HubFailure.message("Could not stop PID \(pid).")
            }
        }
        for _ in 0..<40 {
            if try matches(tool, in: processes()).isEmpty { return }
            Thread.sleep(forTimeInterval: 0.15)
        }
        throw HubFailure.message("The tool is still running; no forced termination was attempted.")
    }

    // Build before stopping anything; stage the artifact beside the destination.
    // Restore the old installation if replacement fails.
    func install(_ tool: ToolSpec, root: URL) throws -> String {
        guard tool.isAvailable(in: root) else { throw HubFailure.message("Select a repository containing this tool.") }
        let output = try command("/usr/bin/make", ["-B", tool.buildTarget], directory: root)
        let source = root.appendingPathComponent(tool.artifact)
        let destination = tool.installedURL(home: home)
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appendingPathComponent(".pulsehub-stage-\(UUID().uuidString)")
        let backup = parent.appendingPathComponent(".pulsehub-backup-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: stage) }
        try command("/usr/bin/ditto", [source.path, stage.path])
        guard fm.isExecutableFile(atPath: tool.executable(in: stage).path) else {
            throw HubFailure.message("Build did not produce an executable artifact.")
        }
        if let identifier = tool.bundle {
            guard let info = NSDictionary(contentsOf: stage.appendingPathComponent("Contents/Info.plist")),
                  info["CFBundleIdentifier"] as? String == identifier else {
                throw HubFailure.message("Unexpected bundle identifier; installation cancelled.")
            }
            try command("/usr/bin/codesign", ["--verify", "--strict", stage.path])
        }
        let wasRunning = try !matches(tool, in: processes()).isEmpty
        if wasRunning { try stop(tool) }
        var backedUp = false
        do {
            if fm.fileExists(atPath: destination.path) {
                try fm.moveItem(at: destination, to: backup)
                backedUp = true
            }
            try fm.moveItem(at: stage, to: destination)
        } catch {
            if backedUp {
                do { try fm.moveItem(at: backup, to: destination) }
                catch { throw HubFailure.message("Replacement and rollback failed. Previous installation: \(backup.path)\n\(error)") }
            }
            if wasRunning { try? start(tool) }
            throw error
        }
        if backedUp { try? fm.removeItem(at: backup) }
        if wasRunning { try start(tool) }
        return output
    }
    func setLogin(_ tool: ToolSpec, enabled: Bool) throws {
        let path = tool.agentURL(home: home)
        let service = "gui/\(getuid())/\(tool.loginLabel)"
        if enabled {
            guard tool.isInstalled(home: home) else { throw HubFailure.message("Install the tool first.") }
            // Existing configurations are preserved, including direct-executable agents.
            if fm.fileExists(atPath: path.path) { return }
            try command("/bin/launchctl", ["enable", service])
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: tool.loginPlist(home: home), format: .xml, options: 0)
            try data.write(to: path, options: .atomic)
            // Do not bootstrap now: login preference is distinct from Start.
        } else {
            if (try? command("/bin/launchctl", ["print", service])) != nil {
                try command("/bin/launchctl", ["bootout", service])
            }
            if fm.fileExists(atPath: path.path) { try fm.removeItem(at: path) }
        }
    }
}

final class HubModel: ObservableObject {
    @Published var root: URL
    @Published var statuses: [String: ToolStatus] = [:]
    @Published var filter = "All tools"
    @Published var busy: String?
    @Published var message = "Select a tool to manage it."
    @Published var log = ""
    @Published var failed = false
    private let manager = ToolManager()
    private let queue = DispatchQueue(label: "pulsehub.operations", qos: .userInitiated)
    private var timer: Timer?
    private var scanning = false
    init() {
        let path = UserDefaults.standard.string(forKey: "repositoryPath")
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects/macos-microtools").path
        root = URL(fileURLWithPath: path)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
    }
    deinit { timer?.invalidate() }
    func chooseRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = root
        panel.message = "Choose your trusted macos-microtools checkout."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard ToolSpec.all.contains(where: { $0.isAvailable(in: url) }) else {
            failed = true; message = "This does not look like a macos-microtools checkout."; return
        }
        root = url
        UserDefaults.standard.set(url.path, forKey: "repositoryPath")
        refresh()
    }
    func refresh() {
        guard busy == nil, !scanning else { return }
        scanning = true
        queue.async {
            let result = Result { try self.snapshot() }
            DispatchQueue.main.async {
                self.scanning = false
                switch result {
                case .success(let states): self.statuses = states
                case .failure(let error): self.failed = true; self.message = error.localizedDescription
                }
            }
        }
    }
    private func snapshot() throws -> [String: ToolStatus] {
        let processes = try manager.processes()
        return Dictionary(uniqueKeysWithValues: ToolSpec.all.map { ($0.id, manager.status($0, processes: processes)) })
    }
    func perform(_ action: String, tool: ToolSpec) {
        guard busy == nil else { return }
        let source = root
        busy = tool.id
        failed = false
        message = "\(action) · \(tool.name)…"
        log = ""
        queue.async {
            let result = Result { () -> String in
                switch action {
                case "Install", "Rebuild": return try self.manager.install(tool, root: source)
                case "Start": try self.manager.start(tool)
                case "Stop": try self.manager.stop(tool)
                case "Restart": try self.manager.stop(tool); try self.manager.start(tool)
                case "Enable login": try self.manager.setLogin(tool, enabled: true)
                case "Disable login": try self.manager.setLogin(tool, enabled: false)
                default: throw HubFailure.message("Unknown action.")
                }
                return ""
            }
            let states = try? self.snapshot()
            DispatchQueue.main.async {
                self.busy = nil
                if let states = states { self.statuses = states }
                switch result {
                case .success(let output):
                    self.message = "\(tool.name) · \(action) completed"
                    if action == "Enable login" { self.message += " (next login)" }
                    self.log = output
                case .failure(let error):
                    self.failed = true; self.message = "\(tool.name) · \(action) failed"
                    self.log = error.localizedDescription
                }
                self.refresh()
            }
        }
    }
    var visible: [ToolSpec] {
        ToolSpec.all.filter { tool in
            let status = statuses[tool.id] ?? ToolStatus()
            switch filter {
            case "Installed": return status.installed
            case "Running": return status.running
            case "Available": return !status.installed && tool.isAvailable(in: root)
            default: return true
            }
        }
    }
}

struct HubView: View {
    @ObservedObject var model: HubModel
    let filters = ["All tools", "Installed", "Running", "Available"]

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 9) {
                    Image(systemName: "square.grid.2x2.fill").font(.title2).foregroundColor(.accentColor)
                    Text("PulseHub").font(.title2.bold())
                }.padding(.bottom, 17)
                Text("LIBRARY").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                ForEach(filters, id: \.self) { filter in
                    Button { model.filter = filter } label: {
                        HStack {
                            Image(systemName: filter == "Running" ? "waveform.path" : filter == "Installed" ? "checkmark.circle" : filter == "Available" ? "arrow.down.circle" : "square.grid.2x2")
                            Text(filter); Spacer()
                        }.padding(9).background(model.filter == filter ? Color.accentColor.opacity(0.17) : Color.clear).cornerRadius(7)
                    }.buttonStyle(.plain)
                }
                Spacer()
                Text("DEVELOPER MODE").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                Text(model.root.path).font(.caption).foregroundColor(.secondary).lineLimit(3).truncationMode(.middle)
                Button("Choose repository…") { model.chooseRoot() }.disabled(model.busy != nil)
                Text("v0.1.0").font(.caption2).foregroundColor(.secondary)
            }.padding(20).frame(width: 210).background(Color(nsColor: .controlBackgroundColor))
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.filter).font(.largeTitle.bold())
                        Text("Manage your independent macOS utilities.").foregroundColor(.secondary)
                    }
                    Spacer()
                    Button { model.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        .disabled(model.busy != nil)
                }
                HStack(spacing: 12) {
                    metric("Installed", model.statuses.values.filter { $0.installed }.count)
                    metric("Running", model.statuses.values.filter { $0.running }.count)
                    metric("At login", model.statuses.values.filter { $0.login }.count)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 14)], spacing: 14) {
                        ForEach(model.visible) { tool in toolCard(tool) }
                    }.padding(1)
                    if model.visible.isEmpty { Text("No tools in this view.").foregroundColor(.secondary).padding(28) }
                }
                Divider()
                HStack {
                    if model.busy != nil { ProgressView().controlSize(.small) }
                    else { Image(systemName: model.failed ? "exclamationmark.triangle" : "info.circle").foregroundColor(model.failed ? .orange : .secondary) }
                    Text(model.message).font(.callout).lineLimit(2)
                    Spacer()
                }
                if !model.log.isEmpty {
                    ScrollView { Text(model.log).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 95)
                }
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.frame(minWidth: 850, minHeight: 610)
    }
    func metric(_ label: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundColor(.secondary)
            Text(String(value)).font(.title.bold()).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(Color(nsColor: .controlBackgroundColor)).cornerRadius(10)
    }
    func toolCard(_ tool: ToolSpec) -> some View {
        let state = model.statuses[tool.id] ?? ToolStatus()
        let available = tool.isAvailable(in: model.root)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Image(systemName: tool.symbol).font(.system(size: 23, weight: .medium))
                    .foregroundColor(.accentColor).frame(width: 43, height: 43)
                    .background(Color.accentColor.opacity(0.12)).cornerRadius(10)
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(state.running ? Color.green : Color.secondary).frame(width: 7, height: 7)
                    Text(state.running ? "Running" : state.installed ? "Stopped" : "Not installed").font(.caption)
                }.foregroundColor(.secondary)
            }
            Text(tool.name).font(.headline)
            Text(tool.detail).font(.caption).foregroundColor(.secondary).lineLimit(2)
            Text(state.version.map { "Version \($0)" } ?? (available ? "Local checkout" : "Source unavailable")).font(.caption2).foregroundColor(.secondary)
            Divider()
            HStack {
                if state.installed {
                    Button(state.running ? "Stop" : "Start") { model.perform(state.running ? "Stop" : "Start", tool: tool) }
                    Button("Rebuild") { model.perform("Rebuild", tool: tool) }.disabled(!available)
                    Menu {
                        Button("Restart") { model.perform("Restart", tool: tool) }
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([tool.installedURL(home: FileManager.default.homeDirectoryForCurrentUser)]) }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                } else {
                    Button("Install") { model.perform("Install", tool: tool) }.disabled(!available)
                }
                Spacer()
            }
            Toggle("Launch at login", isOn: Binding(get: { state.login }, set: { model.perform($0 ? "Enable login" : "Disable login", tool: tool) }))
                .toggleStyle(.switch).controlSize(.small).disabled(!state.installed && !state.login)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.secondary.opacity(0.16)))
            .disabled(model.busy != nil || model.statuses[tool.id] == nil)
    }
}

@main
final class HubApp: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var model: HubModel?
    static func main() {
        let app = NSApplication.shared
        let delegate = HubApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = HubModel()
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "PulseHub"
        window.minSize = NSSize(width: 870, height: 640)
        window.contentViewController = NSHostingController(rootView: HubView(model: model))
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        let menu = NSMenu()
        let item = NSMenuItem()
        menu.addItem(item)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit PulseHub", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = appMenu
        NSApplication.shared.mainMenu = menu
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { model?.busy == nil }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model?.busy != nil { return .terminateCancel }
        return .terminateNow
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { window?.makeKeyAndOrderFront(nil) }
        return true
    }
}
