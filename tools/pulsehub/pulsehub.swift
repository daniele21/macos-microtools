import AppKit
import SwiftUI
import Combine
import Darwin

struct ToolStatus {
    var installed = false
    var running = false
    var login = false
    var version: String?
    var update: UpdateState = .untracked
}

final class ToolManager {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let fm = FileManager.default

    @discardableResult
    func command(_ executable: String, _ args: [String], directory: URL? = nil, input: Data? = nil) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        p.currentDirectoryURL = directory
        if executable == "/usr/bin/git" {
            var env = ProcessInfo.processInfo.environment
            env["GIT_TERMINAL_PROMPT"] = "0"
            env["GIT_ASKPASS"] = "/usr/bin/false"
            p.environment = env
        }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let inputPipe = input == nil ? nil : Pipe()
        p.standardInput = inputPipe.map { $0 as Any } ?? FileHandle.nullDevice
        // Tiny, validated input only; close before launching so even sudo
        // failure cannot cause a write to a pipe without readers.
        if let input = input, let inputPipe = inputPipe {
            inputPipe.fileHandleForWriting.write(input)
            inputPipe.fileHandleForWriting.closeFile()
        }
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
    @Published var ledPolicy: String?
    @Published var ledSchedule: String?
    // Combine-backed editor state, compatible with CLT-only Swift (no SwiftUI macros).
    @Published var ledStart = "22:00"
    @Published var ledEnd = "07:00"
    private func receiveLEDSchedule(_ raw: String?) {
        let previous = ledSchedule
        guard raw != previous else { return }
        let draftMatchesPrevious = previous == "\(ledStart) \(ledEnd)"
        ledSchedule = raw
        // Initialize on first load, or follow external edits only when the draft is clean.
        guard previous == nil || draftMatchesPrevious,
              let fields = raw?.split(separator: " "), fields.count == 2 else { return }
        ledStart = String(fields[0]); ledEnd = String(fields[1])
    }
    private func readLEDSchedule() -> String? {
        guard FileManager.default.isExecutableFile(atPath: Self.ledHelper),
              let raw = try? manager.command(Self.ledHelper, ["led-schedule-info"]) else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = value.split(separator: " ").map(String.init)
        guard fields.count == 2, Self.validLEDTime(fields[0]), Self.validLEDTime(fields[1]), fields[0] != fields[1] else { return nil }
        return value
    }
    static func validLEDTime(_ text: String) -> Bool {
        let b = Array(text.utf8)
        guard b.count == 5, b[2] == 58, [b[0], b[1], b[3], b[4]].allSatisfy({ (48...57).contains($0) }) else { return false }
        return Int(b[0]-48)*10 + Int(b[1]-48) < 24 && Int(b[3]-48)*10 + Int(b[4]-48) < 60
    }
    func saveLEDSchedule(start: String, end: String) {
        guard busy == nil, ledSchedule != nil, Self.validLEDTime(start), Self.validLEDTime(end), start != end else { return }
        busy = "ledpulse"; failed = false; log = ""; message = "LEDPulse · Saving schedule…"
        queue.async {
            let result = Result {
                try self.manager.command("/usr/bin/sudo", ["-n", Self.ledHelper, "led-schedule"],
                                         input: Data("\(start) \(end)\n".utf8))
            }
            let schedule = self.readLEDSchedule()
            DispatchQueue.main.async {
                self.busy = nil; self.receiveLEDSchedule(schedule)
                switch result {
                case .success(let output): self.message = "LEDPulse · schedule saved"; self.log = output
                case .failure(let error): self.failed = true; self.message = "LEDPulse · schedule failed"; self.log = error.localizedDescription
                }
                self.refresh()
            }
        }
    }
    static let ledHelper = "/Library/PrivilegedHelperTools/com.daniele.ledpulse"
    private static func readLEDPolicy() -> String? {
        guard FileManager.default.isExecutableFile(atPath: ledHelper),
              let raw = try? String(contentsOfFile: "/private/var/db/com.daniele.ledpulse/mode", encoding: .utf8) else { return nil }
        let mode = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["auto", "on", "off", "night"].contains(mode) ? mode : nil
    }
    func setLEDMode(_ mode: String) {
        guard busy == nil, ledPolicy != nil, ["auto", "on", "off", "night"].contains(mode) else { return }
        busy = "ledpulse"; failed = false; log = ""; message = "LEDPulse · \(mode)…"
        queue.async {
            let result = Result { try self.manager.command("/usr/bin/sudo", ["-n", Self.ledHelper, "led-set", mode]) }
            let policy = Self.readLEDPolicy()
            DispatchQueue.main.async {
                self.busy = nil; self.ledPolicy = policy
                switch result {
                case .success(let output):
                    self.message = "LEDPulse · policy updated"; self.log = output
                case .failure(let error):
                    self.failed = true; self.message = "LEDPulse · change failed"; self.log = error.localizedDescription
                }
                self.refresh()
            }
        }
    }
    @Published var catalog: [ToolSpec] = []
    @Published var revision = ""
    @Published var syncStatus = "Not synchronized"
    @Published var filter = "All tools"
    @Published var busy: String?
    @Published var message = "Synchronizing main…"
    @Published var log = ""
    @Published var failed = false
    private let manager: ToolManager
    private let source: MainSource
    private let queue = DispatchQueue(label: "pulsehub.operations", qos: .userInitiated)
    private var timer: Timer?
    private var syncTimer: Timer?
    private var scanning = false
    private var fingerprints: [String: String] = [:]

