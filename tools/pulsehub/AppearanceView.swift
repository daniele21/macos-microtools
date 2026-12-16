import AppKit
import SwiftUI
import Combine

// Owned by HubModel for the lifetime of the launcher. Avoid SDK-dependent
// SwiftUI state macros: Command Line Tools builds support Combine observation.
final class PulseAppearanceEditorModel: ObservableObject {
    @Published private(set) var config = PulseAppearanceConfig()
    @Published var selection = ""
    @Published var previewDark = true
    @Published private(set) var loadError: String?
    @Published private(set) var saveError: String?
    @Published var confirmReset = false

    func load() {
        do { config = try PulseAppearanceStore.load(); loadError = nil; saveError = nil }
        catch { loadError = "Cannot read local appearance settings: " + error.localizedDescription }
    }

    func persist(_ next: PulseAppearanceConfig) {
        guard loadError == nil else { return }
        do { try PulseAppearanceStore.save(next); config = next; saveError = nil }
        catch { saveError = "Not saved: " + error.localizedDescription }
    }
}

struct PulseAppearanceView: View {
    let tools: [ToolSpec]
    @ObservedObject var model: PulseAppearanceEditorModel
    @Environment(\.colorScheme) private var scheme

    private var config: PulseAppearanceConfig { model.config }
    private var selection: String { model.selection }
    private var previewDark: Bool { model.previewDark }
    private var loadError: String? { model.loadError }
    private var saveError: String? { model.saveError }

