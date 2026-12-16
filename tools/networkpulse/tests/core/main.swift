import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
}
func bytes(_ received: UInt64, _ sent: UInt64) -> NetworkBytes { .init(received: received, sent: sent) }
func link(_ name: String, _ received: UInt64, _ sent: UInt64) -> NetworkInterface {
    .init(name: name, kind: .classify(name), bytes: bytes(received, sent))
}

var monitor = InterfaceDeltas()
expect(monitor.sample([link("en0", 100, 50), link("utun0", 100, 50)], uptime: 1).total == nil, "Baseline must not count lifetime traffic")
let next = monitor.sample([link("en0", 200, 80), link("utun0", 190, 75), link("lo0", 999, 999)], uptime: 3)
expect(next.total?.bytes == bytes(100, 30), "VPN and loopback excluded from physical total")
expect(next.total?.rate == .init(download: 50, upload: 15), "Use actual elapsed time")
expect(next.interfaces.count == 2, "New interfaces seed a baseline only")
expect(monitor.sample([link("en0", 10, 5)], uptime: 4).total == nil, "Reset must not emit negative/spurious traffic")
expect(monitor.sample([link("en1", 9000, 9000)], uptime: 5).total == nil, "Interface switch must seed")
expect(monitor.sample([link("en1", 9999, 9999)], uptime: 100).total == nil, "Long suspension must reseed")
expect(monitor.sample([link("en1", 10000, 10010)], uptime: 101).total?.bytes == bytes(1, 11), "Recovery from suspension")
expect(bytes(10, 20).delta(from: bytes(UInt64(UInt32.max) - 5, UInt64(UInt32.max) - 5), wraps32: true) == bytes(16, 26), "Plausible 32-bit wrap")
var wide = InterfaceDeltas()
_ = wide.sample([link("en0", UInt64(UInt32.max) - 5, 0)], uptime: 1)
expect(wide.sample([link("en0", UInt64(UInt32.max) + 10, 0)], uptime: 2).total?.bytes.received == 15, "64-bit counters do not wrap at 4 GB")
let fallback = NetworkInterface(name: "en0", kind: .physical, bytes: bytes(20, 0), wraps32: true)
expect(wide.sample([fallback], uptime: 3).total == nil, "Counter ABI transition must reseed")
expect(bytes(20, 20).delta(from: bytes(1000, 30)) == nil, "Counter decrease rejected")
expect(bytes(UInt64.max, 1).adding(bytes(1, 2)) == bytes(UInt64.max, 3), "Saturating addition")

var attribution = ProcessDeltas()
func process(_ id: String, _ name: String, _ pid: Int32, _ rx: UInt64, _ tx: UInt64) -> NetworkProcess {
    .init(id: id, name: name, pid: pid, bytes: bytes(rx, tx))
}
expect(attribution.sample([process("1:1", "App", 1, 100, 50), process("2:1", "App", 2, 200, 300)], uptime: 1).isEmpty, "First process sample empty")
let app = attribution.sample([process("1:1", "App", 1, 120, 60), process("2:1", "App", 2, 250, 400), process("3:1", "Other", 3, 1000, 900)], uptime: 3)
expect(app.count == 1 && app.first?.bytes == bytes(70, 110), "Group app helpers")
expect(app.first?.rate == .init(download: 35, upload: 55), "Process rate actual elapsed time")
expect(attribution.sample([process("1:2", "App", 1, 2000, 2500)], uptime: 5).isEmpty, "Reused PID must not inherit previous lifetime")
expect(attribution.sample([], uptime: 6).isEmpty, "Terminated processes removed immediately")
expect(attribution.sample([process("1:2", "App", 1, 3000, 3500)], uptime: 7).isEmpty, "Missing process cleared")

let nettop = """
time,,bytes_in,bytes_out,
12:40:00.123456,com.apple.WebKit.Networking.42,12345,678,
12:40:00.123456,"App, helper.321",42,5,
"""
let rows = NetworkParse.nettop(nettop)
expect(rows == [.init(pid: 42, name: "com.apple.WebKit.Networking", bytes: bytes(12345, 678)), .init(pid: 321, name: "App, helper", bytes: bytes(42, 5))], "nettop header, dotted/quoted name and numeric fields")
expect(NetworkParse.nettop("error: unknown field") == nil, "Unsupported schema failure")
expect(NetworkParse.nettop("time,,bytes_in,bytes_out,\n12:40:00,Safari.1,1 MiB,5,") == nil, "Unexpected unit suffix is not zero traffic")
expect(NetworkParse.nettop("time,,bytes_out,bytes_in,\n12:40:00,Safari.1,50,100,")?.first?.bytes == bytes(100, 50), "Column reordering")
expect(NetworkParse.nettop("time,,bytes_in,bytes_out,\n")?.isEmpty == true, "Valid empty sample")

let lsof = """
p42
cSafari
f10
PTCP
n192.168.10.2:5050->203.0.113.1:443
TST=ESTABLISHED
f11
PTCP
n*:8080
TST=LISTEN
f12
PUDP
n[fe80::1%en0]:6000->[fd00::1]:6001
p43
cBrowser
f7
PTCP
n127.0.0.1:5000->127.0.0.1:9000
TST=ESTABLISHED
"""
let connections = NetworkParse.lsof(lsof)
expect(connections.count == 3, "Skip listeners")
expect(connections.map(\.scope) == [.internet, .local, .local], "IPv4 and IPv6 local/remote scope")
expect(connections[1].proto == "UDP" && connections[1].state.isEmpty && connections[2].pid == 43, "Reset descriptor fields")
expect(NetworkConnection.classify(remote: "[::ffff:192.168.0.1]:80") == .local, "Mapped IPv6 scope")
expect(NetworkConnection.classify(remote: "*:80") == .unknown, "Unknown endpoint")
// Menu labels stay bounded across all unit and rounding transitions.
let rates: [(Double?, String)] = [(nil, "—"), (0, "0B"), (999, "999B"), (999.5, "1.0K"),
                                 (2400, "2.4K"), (999499, "999K"), (999500, "1.0M"),
                                 (99_950_000, "100M"), (1e9, "1.0G"), (1e12, "1.0T"),
                                 (.infinity, "—"), (.nan, "—"), (-1, "—"), (.greatestFiniteMagnitude, "999E+")]
for (rate, expected) in rates {
    expect(NetworkMenuRate.label(rate) == expected, "Incorrect bounded label for \(String(describing: rate))")
    let sample = rate.map { NetworkRate(download: $0, upload: $0) }
    let lines = NetworkMenuRate.lines(sample)
    expect(lines.count == 2 && lines.allSatisfy { $0.count == 7 }, "Menu row size changed")
    expect(NetworkMenuRate.lines(sample, combined: true).first?.count == 7, "Combined row size changed")
}
print("NetworkPulse core: interface/process deltas, VPN scope, counter reset/wrap, suspension, nettop/lsof parsers passed")