    init() {
        let manager = ToolManager()
        self.manager = manager
        let root = manager.home.appendingPathComponent("Library/Application Support/PulseHub/main-source", isDirectory: true)
        self.root = root
        self.source = MainSource(root: root) { args in
            try manager.command("/usr/bin/git", ["-c", "http.lowSpeedLimit=1", "-c", "http.lowSpeedTime=20"] + args)
        }
        sync()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
        syncTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.sync() }
    }
    deinit { timer?.invalidate(); syncTimer?.invalidate() }

    func sync() {
        guard busy == nil else { return }
        busy = "catalog"
        syncStatus = "Checking origin/main…"
        queue.async {
            var warning: String?
            let result = Result { () -> CatalogSnapshot in
                do { return try self.source.sync() }
                catch {
                    warning = error.localizedDescription
                    return try self.source.cached()
                }
            }
            DispatchQueue.main.async {
                self.busy = nil
                switch result {
                case .success(let snapshot):
                    self.catalog = snapshot.tools
                    self.fingerprints = snapshot.fingerprints
                    self.revision = String(snapshot.commit.prefix(8))
                    self.syncStatus = warning == nil ? "main · \(self.revision)" : "Cached main · \(self.revision)"
                    self.failed = warning != nil
                    self.message = warning == nil ? "Catalog synchronized with main." : "Offline or sync failed; using last verified main."
                    self.log = warning ?? ""
                case .failure(let error):
                    self.syncStatus = "Sync failed"
                    self.failed = true
                    self.message = "Could not synchronize main."
                    self.log = warning ?? error.localizedDescription
                    // Do not allow building from an unverified checkout.
                    self.catalog = []
                    self.fingerprints = [:]
                    self.statuses = [:]
                }
                self.refresh()
            }
        }
    }
    func refresh() {
        guard busy == nil, !scanning else { return }
        scanning = true
        let tools = catalog, revisions = fingerprints
        queue.async {
            let result = Result { try self.snapshot(tools, revisions: revisions) }
            let policy = Self.readLEDPolicy()
            let schedule = policy == nil ? nil : self.readLEDSchedule()
            DispatchQueue.main.async {
                self.scanning = false
                guard self.busy == nil else { return }
                self.ledPolicy = policy
                self.receiveLEDSchedule(schedule)
                switch result {
                case .success(let states): self.statuses = states
                case .failure(let error): self.failed = true; self.message = error.localizedDescription
                }
            }
        }
    }
    private func receipt(_ tool: ToolSpec) -> InstallReceipt? {
        guard let data = UserDefaults.standard.data(forKey: "receipt.\(tool.id)") else { return nil }
        return try? JSONDecoder().decode(InstallReceipt.self, from: data)
    }
    private func snapshot(_ tools: [ToolSpec], revisions: [String: String]) throws -> [String: ToolStatus] {
        let processes = try manager.processes()
        return Dictionary(uniqueKeysWithValues: tools.map { tool in
            var state = manager.status(tool, processes: processes)
            let stamp = InstallReceipt.stamp(tool.executable(in: tool.installedURL(home: manager.home)))
            state.update = InstallReceipt.status(installed: state.installed, receipt: receipt(tool), stamp: stamp, fingerprint: revisions[tool.id])
            return (tool.id, state)
        })
    }
    func perform(_ action: String, tool: ToolSpec) {
        guard busy == nil else { return }
        let tools = catalog, revisions = fingerprints
        busy = tool.id
        failed = false
        message = "\(action) · \(tool.name)…"
        log = ""
        queue.async {
            let result = Result { () -> String in
                switch action {
                case "Install", "Rebuild", "Update":
                    let checked = try self.source.cached()
                    guard let fingerprint = revisions[tool.id], checked.fingerprints[tool.id] == fingerprint else {
                        throw HubFailure.message("Source changed; synchronize main again.")
                    }
                    let output = try self.manager.install(tool, root: self.root)
                    if let stamp = InstallReceipt.stamp(tool.executable(in: tool.installedURL(home: self.manager.home))) {
                        let receipt = InstallReceipt(fingerprint: fingerprint, executableStamp: stamp)
                        UserDefaults.standard.set(try JSONEncoder().encode(receipt), forKey: "receipt.\(tool.id)")
                    }
                    return output
                case "Start": try self.manager.start(tool)
                case "Stop": try self.manager.stop(tool)
                case "Restart": try self.manager.stop(tool); try self.manager.start(tool)
                case "Enable login": try self.manager.setLogin(tool, enabled: true)
                case "Disable login": try self.manager.setLogin(tool, enabled: false)
                default: throw HubFailure.message("Unknown action.")
                }
                return ""
            }
            let states = try? self.snapshot(tools, revisions: revisions)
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
        catalog.filter { tool in
            let status = statuses[tool.id] ?? ToolStatus()
            switch filter {
            case "Installed": return status.installed
            case "Running": return status.running
            case "Available": return !status.installed
            case "Updates": return status.update == .available
            default: return true
            }
        }
    }
}

