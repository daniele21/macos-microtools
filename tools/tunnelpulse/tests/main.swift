import Foundation

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}
// The Python fixture exercises the real HTTP transport with ephemeral loopback
// endpoints. No project, tunnel profile or live application is touched.
if CommandLine.arguments.count == 5 && CommandLine.arguments[1] == "--service-probe" {
    var config = LocalServiceConfig.suggested(profile: "fixture")
    config.endpoint = CommandLine.arguments[2]
    config.marker = CommandLine.arguments[3]
    let semaphore = DispatchSemaphore(value: 0)
    var actual: LocalServiceReply?
    LocalServiceProbe().get(config) { reply in actual = reply; semaphore.signal() }
    check(semaphore.wait(timeout: .now() + 6) == .success, "bounded service probe")
    check(actual?.rawValue == CommandLine.arguments[4], "unexpected readiness result: " + (actual?.rawValue ?? "none"))
    exit(0)
}

let now = ISO8601DateFormatter().date(from: "2026-12-21T12:00:00Z")!
func snapshot(ready: Bool = true, live: Bool = true, status: String = "ok",
              state: String = "polling", stamp: String? = "2026-12-21T11:59:55Z",
              failures: Int = 0, version: Int = 1) -> Data {
    var details: [String: Any] = ["consecutive_failures": failures]
    details["last_success"] = stamp
    return try! JSONSerialization.data(withJSONObject: [
        "schema_version": version, "live": live, "ready": ready,
        "components": ["control-plane": ["status": status, "state": state, "details": details]]
    ])
}
check(TunnelHealth.assess(snapshot(), now: now) == .connected, "fresh authenticated poll")
check(TunnelHealth.assess(snapshot(state: "backpressured"), now: now) == .connected, "queue pressure is not outage")
check(TunnelHealth.assess(snapshot(ready: false), now: now) == .degraded, "readiness gate")
check(TunnelHealth.assess(snapshot(live: false), now: now) == .degraded, "liveness")
check(TunnelHealth.assess(snapshot(status: "degraded"), now: now) == .degraded, "poll failure")
check(TunnelHealth.assess(snapshot(stamp: nil), now: now) == .degraded, "no observed successful poll")
check(TunnelHealth.assess(snapshot(stamp: "2026-12-21T11:57:00Z"), now: now) == .degraded, "stale successful poll")
check(TunnelHealth.assess(snapshot(stamp: "2026-12-21T12:01:00Z"), now: now) == .degraded, "invalid future poll")
check(TunnelHealth.assess(snapshot(failures: 1), now: now) == .degraded, "consecutive failure")
check(TunnelHealth.assess(snapshot(version: 2), now: now) == .degraded, "unknown schema")
check(TunnelHealth.assess(Data(repeating: 0, count: 65537)) == .degraded, "bounded snapshot")
check(TunnelHealth.localBase("http://127.0.0.1:2345\n") != nil, "valid generated local URL")
for bad in ["http://localhost:80", "http://127.0.0.1:0", "https://127.0.0.1:8080",
            "http://127.0.0.1:8080/path", "http://127.0.0.1:8080?x=1",
            "http://127.0.0.1:8080@evil.example", "http://evil.example:8080", "file:///tmp/x"] {
    check(TunnelHealth.localBase(bad) == nil, "reject nonlocal or malformed URL")
}
let config = TunnelConfig(binary: "/bin/echo", profile: "pausio-dev")
check(config.valid, "valid config")
for name in ["--option", "../profile", "x\ny", "x\n", "", "a b", "a" + String(repeating: "b", count: 64)] {
    check(!TunnelConfig(binary: "/bin/echo", profile: name).valid, "invalid profile name")
}
let legacyHelp = """
  --profile string
  --health.listen-addr string
  --health.url-file string
  --health.show-details
  --allow-remote-ui
  --open-web-ui
"""
let legacyFlags = TunnelConfig.runFlags(in: legacyHelp)
let modernFlags = TunnelConfig.runFlags(in: legacyHelp + "\n  --admin-ui.enabled\n  --admin-ui.base-path string")
let args = config.arguments(healthPath: "/tmp/space path/health.url", supported: modernFlags)!
let legacyArgs = config.arguments(healthPath: "/tmp/old-health.url", supported: legacyFlags)!
check(!legacyArgs.contains("--admin-ui.enabled=true"), "0.0.20 omits unsupported enable flag")
check(!legacyArgs.contains("--admin-ui.base-path="), "legacy omits unsupported base path")
check(args.contains("--admin-ui.enabled=true"), "modern enables admin UI")
check(args.contains("--admin-ui.base-path="), "modern resets base path")
check(legacyArgs.contains("--allow-remote-ui=false"), "legacy forces local dashboard")
check(config.arguments(healthPath: "/tmp/x", supported: ["--profile"]) == nil, "missing required health flags: fail closed")
check(args.contains("/tmp/space path/health.url"), "path kept as one argument")
check(args.contains("127.0.0.1:0"), "force loopback")
check(args.contains("--allow-remote-ui=false") && args.contains("--open-web-ui=false"), "local dashboard only")
check(config.environment(key: "fake")["CONTROL_PLANE_API_KEY"] == "fake", "runtime credential")
check(config.environment(key: "fake")["OPENAI_ADMIN_KEY"] == nil, "no admin credential")
check(!args.contains("fake"), "key absent from arguments")
print("Tunnel health, URL, argument and environment contract tests passed.")



