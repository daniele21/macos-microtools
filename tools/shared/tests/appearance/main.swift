import Foundation

let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let file = root.appendingPathComponent("appearance.json")
defer { try? FileManager.default.removeItem(at: root) }
let initial = try PulseAppearanceStore.load(from: file)
precondition(initial == PulseAppearanceConfig())
precondition(initial.defaultSize == 100)
precondition(initial.size(for: "powerpulse") == 100)
// Backwards compatibility: an existing schema-v1 file has no size fields.
let legacy = try JSONDecoder().decode(PulseAppearanceConfig.self, from: Data(#"{"version":1,"preset":"native","overrides":{}}"#.utf8))
precondition(legacy == initial)
var sized = legacy
sized.globalSize = 115
sized.setSize(80, for: "llmpulse.codex")
precondition(sized.size(for: "powerpulse") == 115)
precondition(sized.size(for: "llmpulse.codex") == 80)
sized.setSize(500, for: "displaypulse")
precondition(sized.size(for: "displaypulse") == 125)
try PulseAppearanceStore.save(sized, to: file)
let savedSizes = try PulseAppearanceStore.load(from: file)
precondition(savedSizes == sized)
sized.setSize(nil, for: "llmpulse.codex")
precondition(sized.size(for: "llmpulse.codex") == 115)
precondition(PulseAppearanceSize.clamped(1) == 75)
var config = initial
config.preset = .softTint
precondition(config.style("powerpulse").background == .tint)
var style = config.style("powerpulse")
style.symbol = "flame"
style.iconColor = "AA00FF"
style.textColor = "FFFFFF"
style.backgroundColor = "123456"
style.background = .solid
style.shape = .pill
style.mode = .both
style.rule = .init(first: 10, second: 25, target: .background)
precondition(style.resolved(metric: 9).backgroundColor == "34D399")
precondition(style.resolved(metric: 10).backgroundColor == "FACC15")
precondition(style.resolved(metric: 25).backgroundColor == "F87171")
precondition(style.resolved(metric: nil).backgroundColor == "123456")
precondition(style.resolved(metric: .nan).backgroundColor == "123456")
precondition(PulseAppearanceStyle.contrastIsDark("FFFFFF") == true)
precondition(PulseAppearanceStyle.contrastIsDark("000000") == false)
config.overrides["powerpulse"] = style
config.overrides["llmpulse.codex"] = .init(mode: .icon)
try PulseAppearanceStore.save(config, to: file)
let reopened = try PulseAppearanceStore.load(from: file)
precondition(reopened == config)
precondition(reopened.style("powerpulse") == style)
precondition(reopened.style("llmpulse.codex").mode == .icon)
precondition(reopened.style("llmpulse.claude").background == .tint)
config.preset = .minimal
precondition(config.style("powerpulse") == style)
config.overrides.removeValue(forKey: "powerpulse")
precondition(config.style("powerpulse").mode == .icon)
try PulseAppearanceStore.save(config, to: file)
let updated = try PulseAppearanceStore.load(from: file)
precondition(updated == config)
precondition(PulseAppearanceStyle.rgb("GGGGGG") == nil)
precondition(PulseAppearanceStyle.rgb("FFFFFF")?.0 == 1)
precondition(PulseAppearanceItem.items(toolID: "llmpulse", name: "LLMPulse", symbol: "brain").count == 4)
let disk = PulseAppearanceItem.item("diskpulse")
precondition(disk.name == "DiskPulse" && disk.nativeHasIcon && disk.sample.isEmpty)
precondition(disk.symbol == "internaldrive" && PulseAppearanceMetric.forItem("diskpulse") == nil)
precondition(sized.size(for: "diskpulse") == 115)
let network = PulseAppearanceItem.item("networkpulse")
precondition(network.name == "NetworkPulse" && !network.nativeHasIcon)
precondition(network.sample.components(separatedBy: "\n").count == 2)
precondition(network.stableReference == PulseAppearanceItem.networkRateReference)
precondition(PulseAppearanceItem.item("powerpulse").stableReference == nil)
precondition(PulseAppearanceMetric.forItem("networkpulse")?.unit == "MB/s")
precondition(PulseAppearanceItem.items(toolID: "future", name: "Future", symbol: "app").first?.id == "future")
try Data("bad json".utf8).write(to: file)
do { _ = try PulseAppearanceStore.load(from: file); fatalError("Corruption accepted") } catch {}
var invalid = config
invalid.overrides["powerpulse"] = .init(rule: .init(first: 2000, second: 3000))
try PulseAppearanceStore.save(invalid, to: file)
do { _ = try PulseAppearanceStore.load(from: file); fatalError("Invalid thresholds accepted") } catch {}
config.version = 2
try PulseAppearanceStore.save(config, to: file)
do { _ = try PulseAppearanceStore.load(from: file); fatalError("Unsupported version accepted") } catch {}
print("Appearance local persistence, presets, overrides, validation and item identities passed")