struct HubView: View {
    @ObservedObject var model: HubModel
    @Environment(\.colorScheme) var scheme
    var dark: Bool { scheme == .dark }
    let filters = ["All tools", "Installed", "Running", "Available", "Updates"]

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 18) {
                header
                HStack(spacing: 12) {
                    metric("Installed", "checkmark.circle", model.statuses.values.filter { $0.installed }.count, PulseBrand.action(dark))
                    metric("Running", "waveform.path", model.statuses.values.filter { $0.running }.count, PulseBrand.running(dark))
                    metric("At login", "power", model.statuses.values.filter { $0.login }.count, PulseBrand.module("portpulse", dark: dark))
                    metric("Updates", "arrow.down.circle", model.statuses.values.filter { $0.update == .available }.count, PulseBrand.action(dark))
                }
                HStack {
                    Text("TOOL LIBRARY").font(.system(size: 11, weight: .semibold)).tracking(1.2).foregroundColor(.secondary)
                    Spacer()
                    Text("\(model.visible.count + (showLEDCard ? 1 : 0)) tools").font(.caption).foregroundColor(.secondary)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 265), spacing: 14)], spacing: 14) {
                        ForEach(model.visible) { tool in toolCard(tool) }
                        if showLEDCard { ledCard }
                    }.padding(1)
                    if model.visible.isEmpty && !showLEDCard {
                        VStack(spacing: 10) {
                            Image(systemName: "square.grid.2x2").font(.title2)
                            Text("No tools in this view.").font(.callout)
                        }.foregroundColor(.secondary).frame(maxWidth: .infinity).padding(40)
                    }
                }
                footer
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(PulseBrand.canvas(dark))
        }.frame(minWidth: 850, minHeight: 610)
            .tint(PulseBrand.action(dark))
            .accentColor(PulseBrand.action(dark))
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                BrandMark().frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text("PulseHub").font(.system(size: 22, weight: .bold)).foregroundColor(PulseBrand.ink(dark))
                    Text("Your tools, under control.").font(.system(size: 10)).foregroundColor(.secondary)
                }
            }.padding(.bottom, 14)
            Text("LIBRARY").font(.system(size: 11, weight: .semibold)).tracking(1.2).foregroundColor(.secondary)
            VStack(spacing: 4) {
                ForEach(filters, id: \.self) { filter in
                    Button { model.filter = filter } label: {
                        HStack(spacing: 10) {
                            Image(systemName: filter == "Running" ? "waveform.path" : filter == "Installed" ? "checkmark.circle" : filter == "Available" ? "arrow.down.circle" : "square.grid.2x2")
                                .frame(width: 18)
                            Text(filter); Spacer()
                        }.font(.system(size: 13, weight: model.filter == filter ? .semibold : .regular))
                            .foregroundColor(model.filter == filter ? PulseBrand.action(dark) : PulseBrand.ink(dark))
                            .padding(10).background(model.filter == filter ? PulseBrand.blue.opacity(dark ? 0.18 : 0.10) : Color.clear)
                            .cornerRadius(8).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                Label("SOURCE · MAIN", systemImage: "arrow.triangle.branch").font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                Text(model.syncStatus).font(.caption).foregroundColor(.secondary).lineLimit(2)
                Button("Sync main now") { model.sync() }.disabled(model.busy != nil)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).modifier(BrandPanel(dark: dark))
            HStack {
                Label("Local control", systemImage: "laptopcomputer").font(.caption2).foregroundColor(.secondary)
                Spacer()
                Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0")
                    .font(.caption2.monospacedDigit()).foregroundColor(.secondary)
            }
        }.padding(18).frame(width: 228).background(PulseBrand.sidebar(dark))
    }

    var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.filter).font(.system(size: 30, weight: .bold)).foregroundColor(PulseBrand.ink(dark))
                Text("A modular control center for macOS.").font(.system(size: 13)).foregroundColor(.secondary)
            }
            Spacer()
            Button { model.sync() } label: { Label("Sync main", systemImage: "arrow.clockwise") }
                .disabled(model.busy != nil)
        }
    }

    var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                if model.busy != nil { ProgressView().controlSize(.small) }
                else { Image(systemName: model.failed ? "exclamationmark.triangle" : "info.circle").foregroundColor(model.failed ? .orange : PulseBrand.action(dark)) }
                Text(model.message).font(.callout).lineLimit(2)
                Spacer()
            }
            if !model.log.isEmpty {
                ScrollView {
                    Text(model.log).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 95)
            }
        }.padding(12).modifier(BrandPanel(dark: dark))
    }

    func metric(_ label: String, _ symbol: String, _ value: Int, _ color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 19, weight: .medium)).foregroundColor(color)
                .frame(width: 40, height: 40).background(color.opacity(0.10)).cornerRadius(11)
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.caption).foregroundColor(.secondary)
                Text(String(value)).font(.system(size: 25, weight: .semibold)).monospacedDigit().foregroundColor(PulseBrand.ink(dark))
            }
            Spacer(minLength: 0)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).modifier(BrandPanel(dark: dark))
    }

    var showLEDCard: Bool {
        // Do not advertise unavailable branch-only tools in the main catalog.
        if model.ledPolicy == nil && !FileManager.default.fileExists(atPath: model.root.appendingPathComponent("tools/ledpulse/Makefile").path) { return false }
        switch model.filter {
        case "All tools": return true
        case "Installed": return model.ledPolicy != nil
        case "Available": return model.ledPolicy == nil
        default: return false
        }
    }
    var ledCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "lightbulb").font(.system(size: 23, weight: .medium))
                    .foregroundColor(.orange).frame(width: 46, height: 46)
                    .background(Color.orange.opacity(0.12)).cornerRadius(12)
                Spacer()
                Text(model.ledPolicy == nil ? "Setup required" : "Policy installed")
                    .font(.caption).foregroundColor(.secondary)
            }
            Text("LEDPulse").font(.system(size: 16, weight: .semibold)).foregroundColor(PulseBrand.ink(dark))
            Text("Mac mini front status light").font(.system(size: 12)).foregroundColor(.secondary)
            Divider()
            if let mode = model.ledPolicy {
                Text("Configured mode: \(mode == "night" ? "Schedule" : mode.capitalized)").font(.caption).foregroundColor(.secondary)
                HStack(spacing: 5) {
                    ForEach(["auto", "on", "off", "night"], id: \.self) { value in
                        Button(value == "night" ? "Schedule" : value.capitalized) { model.setLEDMode(value) }
                            .buttonStyle(.bordered).disabled(model.busy != nil || mode == value)
                    }
                }
                if let saved = model.ledSchedule {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Off at").font(.caption2).foregroundColor(.secondary)
                            TextField("HH:mm", text: $model.ledStart).textFieldStyle(.roundedBorder).disabled(model.busy != nil)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Restore at").font(.caption2).foregroundColor(.secondary)
                            TextField("HH:mm", text: $model.ledEnd).textFieldStyle(.roundedBorder).disabled(model.busy != nil)
                        }
                        Button("Save") { model.saveLEDSchedule(start: model.ledStart, end: model.ledEnd) }
                            .buttonStyle(.bordered)
                            .disabled(model.busy != nil || !HubModel.validLEDTime(model.ledStart) ||
                                      !HubModel.validLEDTime(model.ledEnd) || model.ledStart == model.ledEnd ||
                                      saved == "\(model.ledStart) \(model.ledEnd)")
                    }
                    Text("Daily · local time · enable Schedule to apply").font(.caption2).foregroundColor(.secondary)
                } else {
                    Text("Fixed 22:00–07:00 · update LEDPulse helper to edit hours.")
                        .font(.caption2).foregroundColor(.secondary)
                }
            } else {
                Text("Run once in the trusted LEDPulse checkout:").font(.caption).foregroundColor(.secondary)
                Text("make -C tools/ledpulse install-helper").font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                Button("Copy setup command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("make -C tools/ledpulse install-helper", forType: .string)
                }.buttonStyle(.bordered)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).modifier(BrandPanel(dark: dark))
    }

    func toolCard(_ tool: ToolSpec) -> some View {
        let state = model.statuses[tool.id] ?? ToolStatus()
        let known = model.statuses[tool.id] != nil
        let available = tool.isAvailable(in: model.root)
        let accent = PulseBrand.module(tool.id, dark: dark)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Image(systemName: tool.symbol).font(.system(size: 23, weight: .medium))
                    .foregroundColor(accent).frame(width: 46, height: 46)
                    .background(accent.opacity(0.12)).cornerRadius(12)
                Spacer()
                HStack(spacing: 6) {
                    Circle().fill(state.running ? PulseBrand.running(dark) : Color.secondary).frame(width: 7, height: 7)
                    Text(!known ? "Checking…" : state.running ? "Running" : state.installed ? "Stopped" : "Not installed").font(.system(size: 11, weight: .medium))
                }.foregroundColor(state.running ? PulseBrand.running(dark) : .secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(tool.name).font(.system(size: 16, weight: .semibold)).foregroundColor(PulseBrand.ink(dark))
                Text(tool.detail).font(.system(size: 12)).foregroundColor(.secondary).lineLimit(2)
                Text(state.version.map { "Version \($0)" } ?? (available ? "main" : "Source unavailable")).font(.caption2).foregroundColor(.secondary)
                if state.installed {
                    Text(state.update == .available ? "Update available" : state.update == .current ? "Up to date" : "Untracked · rebuild to track")
                        .font(.caption2).foregroundColor(state.update == .available ? PulseBrand.action(dark) : .secondary)
                }
            }
            Divider()
            HStack(spacing: 8) {
                if state.installed {
                    Button { model.perform(state.running ? "Stop" : "Start", tool: tool) } label: {
                        Label(state.running ? "Stop" : "Start", systemImage: state.running ? "stop.fill" : "play.fill")
                    }.buttonStyle(.borderedProminent).tint(state.running ? Color.secondary : PulseBrand.action(dark))
                    Button(state.update == .available ? "Update" : "Rebuild") { model.perform(state.update == .available ? "Update" : "Rebuild", tool: tool) }.disabled(!available)
                    Menu {
                        Button("Restart") { model.perform("Restart", tool: tool) }
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([tool.installedURL(home: FileManager.default.homeDirectoryForCurrentUser)]) }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                } else {
                    Button { model.perform("Install", tool: tool) } label: {
                        Label("Install", systemImage: "arrow.down.circle")
                    }.buttonStyle(.borderedProminent).disabled(!available)
                }
                Spacer(minLength: 0)
            }
            Toggle("Launch at login", isOn: Binding(get: { state.login }, set: { model.perform($0 ? "Enable login" : "Disable login", tool: tool) }))
                .toggleStyle(.switch).controlSize(.small).disabled(!state.installed && !state.login)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .modifier(BrandPanel(dark: dark))
            .disabled(model.busy != nil || !known)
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