// Optional per-profile local launch and state machine.
let preset = LocalServiceConfig.suggested(profile: "pausio", home: "/Users/example")
check(!preset.enabled && preset.executable == "/Users/example/Projects/pausio/.venv/bin/pausio", "Pausio opt-in preset")
check(preset.arguments == ["studio", "--port", "8765", "--no-open"], "Pausio port matches existing profile")
check(!LocalServiceConfig.suggested(profile: "other").enabled, "generic default off")
var service = LocalServiceConfig(enabled: true, executable: "/usr/bin/true", arguments: [],
                                 directory: "/tmp", endpoint: "http://127.0.0.1:8765/", marker: "ready")
check(service.valid, "generic local configuration")
for bad in ["https://127.0.0.1:80/", "http://localhost:80/", "http://127.0.0.1/", "http://127.0.0.1:0/",
            "http://127.0.0.1:80@evil.example/", "http://evil.example:80/", "http://127.0.0.1:80/?token=x",
            "http://127.0.0.1:80/#remote", "file:///tmp/x"] {
    var invalid = service; invalid.endpoint = bad
    check(invalid.readinessURL == nil, "reject nonlocal/unsafe service endpoint")
}
var invalid = service; invalid.executable = "/tmp"
check(!invalid.valid, "directory cannot be a service executable")
invalid = service; invalid.marker = ""
check(!invalid.valid, "require service identity")
let suite = "TunnelPulse.fixture." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
service.save(profile: "fixture", defaults: defaults)
check(LocalServiceConfig.load(profile: "fixture", defaults: defaults) == service, "profile persistence")
check(!LocalServiceConfig.load(profile: "other", defaults: defaults).enabled, "profiles isolated")
// Tunnel and service are decoupled: older saved settings never couple them.
let legacyService = #"{"enabled":true,"executable":"/usr/bin/true","arguments":[],"directory":"/tmp","endpoint":"http://127.0.0.1:8765/","marker":"ready"}"#
defaults.set(Data(legacyService.utf8), forKey: "localService.legacy")
let migrated = LocalServiceConfig.load(profile: "legacy", defaults: defaults)
check(migrated.enabled && !migrated.startsWithTunnel, "legacy enabled service does not block tunnel-only connect")
check(!preset.startsWithTunnel && !service.startsWithTunnel, "tunnel-only by default")
var coupled = service; coupled.startWithTunnel = true
check(coupled.startsWithTunnel, "explicit opt-in couples service before tunnel")
coupled.save(profile: "coupled", defaults: defaults)
check(LocalServiceConfig.load(profile: "coupled", defaults: defaults).startsWithTunnel, "coupling persisted per profile")
coupled.enabled = false
check(!coupled.startsWithTunnel, "disabled service never gates the tunnel")
setenv("CONTROL_PLANE_API_KEY", "fixture", 1)
setenv("OPENAI_API_KEY", "fixture", 1)
check(LocalServiceConfig.environment()["CONTROL_PLANE_API_KEY"] == nil &&
      LocalServiceConfig.environment()["OPENAI_API_KEY"] == nil, "no tunnel or API credentials to service")

