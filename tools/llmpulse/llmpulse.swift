#if os(macOS)
import Foundation
import AppKit
import SwiftUI
import Combine

// One polling process and one provider store; each status item is only a view
// of that store. No extra daemons or provider sessions per menu bar item.
final class LLMPulseStore: ObservableObject {
    @Published var snapshots: [LLMProvider: QuotaSnapshot] = [:]
    @Published var errors: [LLMProvider: String] = [:]
    @Published var claudeLinkState: ClaudeLinkState = ClaudeStatusLineManager.status()
    @Published var claudeSetupError: String?
    @Published var refreshing: Set<LLMProvider> = []
    @Published private(set) var now = Date()
    @Published var autoRefresh: Bool {
        didSet { UserDefaults.standard.set(autoRefresh, forKey: "llmpulse.autoRefresh") }
    }
    @Published var showRemaining: Bool {
        didSet {
            UserDefaults.standard.set(showRemaining, forKey: "llmpulse.showRemaining")
            didUpdate?()
        }
    }
    @Published var menuDensity: QuotaMenuDensity {
        didSet {
            UserDefaults.standard.set(menuDensity.rawValue, forKey: "llmpulse.menuDensity")
            didUpdate?()
        }
    }
    @Published private(set) var visibleProviders: Set<LLMProvider> {
        didSet {
            UserDefaults.standard.set(
                LLMProvider.allCases.filter { !visibleProviders.contains($0) }.map(\.rawValue),
                forKey: "llmpulse.hiddenProviders"
            )
            didUpdate?()
        }
    }
    @Published var antigravityGroup: String {
        didSet {
            UserDefaults.standard.set(antigravityGroup, forKey: "llmpulse.antigravityGroup")
            didUpdate?()
        }
    }
    var didUpdate: (() -> Void)?
    private var refreshTimer: Timer?
    private var claudeTimer: Timer?

    init() {
        let defaults = UserDefaults.standard
        autoRefresh = (defaults.object(forKey: "llmpulse.autoRefresh") as? Bool) ?? true
        showRemaining = (defaults.object(forKey: "llmpulse.showRemaining") as? Bool) ?? false
        menuDensity = QuotaMenuDensity(rawValue: defaults.string(forKey: "llmpulse.menuDensity") ?? "") ?? .grouped
        let hidden = Set((defaults.array(forKey: "llmpulse.hiddenProviders") as? [String]) ?? [])
        let enabled = LLMProvider.allCases.filter { !hidden.contains($0.rawValue) }
        // Preserve an escape route into Settings: never allow an empty menu bar.
        visibleProviders = Set(enabled.isEmpty ? LLMProvider.allCases : enabled)
        antigravityGroup = defaults.string(forKey: "llmpulse.antigravityGroup") ??
            QuotaPresentation.automaticGroup
        for provider in LLMProvider.allCases {
            let filename = provider == .claude ? "claude-quota.json" : "\(provider.rawValue).json"
            let file = QuotaFiles.directory().appendingPathComponent(filename)
            if let cached = QuotaFiles.read(at: file, provider: provider) {
                snapshots[provider] = cached
            }
        }
    }

