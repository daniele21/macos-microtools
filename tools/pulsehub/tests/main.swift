import Foundation

let home = URL(fileURLWithPath: "/tmp/Pulse Hub & Test")
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let specs = try ToolSpec.discover(in: root)
precondition(Set(specs.map(\.id)).count == specs.count)
precondition(!specs.contains { $0.id == "pulsehub" })
let meter = specs.first { $0.id == "menumeter" }!
precondition(meter.name == "SystemPulse" && meter.loginLabel == "com.user.menumeter")
precondition(meter.installedURL(home: home).path == "/tmp/Pulse Hub & Test/.local/bin/menumeter")
let port = specs.first { $0.id == "portpulse" }!
precondition(port.executable(in: port.installedURL(home: home)).path.hasSuffix("/PortPulse.app/Contents/MacOS/PortPulse"))
precondition(port.loginLabel == "com.daniele.portpulse")
let runner = specs.first { $0.id == "runnerpulse" }!
precondition(runner.loginLabel != "com.daniele.runnerpulse.observer")
precondition(runner.conflictingSessionURL(home: home)?.lastPathComponent == "com.daniele.runnerpulse.session.plist")
precondition(port.conflictingSessionURL(home: home) == nil)
for (id, name, label, symbol) in [
    ("linkedinpulse", "LinkedInPulse", "com.daniele.linkedinpulse", "person.crop.rectangle"),
    ("whatspulse", "WhatsPulse", "com.daniele.whatspulse", "bubble.left.and.bubble.right"),
    ("thermalpulse", "ThermalPulse", "com.daniele.thermalpulse", "thermometer.medium"),
    ("powerpulse", "PowerPulse", "com.daniele.powerpulse", "bolt")
] {
    guard let tool = specs.first(where: { $0.id == id }) else {
        fatalError("Missing social tool in main catalog: \(id)")
    }
    precondition(tool.name == name && tool.bundle == label && tool.loginLabel == label)
    precondition(tool.buildTarget == "build-\(id)")
    precondition(tool.artifact == "bin/\(name).app")
    precondition(tool.installedURL(home: home).path == home.path + "/.local/opt/\(name).app")
    precondition(tool.symbol == symbol && tool.detail != "macOS utility")
}
for tool in specs {
    let data = try PropertyListSerialization.data(fromPropertyList: tool.loginPlist(home: home), format: .xml, options: 0)
    let decoded = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
    precondition(decoded["RunAtLoad"] as? Bool == true)
    precondition(decoded["KeepAlive"] as? Bool == false)
    precondition(decoded["ProgramArguments"] as? [String] == [tool.executable(in: tool.installedURL(home: home)).path])
    precondition(tool.migratedLoginPlist(decoded, home: home) == nil)
    if tool.bundle != nil {
        var legacy = decoded
        legacy["ProgramArguments"] = ["/usr/bin/open", "-g", "-a", tool.installedURL(home: home).path]
        legacy["StandardOutPath"] = "/tmp/pulse-test.log"
        let migrated = tool.migratedLoginPlist(legacy, home: home)!
        precondition(migrated["ProgramArguments"] as? [String] == decoded["ProgramArguments"] as? [String])
        precondition(migrated["StandardOutPath"] as? String == "/tmp/pulse-test.log")
        legacy["KeepAlive"] = true
        precondition(tool.migratedLoginPlist(legacy, home: home) == nil)
        legacy["KeepAlive"] = false
        legacy["ProgramArguments"] = ["/usr/bin/open", "-g", "-a", "/Applications/Other.app"]
        precondition(tool.migratedLoginPlist(legacy, home: home) == nil)
    }
}
let receipt = InstallReceipt(fingerprint: "old", executableStamp: "file")
precondition(InstallReceipt.status(installed: true, receipt: receipt, stamp: "file", fingerprint: "old") == .current)
precondition(InstallReceipt.status(installed: true, receipt: receipt, stamp: "file", fingerprint: "new") == .available)
precondition(InstallReceipt.status(installed: true, receipt: receipt, stamp: "external", fingerprint: "new") == .untracked)
precondition(InstallReceipt.status(installed: false, receipt: receipt, stamp: "file", fingerprint: "new") == .notInstalled)

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pulsehub-test-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: tmp) }
let remote = tmp.appendingPathComponent("remote")
let cache = tmp.appendingPathComponent("cache/main-source")
try FileManager.default.createDirectory(at: remote.appendingPathComponent("tools"), withIntermediateDirectories: true)
func git(_ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    let out = String(decoding: data, as: UTF8.self)
    if p.terminationStatus != 0 { throw HubFailure.message(out) }
    return out
}
func remoteGit(_ args: [String]) throws { _ = try git(["-C", remote.path] + args) }
try remoteGit(["init", "-b", "main"])
try remoteGit(["config", "user.email", "test@example.invalid"])
try remoteGit(["config", "user.name", "Test"])
func add(_ id: String, _ name: String) throws {
    let dir = remote.appendingPathComponent("tools/\(id)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let plist: [String: Any] = ["CFBundleIdentifier": "com.test.\(id)", "CFBundleExecutable": name, "CFBundlePackageType": "APPL"]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: dir.appendingPathComponent("Info.plist"))
}
try add("newpulse", "NewPulse")
try "build-newpulse:\n\t@true\n".write(to: remote.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)
try remoteGit(["add", "."]); try remoteGit(["commit", "-m", "first"])
let source = MainSource(root: cache, remote: remote.path, run: git)
let first = try source.sync()
precondition(first.tools.map(\.id) == ["newpulse"])
try remoteGit(["switch", "-c", "feature"])
try add("otherpulse", "OtherPulse")
try "build-newpulse:\n\t@true\nbuild-otherpulse:\n\t@true\n".write(to: remote.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)
try remoteGit(["add", "."]); try remoteGit(["commit", "-m", "feature"])
let beforeMerge = try source.sync()
precondition(beforeMerge.commit == first.commit && beforeMerge.tools.count == 1)
try remoteGit(["switch", "main"]); try remoteGit(["merge", "--ff-only", "feature"])
let second = try source.sync()
precondition(second.tools.count == 2 && second.fingerprints["newpulse"] != first.fingerprints["newpulse"])
precondition(second.commit != first.commit)
let cached = try source.cached()
precondition(cached.commit == second.commit)
print("PulseHub dynamic catalog, main-only sync, cache and update tracking tests passed.")
