import Foundation

let home = URL(fileURLWithPath: "/tmp/Pulse Hub & Test")
let specs = ToolSpec.all
precondition(specs.count == 6)
precondition(Set(specs.map(\.id)).count == specs.count)
precondition(Set(specs.map(\.loginLabel)).count == specs.count)
let meter = specs.first { $0.id == "menumeter" }!
precondition(meter.installedURL(home: home).path == "/tmp/Pulse Hub & Test/.local/bin/menumeter")
let port = specs.first { $0.id == "portpulse" }!
precondition(port.executable(in: port.installedURL(home: home)).path.hasSuffix("/PortPulse.app/Contents/MacOS/PortPulse"))
precondition(port.loginLabel == "com.daniele.portpulse")
precondition(specs.first { $0.id == "runnerpulse" }!.loginLabel != "com.daniele.runnerpulse.observer")
for tool in specs {
    let plist = tool.loginPlist(home: home)
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    let decoded = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
    precondition(decoded["RunAtLoad"] as? Bool == true)
    precondition(decoded["KeepAlive"] as? Bool == false)
    precondition((decoded["ProgramArguments"] as! [String]).last == tool.installedURL(home: home).path)
    precondition(tool.isAvailable(in: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)))
}
precondition(!port.isAvailable(in: home))
print("PulseHub registry, paths, build targets and login plist tests passed.")