    func start() {
        refreshAll()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            guard let self, self.autoRefresh else { return }
            self.refreshAll()
        }
        // Claude is updated externally by the lightweight statusLine helper.
        // Poll ONLY that private local file, never run a Claude CLI probe.
        claudeTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.observeClaudeFile()
            // Even without a new snapshot, a once-fresh quota eventually
            // becomes stale or passes its reset boundary.
            self.now = Date()
            self.didUpdate?()
        }
    }

    func isVisible(_ provider: LLMProvider) -> Bool { visibleProviders.contains(provider) }

    func setVisible(_ provider: LLMProvider, _ visible: Bool) {
        if visible {
            visibleProviders.insert(provider)
        } else if visibleProviders.count > 1 {
            visibleProviders.remove(provider)
        }
    }

    func inspectClaudeConnection() {
        claudeLinkState = ClaudeStatusLineManager.status()
    }

    // Explicitly user-triggered one-click connect. Never silently modifies
    // ~/.claude/settings.json when viewing a menu item or running auto refresh.
    func connectClaude() {
        do {
            claudeLinkState = try ClaudeStatusLineManager.connect()
            claudeSetupError = nil
        } catch {
            claudeSetupError = error.localizedDescription
            inspectClaudeConnection()
        }
        didUpdate?()
    }

    func refreshAll() {
        for provider in LLMProvider.allCases { refresh(provider) }
    }

    func refresh(_ provider: LLMProvider) {
        guard !refreshing.contains(provider) else { return }
        refreshing.insert(provider)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result: Result<QuotaSnapshot, Error>
            do { result = .success(try QuotaFetcher.fetch(provider)) }
            catch { result = .failure(error) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshing.remove(provider)
                switch result {
                case .success(let snapshot):
                    // A statusLine event may have arrived while this read ran.
                    // Do not let an older Claude snapshot replace newer quota data.
                    let existing = self.snapshots[provider]
                    if existing == nil || snapshot.capturedAt >= existing!.capturedAt {
                        self.snapshots[provider] = snapshot
                    }
                    self.errors.removeValue(forKey: provider)
                    if provider != .claude {
                        let file = QuotaFiles.directory()
                            .appendingPathComponent("\(provider.rawValue).json")
                        try? QuotaFiles.write(snapshot, at: file)
                    }
                case .failure(let error):
                    self.errors[provider] = error.localizedDescription
                }
                self.didUpdate?()
            }
        }
    }

    private func observeClaudeFile() {
        guard let fresh = QuotaFiles.read(at: QuotaFiles.claudeFile(), provider: .claude),
              fresh.capturedAt > (snapshots[.claude]?.capturedAt ?? .distantPast) else { return }
        snapshots[.claude] = fresh
        errors.removeValue(forKey: .claude)
        didUpdate?()
    }

    func fiveHour(_ provider: LLMProvider, now: Date? = nil) -> QuotaWindow? {
        QuotaPresentation.fiveHour(snapshots[provider], group: antigravityGroup,
                                   at: now ?? self.now)
    }

    func weekly(_ provider: LLMProvider, now: Date? = nil) -> QuotaWindow? {
        let effectiveTime = now ?? self.now
        let fiveHour = self.fiveHour(provider, now: effectiveTime)
        return QuotaPresentation.weekly(snapshots[provider], matching: fiveHour,
                                        group: antigravityGroup, at: effectiveTime)
    }

    var antigravityGroups: [String] {
        QuotaPresentation.groups(in: snapshots[.antigravity])
    }
}

private enum QuotaStyle {
    static func tint(remaining: Double) -> Color {
        if remaining <= 10 { return Color(red: 0.87, green: 0.37, blue: 0.33) }
        if remaining <= 25 { return Color(red: 0.88, green: 0.59, blue: 0.25) }
        return Color(red: 0.20, green: 0.65, blue: 0.57)
    }
    // Keep identity accents in the popover, rather than compromising
    // text contrast in the translucent menu bar.
    static func brandTint(_ provider: LLMProvider) -> NSColor {
        switch provider {
        case .codex: return .systemTeal
        case .claude: return .systemOrange
        case .antigravity: return .systemIndigo
        }
    }
    static func symbol(_ provider: LLMProvider) -> String {
        switch provider {
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .claude: return "asterisk"
        case .antigravity: return "sparkles"
        }
    }
    static func age(_ date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return "adesso" }
        if seconds < 3600 { return "\(seconds / 60)m fa" }
        if seconds < 86400 { return "\(seconds / 3600)h fa" }
        return "\(seconds / 86400)g fa"
    }
    static func groupName(_ group: String) -> String {
        if group == "Gemini Models" { return "Gemini" }
        if group == "Claude and GPT models" { return "Claude / GPT" }
        return group
    }
}