    private var items: [PulseAppearanceItem] {
        tools.flatMap { PulseAppearanceItem.items(toolID: $0.id, name: $0.name, symbol: $0.symbol) }
    }
    private var selected: PulseAppearanceItem? { items.first { $0.id == selection } ?? items.first }
    private var dark: Bool { scheme == .dark }
    private let symbols = ["bolt", "bolt.fill", "cpu", "memorychip", "thermometer.medium", "flame",
        "gauge.with.dots.needle.67percent", "chart.bar", "waveform.path", "network", "server.rack",
        "terminal", "sun.max", "moon", "leaf", "battery.100", "brain", "sparkles", "bell", "message",
        "circle", "star", "heart", "eye", "antenna.radiowaves.left.and.right"]
    private let colors = ["60A5FA", "34D399", "FB923C", "F87171", "A78BFA", "FACC15", "F472B6", "94A3B8", "FFFFFF", "000000"]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Appearance").font(.system(size: 30, weight: .bold)).foregroundColor(PulseBrand.ink(dark))
                    Text("Personalize menu bar items. Changes are saved on this Mac.").font(.system(size: 13)).foregroundColor(.secondary)
                }
                Spacer()
                Button("Reset all") { model.confirmReset = true }.disabled(loadError != nil)
            }
            if let error = loadError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundColor(.orange).font(.caption)
                Button("Reload settings") { load() }
            }
            if let error = saveError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundColor(.orange).font(.caption)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("MENU BAR PREVIEW").font(.system(size: 11, weight: .semibold)).tracking(1)
                    Spacer()
                    Picker("Preview", selection: $model.previewDark) {
                        Text("Light").tag(false); Text("Dark").tag(true)
                    }.pickerStyle(.segmented).frame(width: 125).labelsHidden()
                }
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 4) {
                        ForEach(items) { item in
                            Button { model.selection = item.id } label: {
                                preview(item).padding(2)
                                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(selected?.id == item.id ? Color.gray : Color.clear, lineWidth: 1))
                            }.buttonStyle(.plain).help(item.name)
                        }
                    }.padding(9)
                }.background(previewDark ? Color(red: 0.12, green: 0.13, blue: 0.17) : Color(red: 0.90, green: 0.92, blue: 0.95)).cornerRadius(9)
                Text("Illustrative values · select an item to edit its style").font(.caption2).foregroundColor(.secondary)
                HStack {
                    Text("Global preset").font(.callout.weight(.medium))
                    Picker("Global preset", selection: Binding(get: { config.preset }, set: { value in
                        var next = config; next.preset = value; persist(next)
                    })) {
                        ForEach(PulseAppearancePreset.allCases, id: \.self) { preset in Text(preset.title).tag(preset) }
                    }.labelsHidden().frame(maxWidth: 175)
                    Spacer()
                    Text("Individual overrides are preserved").font(.caption2).foregroundColor(.secondary)
                }.disabled(loadError != nil)
                sizeControl("Global size", percent: Binding(
                    get: { config.defaultSize },
                    set: { value in
                        var next = config; next.globalSize = value; persist(next)
                    }
                )).disabled(loadError != nil)
            }.padding(14).modifier(BrandPanel(dark: dark))
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(items) { item in
                            Button { model.selection = item.id } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: item.symbol).frame(width: 18)
                                    Text(item.name).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if config.overrides[item.id] != nil || config.itemSizes?[item.id] != nil { Image(systemName: "slider.horizontal.3").font(.caption2) }
                                }.font(.system(size: 12))
                                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(selected?.id == item.id ? PulseBrand.blue.opacity(0.16) : Color.clear)
                                .cornerRadius(6)
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(width: 190).padding(8).modifier(BrandPanel(dark: dark))
                ScrollView {
                    if let item = selected { editor(item).disabled(loadError != nil) }
                    else { Text("No menu items in the current catalog. Sync main to load tools.").foregroundColor(.secondary) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(14).modifier(BrandPanel(dark: dark))
            }
            HStack {
                Label("Local only · saved automatically", systemImage: "lock")
                Spacer()
                Button("Reveal settings") {
                    NSWorkspace.shared.activateFileViewerSelecting([PulseAppearanceStore.url])
                }.disabled(!FileManager.default.fileExists(atPath: PulseAppearanceStore.url.path))
            }.font(.caption).foregroundColor(.secondary)
        }.padding(24)
        .onAppear { load() }
        .alert("Reset every appearance setting?", isPresented: $model.confirmReset) {
            Button("Reset all", role: .destructive) { persist(.init()) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Restore the native macOS style and remove individual overrides.") }
    }

    private func load() { model.load() }
    private func persist(_ next: PulseAppearanceConfig) { model.persist(next) }
    private func change<T>(_ item: PulseAppearanceItem, _ key: WritableKeyPath<PulseAppearanceStyle, T>, _ value: T) {
        var next = config
        var style = next.style(item.id)
        style[keyPath: key] = value
        next.overrides[item.id] = style
        persist(next)
    }
    private func binding<T>(_ item: PulseAppearanceItem, _ key: WritableKeyPath<PulseAppearanceStyle, T>) -> Binding<T> {
        Binding(get: { config.style(item.id)[keyPath: key] }, set: { change(item, key, $0) })
    }

    private func editor(_ item: PulseAppearanceItem) -> some View {
        let style = config.style(item.id)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(item.name).font(.title2.weight(.semibold))
                Spacer()
                Button("Use preset") {
                    var next = config; next.overrides.removeValue(forKey: item.id); persist(next)
                }.disabled(config.overrides[item.id] == nil)
            }
            HStack {
                Text("SIZE").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                Spacer()
                Button("Use global size") {
                    var next = config; next.setSize(nil, for: item.id); persist(next)
                }.disabled(config.itemSizes?[item.id] == nil)
            }
            sizeControl("Item size", percent: Binding(
                get: { config.size(for: item.id) },
                set: { value in
                    var next = config; next.setSize(value, for: item.id); persist(next)
                }
            ))
            Text(config.itemSizes?[item.id] == nil ? "Inherits global size" : "Independent size override")
                .font(.caption2).foregroundColor(.secondary)
            Divider()
            Text("ICON").font(.caption.weight(.semibold)).foregroundColor(.secondary)
            HStack {
                Button("Original") { change(item, \.symbol, nil) }
                    .buttonStyle(.bordered).tint(style.symbol == nil ? PulseBrand.action(dark) : Color.secondary)
                if let symbol = style.symbol { Text(symbol).font(.caption).foregroundColor(.secondary) }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 32), spacing: 5)], spacing: 5) {
                ForEach(Array(Set(symbols + [item.symbol])).sorted().filter {
                    NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil
                }, id: \.self) { symbol in
                    Button { change(item, \.symbol, symbol) } label: {
                        Image(systemName: symbol).font(.system(size: 15)).frame(width: 30, height: 28)
                            .background(style.symbol == symbol ? PulseBrand.blue.opacity(0.2) : Color.clear)
                            .cornerRadius(5)
                    }.buttonStyle(.plain).help(symbol)
                }
            }
            Divider()
            colorRow("Icon color", item, \.iconColor)
            colorRow("Text color", item, \.textColor)
            Divider()
            Picker("Background", selection: binding(item, \.background)) {
                ForEach(PulseAppearanceBackground.allCases, id: \.self) { value in Text(value.title).tag(value) }
            }
            if style.background != .none {
                colorRow("Background color", item, \.backgroundColor)
                Picker("Shape", selection: binding(item, \.shape)) {
                    Text("Rounded").tag(PulseAppearanceShape.rounded)
                    Text("Pill").tag(PulseAppearanceShape.pill)
                }.pickerStyle(.segmented)
            }
            Picker("Content", selection: binding(item, \.mode)) {
                ForEach(item.sample.isEmpty ? [.native, .icon] : PulseAppearanceMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            if let metric = PulseAppearanceMetric.forItem(item.id) {
                Divider()
                dynamicEditor(item, metric: metric)
            }
            Text("Native values, notification badges and click actions remain managed by each tool.")
                .font(.caption2).foregroundColor(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func changeRule<T>(_ item: PulseAppearanceItem, _ metric: PulseAppearanceMetric,
                               _ key: WritableKeyPath<PulseAppearanceRule, T>, _ value: T) {
        var rule = config.style(item.id).rule ?? metric.defaultRule
        rule[keyPath: key] = value
        change(item, \.rule, rule)
    }

    private func dynamicEditor(_ item: PulseAppearanceItem, metric: PulseAppearanceMetric) -> some View {
        let rule = config.style(item.id).rule
        return VStack(alignment: .leading, spacing: 8) {
            Toggle("Dynamic colors", isOn: Binding(get: { rule != nil }, set: {
                change(item, \.rule, $0 ? metric.defaultRule : nil)
            })).toggleStyle(.switch)
            Text(metric.title + " · " + metric.unit).font(.caption).foregroundColor(.secondary)
            if let rule {
                Picker("Apply to", selection: Binding(get: { rule.target }, set: {
                    changeRule(item, metric, \.target, $0)
                })) {
                    ForEach(PulseAppearanceRuleTarget.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Stepper("Medium from \(Int(rule.first)) \(metric.unit)", value: Binding(
                    get: { rule.first }, set: { changeRule(item, metric, \.first, $0) }
                ), in: 0...max(0, rule.second - 1), step: 1)
                Stepper("High from \(Int(rule.second)) \(metric.unit)", value: Binding(
                    get: { rule.second }, set: { changeRule(item, metric, \.second, $0) }
                ), in: min(metric.max, rule.first + 1)...metric.max, step: 1)
                HStack {
                    ruleColor("Low", item, metric, rule, \.lowColor)
                    ruleColor("Medium", item, metric, rule, \.mediumColor)
                    ruleColor("High", item, metric, rule, \.highColor)
                }
                Text("Thresholds are user-defined visual cues, not hardware safety limits. Missing samples fall back to the fixed style.")
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    private func ruleColor(_ label: String, _ item: PulseAppearanceItem, _ metric: PulseAppearanceMetric,
                           _ rule: PulseAppearanceRule, _ key: WritableKeyPath<PulseAppearanceRule, String>) -> some View {
        ColorPicker(label, selection: Binding(
            get: { color(rule[keyPath: key], fallback: .gray) },
            set: { if let value = hex($0) { changeRule(item, metric, key, value) } }
        ), supportsOpacity: false)
    }

    private func color(_ hex: String?, fallback: Color) -> Color {
        guard let (r, g, b) = PulseAppearanceStyle.rgb(hex) else { return fallback }
        return Color(red: r, green: g, blue: b)
    }
    private func hex(_ value: Color) -> String? {
        guard let c = NSColor(value).usingColorSpace(.sRGB) else { return nil }
        return String(format: "%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
    private func colorRow(_ title: String, _ item: PulseAppearanceItem, _ key: WritableKeyPath<PulseAppearanceStyle, String?>) -> some View {
        let current = config.style(item.id)[keyPath: key]
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.callout.weight(.medium))
                Spacer()
                Button("Auto") { change(item, key, nil) }.buttonStyle(.bordered)
                ColorPicker("Custom color", selection: Binding(
                    get: { color(current, fallback: color(item.accent, fallback: .blue)) },
                    set: { if let value = hex($0) { change(item, key, value) } }
                ), supportsOpacity: false).labelsHidden()
            }
            HStack(spacing: 6) {
                ForEach(colors, id: \.self) { value in
                    Button { change(item, key, value) } label: {
                        Circle().fill(color(value, fallback: .clear)).frame(width: 19, height: 19)
                            .overlay(Circle().strokeBorder(current == value ? Color.primary : Color.gray.opacity(0.3), lineWidth: current == value ? 2 : 1))
                    }.buttonStyle(.plain).help("#" + value)
                }
            }
        }
    }

    private func sizeControl(_ label: String, percent: Binding<Int>) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.callout.weight(.medium))
            Slider(value: Binding(
                get: { Double(percent.wrappedValue) },
                set: { percent.wrappedValue = Int($0.rounded()) }
            ), in: Double(PulseAppearanceSize.minimum)...Double(PulseAppearanceSize.maximum),
               step: Double(PulseAppearanceSize.step))
                .accessibilityLabel(label)
            Text("\(percent.wrappedValue)%")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .frame(width: 45, alignment: .trailing)
            Button("100%") { percent.wrappedValue = PulseAppearanceSize.standard }
                .buttonStyle(.bordered)
                .disabled(percent.wrappedValue == PulseAppearanceSize.standard)
        }
    }

    private func preview(_ item: PulseAppearanceItem) -> some View {
        let percent = config.size(for: item.id)
        let style = config.style(item.id).resolved(metric: PulseAppearanceMetric.forItem(item.id)?.sample)
        let background = color(style.backgroundColor ?? item.accent, fallback: .blue)
        let auto: Color = {
            guard style.background == .solid,
                  let darkText = PulseAppearanceStyle.contrastIsDark(style.backgroundColor ?? item.accent) else {
                return previewDark ? .white : .black
            }
            return darkText ? .black : .white
        }()
        let showIcon = style.mode == .icon || style.mode == .both ||
            (style.mode == .value && item.sample.isEmpty) ||
            (style.mode == .native && (item.nativeHasIcon || style.symbol != nil))
        let showText = style.mode != .icon && !item.sample.isEmpty
        let rows = item.stableReference.map { PulseMenuBar.StableRows(item.sample.components(separatedBy: "\n"), reference: $0) }
        let height = showText ? rows?.height(percent: percent) ?? PulseMenuBar.scaledHeight(percent) : PulseMenuBar.scaledHeight(percent)
        return HStack(spacing: PulseMenuBar.gap) {
            if showIcon {
                Image(systemName: style.symbol ?? item.symbol).font(.system(size: PulseMenuBar.scaledIconWidth(percent), weight: .medium))
                    .frame(width: PulseMenuBar.scaledIconWidth(percent))
                    .foregroundColor(color(style.iconColor, fallback: auto))
            }
            if showText, let rows = rows {
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(rows.values.indices, id: \.self) { i in
                        Text(rows.values[i]).font(.system(size: rows.font(percent: percent).pointSize, weight: .medium, design: .monospaced))
                            .lineLimit(1).frame(height: height / CGFloat(rows.values.count))
                    }
                }.frame(width: rows.width(percent: percent), alignment: .trailing)
                    .foregroundColor(color(style.textColor, fallback: auto))
            } else if showText {
                Text(item.sample).font(.system(size: PulseMenuBar.scaledFontSize(percent), weight: .medium).monospacedDigit())
                    .foregroundColor(color(style.textColor, fallback: auto))
            }
        }.padding(.horizontal, PulseMenuBar.side).frame(height: height)
            .background(style.background == .none ? Color.clear : background.opacity(style.background == .tint ? 0.22 : 1))
            .cornerRadius(style.shape == .pill ? height / 2 : 4)
    }
}