func gateCase(_ replies: [LocalServiceReply], enabled: Bool = true, launchOK: Bool = true,
              cancel: Bool = false, forceTimeout: Bool = false,
              expected: LocalServicePhase?, expectedLaunches: Int) {
    var source = service; source.enabled = enabled
    var pending = replies
    var next: [() -> Void] = []
    var launches = 0
    var final: LocalServicePhase?
    let initialTime = Date()
    var clock = initialTime
    let gate = LocalServiceGate(probe: { _, done in
        check(!pending.isEmpty, "unexpected retry")
        done(pending.removeFirst())
    }, launch: { _ in launches += 1; return launchOK },
       schedule: { next.append($0) }, now: { clock })
    gate.prepare(source, progress: { _ in }, completion: { final = $0 })
    if cancel { gate.cancel() }
    if forceTimeout { clock = initialTime.addingTimeInterval(31) }
    while !next.isEmpty { next.removeFirst()() }
    check(final == expected && launches == expectedLaunches, "gate result/launch count")
}
gateCase([], enabled: false, expected: .disabled, expectedLaunches: 0)
gateCase([.ready], expected: .ready, expectedLaunches: 0)
gateCase([.unexpected], expected: .conflict, expectedLaunches: 0)
gateCase([.unknown], forceTimeout: true, expected: .timeout, expectedLaunches: 0)
gateCase([.unavailable, .unavailable, .ready], expected: .ready, expectedLaunches: 1)
gateCase([.unavailable], launchOK: false, expected: .launchFailed, expectedLaunches: 1)
gateCase([.unavailable], forceTimeout: true, expected: .timeout, expectedLaunches: 1)
gateCase([.unavailable], cancel: true, expected: nil, expectedLaunches: 1)
var deferred: ((LocalServiceReply) -> Void)?
var lateLaunch = false
let cancelledGate = LocalServiceGate(probe: { _, done in deferred = done },
                                     launch: { _ in lateLaunch = true; return true })
cancelledGate.prepare(service, progress: { _ in }, completion: { _ in fatalError("cancelled callback") })
cancelledGate.cancel()
deferred?(.unavailable)
check(!lateLaunch, "cancel before async probe completes")

// Real Process launch, no network/credentials and no live service shutdown.
let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("tunnel-service-fixture-" + UUID().uuidString)
try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: temp) }
let script = temp.appendingPathComponent("fixture.sh")
try """
if ! test -z "$CONTROL_PLANE_API_KEY" || ! test -z "$OPENAI_API_KEY"; then
  printf credential > "$1/failure"; exit 9
fi
# Darwin can spell the same temp directory as /var or /private/var.
# Compare filesystem identity instead of the shell's textual PWD.
if ! test . -ef "$1"; then
  printf directory > "$1/failure"; exit 8
fi
printf x >> "$1/started"
while test -d "$1" && ! test -e "$1/stop"; do /bin/sleep 0.05; done
printf x > "$1/stopped"
""".write(to: script, atomically: true, encoding: .utf8)
var synthetic = service
synthetic.executable = "/bin/sh"
synthetic.arguments = [script.path, temp.path]
synthetic.directory = temp.path
let launcher = LocalServiceLauncher()
check(launcher.launch(synthetic) && launcher.launch(synthetic), "single service launch")
let started = temp.appendingPathComponent("started")
let stop = temp.appendingPathComponent("stop")
let stopped = temp.appendingPathComponent("stopped")
let limit = Date().addingTimeInterval(4)
while !FileManager.default.fileExists(atPath: started.path) && Date() < limit { Thread.sleep(forTimeInterval: 0.05) }
Thread.sleep(forTimeInterval: 0.15)
let observed = (try? String(contentsOf: started, encoding: .utf8)) ?? "(missing)"
let fixtureError = (try? String(contentsOf: temp.appendingPathComponent("failure"), encoding: .utf8)) ?? "none"
check(observed == "x", "service launch fixture: starts=\(observed), failure=\(fixtureError)")
check(!FileManager.default.fileExists(atPath: stopped.path), "service remains alive")
try Data().write(to: stop)
let exitLimit = Date().addingTimeInterval(4)
while !FileManager.default.fileExists(atPath: stopped.path) && Date() < exitLimit { Thread.sleep(forTimeInterval: 0.05) }
check(FileManager.default.fileExists(atPath: stopped.path), "fixture completed independently")
unsetenv("CONTROL_PLANE_API_KEY")
unsetenv("OPENAI_API_KEY")
print("Local service settings, opt-in, readiness gate, cancellation, timeout, launch and credential isolation tests passed.")