private struct QuotaMeter: View {
    let quota: QuotaWindow?
    let showRemaining: Bool
    let large: Bool
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: large ? 10 : 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label)
                        .font(.system(size: large ? 12 : 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    if large {
                        Text(showRemaining ? "Quota disponibile" : "Quota consumata")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(QuotaPresentation.usedLabel(quota, showRemaining: showRemaining))
                    .font(.system(size: large ? 31 : 20, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(quota.map { QuotaStyle.tint(remaining: $0.remainingPercent) } ??
                                    Color.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    if let quota {
                        Capsule()
                            .fill(QuotaStyle.tint(remaining: quota.remainingPercent))
                            .frame(width: geo.size.width *
                                CGFloat((showRemaining ? quota.remainingPercent : quota.usedPercent) / 100))
                    }
                }
            }
            .frame(height: large ? 7 : 5)
            HStack {
                Text(quota == nil ? "Dato non disponibile" :
                    (showRemaining ? "Disponibile" : "Utilizzato"))
                Spacer()
                if let quota {
                    TimelineView(.periodic(from: .now, by: 60)) { timeline in
                        Text("Reset \(quota.resetDescription(now: timeline.date))")
                    }
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
    }
}

private struct GroupRow: View {
    @ObservedObject var store: LLMPulseStore
    let name: String

    private var sample: QuotaSnapshot? {
        guard let snapshot = store.snapshots[.antigravity] else { return nil }
        let groupWindows = snapshot.windows.filter {
            QuotaPresentation.group(of: $0, provider: .antigravity) == name
        }
        return QuotaSnapshot(provider: .antigravity, windows: groupWindows,
                             capturedAt: snapshot.capturedAt)
    }

    var body: some View {
        let selected = store.antigravityGroup == name
        let five = QuotaPresentation.fiveHour(sample, group: name)
        let week = QuotaPresentation.weekly(sample, matching: five, group: name)
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                store.antigravityGroup = name
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? QuotaStyle.tint(remaining: 80) : Color.secondary)
                Text(QuotaStyle.groupName(name))
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(QuotaPresentation.usedLabel(five, showRemaining: store.showRemaining))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("5h").font(.system(size: 9)).foregroundStyle(.secondary)
                }
                .frame(width: 42, alignment: .trailing)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(QuotaPresentation.usedLabel(week, showRemaining: store.showRemaining))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("7gg").font(.system(size: 9)).foregroundStyle(.secondary)
                }
                .frame(width: 42, alignment: .trailing)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 5)
    }
}

// Explicit per-popover navigation state. Avoid the SwiftUI @State macro:
// newer standalone Command Line Tools SDKs can expose State as a macro while
// lacking the SwiftUIMacros compiler plugin. Combine's Published is a property
// wrapper, and ObservedObject is already used for the shared quota store.
// A new model is created every time a provider popover opens, preserving the
// former per-view lifetime without relying on SDK-specific macro expansion.
private final class LLMPulsePopoverNavigation: ObservableObject {
    @Published var showingSettings = false
    @Published var expanded = false
    @Published var selectedProvider: LLMProvider?
}

private struct LLMPulsePopover: View {
    @ObservedObject var store: LLMPulseStore
    let initialProvider: LLMProvider?
    @ObservedObject var navigation: LLMPulsePopoverNavigation

    private var provider: LLMProvider { navigation.selectedProvider ?? initialProvider ?? LLMProvider.allCases.first(where: { store.isVisible($0) }) ?? .codex }
    private var isOverview: Bool { initialProvider == nil && navigation.selectedProvider == nil && !navigation.showingSettings }

