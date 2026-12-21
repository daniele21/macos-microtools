import Foundation

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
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