let descriptor = temp.appendingPathComponent("service.json")
var dynamic = service
dynamic.discoveryFile = descriptor.path
check(dynamic.discoveredEndpoint.1 == .unavailable, "missing discovery permits launch")
let descriptorJSON = "{\"version\":1,\"pid\":\(ProcessInfo.processInfo.processIdentifier),\"port\":8767}"
try descriptorJSON.write(to: descriptor, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: descriptor.path)
check(dynamic.discoveredEndpoint.0?.port == 8767, "resolve actual port instead of configured port")
try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: descriptor.path)
check(dynamic.discoveredEndpoint.1 == .unexpected, "reject nonprivate descriptor")
try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: descriptor.path)
try Data("{\"version\":1,\"pid\":0,\"port\":8767}".utf8).write(to: descriptor)
check(dynamic.discoveredEndpoint.1 == .unexpected, "reject invalid PID")
try FileManager.default.removeItem(at: descriptor)
try FileManager.default.createSymbolicLink(at: descriptor, withDestinationURL: script)
check(dynamic.discoveredEndpoint.1 == .unexpected, "reject descriptor symlink")
dynamic.discoveryFile = nil
check(dynamic.discoveredEndpoint.0?.port == 8765, "fixed port remains available")
var exitQueue: [() -> Void] = []
var exitResult: LocalServicePhase?
let exitGate = LocalServiceGate(probe: { _, done in done(.unavailable) },
    launch: { _ in true }, schedule: { exitQueue.append($0) }, exited: { true })
exitGate.prepare(service, progress: { _ in }, completion: { exitResult = $0 })
exitQueue.removeFirst()()
check(exitResult == .launchFailed, "detect early process exit without waiting for timeout")
print("Dynamic descriptor validation and early exit tests passed.")

// Explicit stop: exact command identity only, same user, rechecked before signals.
var stopTarget = service
stopTarget.executable = "/bin/sleep"
stopTarget.arguments = ["47.3131"]
check(LocalServiceProcess.matches(["/bin/sleep", "47.3131"], stopTarget), "exact argv")
check(LocalServiceProcess.matches(["/usr/bin/python3", "/bin/sleep", "47.3131"], stopTarget), "shebang interpreter prefix")
check(!LocalServiceProcess.matches(["/bin/sleep", "47.3131", "extra"], stopTarget), "extra argument rejected")
check(!LocalServiceProcess.matches(["/a", "/b", "/bin/sleep", "47.3131"], stopTarget), "only one interpreter argument")
check(!LocalServiceProcess.matches(["sleep", "47.3131"], stopTarget), "no name matching")
func spawnSleep(_ arg: String) -> Process {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = [arg]
    try! child.run()
    return child
}
let target = spawnSleep("47.3131")
let bystander = spawnSleep("47.3132")
defer { if bystander.isRunning { bystander.terminate() } }
Thread.sleep(forTimeInterval: 0.2)
let found = LocalServiceProcess.find(stopTarget)
check(found == [target.processIdentifier], "find only the configured command")
let stopDone = DispatchSemaphore(value: 0)
var stopResult = false
LocalServiceProcess.stop(found, stopTarget, grace: 2, queue: .global()) { stopResult = $0; stopDone.signal() }
check(stopDone.wait(timeout: .now() + 10) == .success && stopResult, "service stopped")
target.waitUntilExit()
check(target.terminationReason == .uncaughtSignal && target.terminationStatus == SIGTERM, "graceful SIGTERM first")
check(bystander.isRunning, "different arguments untouched")
check(LocalServiceProcess.find(stopTarget).isEmpty, "nothing left to stop")
print("Local service stop: exact identity, SIGTERM, bystander isolation passed.")