    private var snapshot: QuotaSnapshot? { store.snapshots[provider] }
    private var session: QuotaWindow? { store.fiveHour(provider) }
    private var weekly: QuotaWindow? { store.weekly(provider) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if navigation.showingSettings || (initialProvider == nil && navigation.selectedProvider != nil) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            if navigation.showingSettings { navigation.showingSettings = false }
                            else { navigation.selectedProvider = nil; navigation.expanded = false }
                        }
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                } else {
                    Image(systemName: isOverview ? "brain" : QuotaStyle.symbol(provider))
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 30, height: 30)
                        .background(Color(isOverview ? NSColor.systemBlue : QuotaStyle.brandTint(provider)).opacity(0.17),
                                    in: RoundedRectangle(cornerRadius: 9))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(navigation.showingSettings ? "Impostazioni" : (isOverview ? "LLMPulse" : provider.title))
                        .font(.system(size: 15, weight: .semibold))
                    Text(navigation.showingSettings ? "Preferenze LLMPulse" : (isOverview ? "Quote dei provider" : provider.source))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !navigation.showingSettings {
                    if isOverview ? !store.refreshing.isEmpty : store.refreshing.contains(provider) {
                        ProgressView().controlSize(.small)
                    } else {
                        Button { if isOverview { store.refreshAll() } else { store.refresh(provider) } } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .help(isOverview ? "Aggiorna tutti" : "Aggiorna \(provider.title)")
                    }
                }
                if !navigation.showingSettings {
                    Button { navigation.showingSettings = true } label: { Image(systemName: "gearshape") }
                        .buttonStyle(.borderless).help("Impostazioni")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()

            ScrollView {
                if navigation.showingSettings {
                    settingsContent
                } else if isOverview {
                    overviewContent
                } else {
                    providerContent
                }
            }
            Divider()

            HStack {
                if navigation.showingSettings {
                    Text("Preferenze locali")
                    Spacer()
                    Button("Esci da LLMPulse") { NSApplication.shared.terminate(nil) }
                        .buttonStyle(.borderless)
                } else if isOverview {
                    Text("Aggiornamento automatico · \(store.autoRefresh ? "5 min" : "Off")")
                    Spacer()
                    Text("— = dato non disponibile")
                } else {
                    if let snapshot {
                        HStack(spacing: 5) {
                            Image(systemName: snapshot.isFresh(now: store.now) ? "checkmark.circle.fill" : "clock")
                                .foregroundStyle(snapshot.isFresh(now: store.now) ? Color.green : Color.orange)
                            Text(snapshot.isFresh(now: store.now) ? "Aggiornato \(QuotaStyle.age(snapshot.capturedAt))" :
                                "Dati precedenti · \(QuotaStyle.age(snapshot.capturedAt))")
                        }
                    } else { Text("In attesa della prima lettura") }
                    Spacer()
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }
        .frame(width: 350, height: 392)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var overviewContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(store.showRemaining ? "Quota disponibile" : "Quota consumata")
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Text("5 ore / 7 giorni").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            ForEach(LLMProvider.allCases.filter { store.isVisible($0) }) { p in
                Button {
                    navigation.expanded = false
                    navigation.selectedProvider = p
                } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 7) {
                            Image(systemName: QuotaStyle.symbol(p))
                                .foregroundStyle(Color(QuotaStyle.brandTint(p)))
                                .frame(width: 18)
                            Text(p.title).font(.system(size: 12, weight: .semibold))
                            Spacer()
                            if store.errors[p] != nil {
                                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                            }
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                .font(.system(size: 10, weight: .semibold))
                        }
                        HStack(spacing: 14) {
                            overviewQuota(store.fiveHour(p), label: "5h")
                            overviewQuota(store.weekly(p), label: "7gg")
                        }
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Apri dettagli \(p.title)")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func overviewQuota(_ quota: QuotaWindow?, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                Text(QuotaPresentation.usedLabel(quota, showRemaining: store.showRemaining))
                    .font(.system(size: 17, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(quota.map { QuotaStyle.tint(remaining: $0.remainingPercent) } ?? Color.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    if let quota {
                        Capsule().fill(QuotaStyle.tint(remaining: quota.remainingPercent))
                            .frame(width: geo.size.width * CGFloat((store.showRemaining ? quota.remainingPercent : quota.usedPercent) / 100))
                    }
                }
            }.frame(height: 4)
            Text(quota.map { $0.resetDescription(now: store.now) } ?? "Non disponibile")
                .font(.system(size: 9)).foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var providerContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if provider == .antigravity {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                    Text(store.antigravityGroup == QuotaPresentation.automaticGroup ?
                        "5h più limitante" :
                        QuotaStyle.groupName(store.antigravityGroup))
                    Spacer()
                    Text("Gruppo monitorato")
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }
            QuotaMeter(quota: session, showRemaining: store.showRemaining,
                       large: true, label: "5 ore")
                .padding(10)
                .background(Color(NSColor.controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 13))
            QuotaMeter(quota: weekly, showRemaining: store.showRemaining,
                       large: false, label: "7 giorni")
                .padding(10)
                .background(Color(NSColor.controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 13))
            if let limiting = [session, weekly].compactMap({ $0 }).min(by: { $0.remainingPercent < $1.remainingPercent }), limiting.remainingPercent <= 25 {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text("Quota \(limiting.id == session?.id ? "5h" : "7gg") quasi esaurita · \(Int(limiting.remainingPercent.rounded()))% disponibile")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(QuotaStyle.tint(remaining: limiting.remainingPercent))
            }
            if provider == .claude {
                if session == nil || weekly == nil || navigation.expanded || store.claudeSetupError != nil {
                    claudeConnectionSection
                }
            }
            if let error = store.errors[provider] {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                    Text(error).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 10))
                .foregroundStyle(.orange)
            }
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { navigation.expanded.toggle() }
            } label: {
                HStack {
                    Text(provider == .antigravity ? "Gruppi e altre quote" : "Altre quote")
                    Spacer()
                    Image(systemName: navigation.expanded ? "chevron.up" : "chevron.down")
                }
                .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .padding(.top, 3)
            if navigation.expanded {
                if provider == .antigravity {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            store.antigravityGroup = QuotaPresentation.automaticGroup
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: store.antigravityGroup ==
                                    QuotaPresentation.automaticGroup ? "checkmark.circle.fill" : "circle")
                                Text("Automatico · 5h più limitante")
                            }
                            .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        ForEach(store.antigravityGroups, id: \.self) { group in
                            GroupRow(store: store, name: group)
                        }
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.04),
                                in: RoundedRectangle(cornerRadius: 10))
                } else if let snapshot {
                    let excluded = Set([session?.id, weekly?.id].compactMap { $0 })
                    ForEach(snapshot.windows.filter { !excluded.contains($0.id) }) { quota in
                        HStack {
                            Text(quota.name).lineLimit(1)
                            Spacer()
                            Text(QuotaPresentation.usedLabel(quota,
                                                            showRemaining: store.showRemaining))
                                .monospacedDigit()
                        }
                        .font(.system(size: 11))
                    }
                    if snapshot.windows.filter({ !excluded.contains($0.id) }).isEmpty {
                        Text("Nessun'altra quota esposta dal provider.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var claudeConnectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch store.claudeLinkState {
            case .notConfigured, .customStatusLine:
                HStack(spacing: 7) {
                    Image(systemName: "link.badge.plus")
                        .foregroundStyle(Color.accentColor)
                    Text("Claude Code non è ancora collegato.")
                        .font(.system(size: 11, weight: .medium))
                }
                Text(store.claudeLinkState == .customStatusLine ?
                     "La status line attuale sarà mantenuta tramite un bridge locale." :
                     "Configurazione automatica, senza aprire il Terminale.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Button {
                    store.connectClaude()
                } label: {
                    Label("Collega Claude Code", systemImage: "link")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .help("Configura la status line mantenendo le altre preferenze Claude")
            case .linked, .linkedWithBridge:
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Collegamento attivo")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                }
                if store.fiveHour(.claude) == nil {
                    Text("Le quote arrivano automaticamente dopo una richiesta in Claude Code. LLMPulse non avvia conversazioni AI.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                if let old = store.snapshots[.claude],
                   !old.isFresh(now: store.now) {
                    let previous = old.windows.first { $0.id == "five_hour" }
                    if let previous {
                        Text("Ultima lettura: \(Int(previous.usedPercent.rounded()))% consumato · \(QuotaStyle.age(old.capturedAt)) · non aggiornata")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
            case .missingHelper:
                Text("Ricevitore LLMPulseIngest non disponibile. Reinstalla LLMPulse.")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            case .invalidSettings:
                Text("Impostazioni Claude non leggibili o non valide. LLMPulse non le modifica.")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }
            if let error = store.claudeSetupError {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .onAppear { store.inspectClaudeConnection() }
    }

    private var densityDescription: String {
        switch store.menuDensity {
        case .iconOnly: return "28 pt · una sola icona con segnale di quota bassa o dati mancanti"
        case .grouped: return "Un indicatore unico · 5h per provider · dettagli al clic"
        case .minimal: return "40 pt per provider · solo 5 ore"
        case .compact: return "60 pt per provider · 5 ore e settimana"
        }
    }

    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 8) {
                Text("VALORE NELLA MENU BAR")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Picker("Indicatore", selection: $store.showRemaining) {
                    Text("Consumato").tag(false)
                    Text("Rimanente").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text("5h e quota settimanale sono percentuali. Il simbolo % resta nei dettagli.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("DENSITÀ MENU BAR")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Picker("Densità", selection: $store.menuDensity) {
                    Text("Icona unica").tag(QuotaMenuDensity.iconOnly)
                    Text("Unificato · 5h").tag(QuotaMenuDensity.grouped)
                    Text("Minimal · separati").tag(QuotaMenuDensity.minimal)
                    Text("Compact · separati").tag(QuotaMenuDensity.compact)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text(densityDescription)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Text("PROVIDER VISIBILI")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                ForEach(LLMProvider.allCases) { provider in
                    Toggle(provider.title, isOn: Binding(
                        get: { store.isVisible(provider) },
                        set: { store.setVisible(provider, $0) }
                    ))
                    .disabled(store.isVisible(provider) && store.visibleProviders.count == 1)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                }
            }
            Divider()
            Toggle("Aggiornamento automatico · 5 min", isOn: $store.autoRefresh)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
            if !store.antigravityGroups.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("FAMIGLIA ANTIGRAVITY IN BARRA")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Picker("Gruppo", selection: $store.antigravityGroup) {
                        Text("Automatico · più limitante")
                            .tag(QuotaPresentation.automaticGroup)
                        ForEach(store.antigravityGroups, id: \.self) { group in
                            Text(QuotaStyle.groupName(group)).tag(group)
                        }
                    }
                    .labelsHidden()
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// Render the icon and both text runs as a single native template image.
// NSStatusBarButton no longer has to lay out an image AND a title separately,
// which avoids their intrinsic inter-content spacing. macOS still tints
// the whole image for its current menu-bar appearance and highlighted state.
private enum MenuBarGlyph {
    static let iconWidth: CGFloat = 11
    static let gap: CGFloat = 1
    static let height: CGFloat = 18

    static func canvasWidth(_ density: QuotaMenuDensity) -> CGFloat {
        CGFloat(density.width) - 4
    }

    static func attributed(_ labels: QuotaMenuLabels) -> NSAttributedString {
        let title = NSMutableAttributedString(string: labels.primary, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.black
        ])
        if let secondary = labels.secondary {
            title.append(NSAttributedString(string: secondary, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium),
                .foregroundColor: NSColor.black
            ]))
        }
        return title
    }

    static func symbol(_ provider: LLMProvider) -> NSImage? {
        let source = NSImage(systemSymbolName: QuotaStyle.symbol(provider),
                             accessibilityDescription: provider.title)
        return source?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)) ?? source
    }

    static func image(provider: LLMProvider, labels: QuotaMenuLabels,
                      density: QuotaMenuDensity) -> NSImage {
        let text = attributed(labels)
        let textSize = text.size()
        let icon = symbol(provider)
        let size = NSSize(width: canvasWidth(density), height: height)
        let iconSpace: CGFloat = icon == nil ? 0 : iconWidth + gap
        let contentWidth = iconSpace + ceil(textSize.width)
        let image = NSImage(size: size, flipped: false) { rect in
            let start = max(0, floor((rect.width - contentWidth) / 2))
            if let icon, icon.size.width > 0, icon.size.height > 0 {
                let scale = min(iconWidth / icon.size.width, 13 / icon.size.height)
                let w = icon.size.width * scale
                let h = icon.size.height * scale
                icon.draw(in: NSRect(x: start + (iconWidth - w) / 2,
                                     y: (rect.height - h) / 2, width: w, height: h),
                          from: .zero, operation: .sourceOver, fraction: 1)
            }
            text.draw(at: NSPoint(x: start + iconSpace,
                                  y: floor((rect.height - textSize.height) / 2)))
            return true
        }
        image.isTemplate = true
        return image
    }

    static func groupedImage(_ entries: [(LLMProvider, QuotaMenuLabels)]) -> NSImage {
        let size = NSSize(width: QuotaMenuDensity.grouped.width(providerCount: entries.count) - 4, height: height)
        let image = NSImage(size: size, flipped: false) { rect in
            for (index, entry) in entries.enumerated() {
                let x = CGFloat(index) * 34
                let label = NSAttributedString(string: entry.1.primary, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
                    .foregroundColor: NSColor.black
                ])
                if let icon = symbol(entry.0), icon.size.width > 0, icon.size.height > 0 {
                    let scale = min(10 / icon.size.width, 12 / icon.size.height)
                    let w = icon.size.width * scale, h = icon.size.height * scale
                    icon.draw(in: NSRect(x: x + (10-w)/2, y: (rect.height-h)/2, width: w, height: h),
                              from: .zero, operation: .sourceOver, fraction: 1)
                }
                label.draw(at: NSPoint(x: x + 11, y: floor((rect.height-label.size().height)/2)))
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    static func summaryImage(_ signal: QuotaMenuSignal) -> NSImage {
        let size = NSSize(width: 24, height: height)
        let image = NSImage(size: size, flipped: false) { rect in
            let name: String
            switch signal {
            case .normal: name = "brain"
            case .unavailable: name = "questionmark.circle"
            case .warning: name = "exclamationmark.triangle"
            case .critical: name = "exclamationmark.octagon.fill"
            }
            if let icon = NSImage(systemSymbolName: name, accessibilityDescription: "LLMPulse") {
                let width: CGFloat = 15
                let scale = min(width / max(1, icon.size.width), 15 / max(1, icon.size.height))
                let w = icon.size.width * scale, h = icon.size.height * scale
                icon.draw(in: NSRect(x: (rect.width-w)/2, y: (rect.height-h)/2, width: w, height: h),
                          from: .zero, operation: .sourceOver, fraction: 1)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    // Native CI measures the real AppKit fonts, rather than assuming a string
    // character count guarantees that the largest quota will fit.
    static func verifyLayout() -> Bool {
        for density in QuotaMenuDensity.allCases where !density.isGrouped {
            for primary in ["0", "99", "100", "—"] {
                for weekly in ["0", "99", "100", "—"] {
                    let labels = QuotaMenuLabels(primary: primary,
                        secondary: density == .compact ? "·" + weekly : nil)
                    let bounds = attributed(labels).size()
                    if iconWidth + gap + ceil(bounds.width) > canvasWidth(density) ||
                        ceil(bounds.height) > height {
                        fputs("LLMPulse menu layout overflow: \(density.rawValue) \(labels.text) \(bounds)\n", stderr)
                        return false
                    }
                    for provider in LLMProvider.allCases {
                        guard symbol(provider) != nil else {
                            fputs("Missing menu symbol: \(provider.rawValue)\n", stderr)
                            return false
                        }
                        let rendered = image(provider: provider, labels: labels, density: density)
                        if !rendered.isTemplate || rendered.size.width != canvasWidth(density) {
                            return false
                        }
                    }
                }
            }
        }
        for n in 1...3 {
            let entries = LLMProvider.allCases.prefix(n).map { ($0, QuotaMenuLabels(primary: "100", secondary: nil)) }
            let image = groupedImage(entries)
            let widest = NSAttributedString(string: "100", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)]).size().width
            guard image.isTemplate, image.size.width == QuotaMenuDensity.grouped.width(providerCount: n) - 4,
                  11 + ceil(widest) <= 34 else { return false }
        }
        for signal in [QuotaMenuSignal.normal, .unavailable, .warning, .critical] {
            guard summaryImage(signal).size.width == 24, summaryImage(signal).isTemplate else { return false }
        }
        print("LLMPulse native compact and unified menu layouts passed")
        return true
    }
}

private final class LLMPulseDelegate: NSObject, NSApplicationDelegate {
    private let popover = NSPopover()
    private let store = LLMPulseStore()
    private var statusItems: [LLMProvider: NSStatusItem] = [:]
    private var renderedKeys: [LLMProvider: String] = [:]
    private var openedProvider: LLMProvider?
    private var groupedItem: NSStatusItem?
    private var openedGroup = false
    private var groupRenderKey = ""

    func applicationDidFinishLaunching(_ notification: Notification) {
        // StatusBar inserts new items to the left: create in reverse order.
        for provider in LLMProvider.allCases.reversed() {
            // Fixed per mode to avoid moving adjacent menu extras on updates.
            let item = NSStatusBar.system.statusItem(withLength: CGFloat(store.menuDensity.width))
            item.isVisible = store.isVisible(provider)
            guard let button = item.button else { continue }
            button.tag = LLMProvider.allCases.firstIndex(of: provider) ?? 0
            button.target = self
            button.action = #selector(toggleProvider(_:))
            button.title = ""
            button.contentTintColor = nil
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.alignment = .center
            statusItems[provider] = item
        }
        let group = NSStatusBar.system.statusItem(withLength: 28)
        group.isVisible = false
        if let button = group.button {
            button.target = self
            button.action = #selector(toggleGroup(_:))
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.alignment = .center
        }
        groupedItem = group
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 350, height: 392)
        store.didUpdate = { [weak self] in self?.renderStatusItems() }
        renderStatusItems()
        store.start()
    }

    private func renderStatusItems() {
        for provider in LLMProvider.allCases {
            guard let item = statusItems[provider], let button = item.button else { continue }
            let isVisible = store.isVisible(provider) && !store.menuDensity.isGrouped
            if !isVisible, openedProvider == provider {
                popover.close()
                openedProvider = nil
            }
            item.isVisible = isVisible
            let window = store.fiveHour(provider)
            // Weekly must be tied to the SAME Codex/Antigravity quota family
            // as the 5h window. QuotaPresentation already enforces that.
            let weekly = store.weekly(provider)
            let width = CGFloat(store.menuDensity.isGrouped ? QuotaMenuDensity.minimal.width : store.menuDensity.width)
            if item.length != width { item.length = width }
            let labels = QuotaPresentation.menuLabels(
                fiveHour: window, weekly: weekly,
                showRemaining: store.showRemaining, density: store.menuDensity.isGrouped ? .minimal : store.menuDensity)
            let renderKey = store.menuDensity.rawValue + ":" + labels.text
            if renderedKeys[provider] != renderKey || button.image == nil {
                button.image = MenuBarGlyph.image(provider: provider, labels: labels,
                                                  density: store.menuDensity.isGrouped ? .minimal : store.menuDensity)
                renderedKeys[provider] = renderKey
            }
            button.toolTip = QuotaPresentation.menuTooltip(
                provider: provider, snapshot: store.snapshots[provider],
                fiveHour: window, weekly: weekly, showRemaining: store.showRemaining,
                error: store.errors[provider])
            button.setAccessibilityLabel(button.toolTip)
        }
        guard let group = groupedItem, let button = group.button else { return }
        let grouped = store.menuDensity.isGrouped
        if !grouped && openedGroup { popover.close(); openedGroup = false }
        group.isVisible = grouped
        guard grouped else { return }
        let providers = LLMProvider.allCases.filter { store.isVisible($0) }
        let entries = providers.map { p in
            (p, QuotaPresentation.menuLabels(fiveHour: store.fiveHour(p), weekly: store.weekly(p),
                showRemaining: store.showRemaining, density: .minimal))
        }
        let signal = QuotaMenuSignal.assess(providers.map { [store.fiveHour($0), store.weekly($0)] })
        let width = CGFloat(store.menuDensity.width(providerCount: providers.count))
        if group.length != width { group.length = width }
        let key = store.menuDensity.rawValue + ":" + signal.rawValue + ":" + entries.map { $0.0.rawValue + $0.1.primary }.joined(separator: "|")
        if groupRenderKey != key || button.image == nil {
            button.image = store.menuDensity == .iconOnly ? MenuBarGlyph.summaryImage(signal) : MenuBarGlyph.groupedImage(entries)
            groupRenderKey = key
        }
        button.toolTip = providers.map { p in
            QuotaPresentation.menuTooltip(provider: p, snapshot: store.snapshots[p], fiveHour: store.fiveHour(p),
                weekly: store.weekly(p), showRemaining: store.showRemaining, error: store.errors[p], at: store.now)
        }.joined(separator: "\n\n")
        button.setAccessibilityLabel("LLMPulse · " + (button.toolTip ?? ""))
    }

    @objc private func toggleGroup(_ sender: NSStatusBarButton) {
        if popover.isShown {
            let same = openedGroup
            popover.close(); openedProvider = nil; openedGroup = false
            if same { return }
        }
        popover.contentViewController = NSHostingController(rootView:
            LLMPulsePopover(store: store, initialProvider: nil, navigation: LLMPulsePopoverNavigation()))
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        openedGroup = true
    }

    @objc private func toggleProvider(_ sender: NSStatusBarButton) {
        let index = sender.tag
        guard LLMProvider.allCases.indices.contains(index) else { return }
        let provider = LLMProvider.allCases[index]
        if popover.isShown {
            let same = openedProvider == provider
            popover.close()
            openedProvider = nil
            openedGroup = false
            if same { return }
        }
        popover.contentViewController = NSHostingController(
            rootView: LLMPulsePopover(store: store, initialProvider: provider,
                                       navigation: LLMPulsePopoverNavigation())
        )
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        openedProvider = provider
    }
}

@main struct LLMPulseMain {
    static func main() {
        if CommandLine.arguments.contains("--test-menu-layout") {
            exit(MenuBarGlyph.verifyLayout() ? 0 : 1)
        }
        if CommandLine.arguments.contains("--claude-ingest") {
            exit(ClaudeIngest.ingest())
        }
        if CommandLine.arguments.contains("--claude-ingest-only") {
            exit(ClaudeIngest.ingest(output: false))
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        let delegate = LLMPulseDelegate()
        NSApplication.shared.delegate = delegate
        NSApplication.shared.run()
    }
}
#endif
