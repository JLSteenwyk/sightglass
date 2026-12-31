import ServiceManagement
import SwiftUI

// MARK: - Color

/// How much is left, as a state. Color always comes with words, so it never carries the meaning alone.
enum Level {
    case fine, low, critical, empty

    init(left: Double) { self = left < 1 ? .empty : left <= 10 ? .critical : left <= 25 ? .low : .fine }

    var nsColor: NSColor {
        switch self {
        case .fine: return .adaptive(light: 0x00897B, dark: 0x3CCFC0)
        case .low: return .adaptive(light: 0xAD8100, dark: 0xFFB02E)
        case .critical, .empty: return .adaptive(light: 0xC8202F, dark: 0xFF6259)
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    var warning: String? {
        switch self {
        case .fine: return nil
        case .low: return "Running low"
        case .critical: return "Nearly out"
        case .empty: return "Used up"
        }
    }
}

extension NSColor {
    /// For credits, so they never look like a plan's limits.
    static let credits = adaptive(light: 0x5468D4, dark: 0x8EA2FF)

    static func adaptive(light: UInt32, dark: UInt32) -> NSColor {
        func rgb(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) }
    }
}

// MARK: - Logos

extension ProviderID {
    /// Single-color marks, tinted like text.
    var logo: NSImage { Self.logos[self]! }

    private static let logos: [ProviderID: NSImage] = {
        // The checks run without an app bundle, from the project folder.
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("logos")
        let folder = bundled.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? URL(fileURLWithPath: "Assets/logos")
        return Dictionary(uniqueKeysWithValues: allCases.map { id in
            let image = NSImage(contentsOf: folder.appendingPathComponent("\(id.rawValue).svg")) ?? NSImage()
            image.isTemplate = true
            return (id, image)
        })
    }()
}

struct ProviderName: View {
    let id: ProviderID

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: id.logo).resizable().renderingMode(.template).frame(width: 15, height: 15).accessibilityHidden(true)
            Text(id.name).font(.system(size: 14, weight: .semibold)).fixedSize()
        }
    }
}

// MARK: - Panel

struct PanelView: View {
    @ObservedObject var store: Store
    /// Off when drawing test pictures, which can't wait for an animation.
    var animates = true
    @State var isCustomizing = false

    var body: some View {
        // Keeps the countdowns moving while the panel is open.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 0) {
                if isCustomizing {
                    CustomizeView(store: store)
                } else {
                    VStack(alignment: .leading, spacing: 22) {
                        if store.shown.isEmpty {
                            HStack {
                                Text("No services are turned on.").font(.system(size: 12)).foregroundStyle(.secondary)
                                Spacer()
                                Button("Choose…") { isCustomizing = true }.controlSize(.small)
                            }
                        }
                        ForEach(store.shown) { id in
                            ProviderView(id: id, state: store.state(id), store: store, now: context.date, animates: animates)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 18)
                    .padding(.bottom, 16)
                }
                Divider()
                PanelFooter(store: store, isCustomizing: $isCustomizing)
            }
        }
        .onDisappear { isCustomizing = false }
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PanelFooter: View {
    @ObservedObject var store: Store
    @Binding var isCustomizing: Bool

    var body: some View {
        HStack(spacing: 14) {
            Text(caption).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            if isCustomizing {
                Button("Done") { isCustomizing = false }.controlSize(.small).keyboardShortcut(.defaultAction)
            } else {
                Button { store.refreshAll() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .disabled(store.isRefreshing)
                    .help("Refresh now")
                    .accessibilityLabel("Refresh now")
                SettingsMenu(store: store, isCustomizing: $isCustomizing)
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 38)
    }

    private var caption: String {
        if isCustomizing { return "Drag to change the order" }
        if store.isRefreshing { return "Updating…" }
        guard let last = store.shown.compactMap({ store.state($0).updatedAt }).max() else { return "" }
        return "Updated at \(last.formatted(date: .omitted, time: .shortened))"
    }
}

/// Every service, on or off. Drag a row to move it; the panel and the menu bar use the same order.
struct CustomizeView: View {
    @ObservedObject var store: Store
    @State private var dragged: ProviderID?
    @State private var startIndex = 0
    @State private var distance = 0.0
    static let rowHeight = 38.0

    var body: some View {
        VStack(spacing: 0) {
            ForEach(store.order) { id in
                row(id)
                    .offset(y: dragged == id ? distance - Double(index(id) - startIndex) * Self.rowHeight : 0)
                    .zIndex(dragged == id ? 1 : 0)
            }
        }
        .padding(8)
        .coordinateSpace(name: "services")
    }

    private func index(_ id: ProviderID) -> Int { store.order.firstIndex(of: id) ?? 0 }

    private func row(_ id: ProviderID) -> some View {
        let isShown = !store.hidden.contains(id)
        return HStack(spacing: 10) {
            Toggle("Show \(id.name)", isOn: Binding(get: { isShown }, set: { store.setShown(id, $0) }))
                .toggleStyle(.checkbox).labelsHidden()
            ProviderName(id: id).opacity(isShown ? 1 : 0.45)
            Spacer()
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .frame(height: Self.rowHeight)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(dragged == id ? 0.1 : 0)))
        .contentShape(Rectangle())
        .gesture(drag(id))
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Move \(id.name) up") { store.move(id, to: index(id) - 1) }
        .accessibilityAction(named: "Move \(id.name) down") { store.move(id, to: index(id) + 1) }
    }

    private func drag(_ id: ProviderID) -> some Gesture {
        // Measured against the list, because the row itself moves while it's dragged.
        DragGesture(minimumDistance: 3, coordinateSpace: .named("services"))
            .onChanged { value in
                if dragged != id {
                    dragged = id
                    startIndex = index(id)
                }
                // Stops at the ends of the list.
                let top = -Double(startIndex) * Self.rowHeight, bottom = Double(store.order.count - 1 - startIndex) * Self.rowHeight
                distance = min(max(value.translation.height, top), bottom)
                let target = startIndex + Int((distance / Self.rowHeight).rounded())
                if target != index(id) { withAnimation(.snappy(duration: 0.18)) { store.move(id, to: target) } }
            }
            .onEnded { _ in withAnimation(.snappy(duration: 0.18)) { dragged = nil; distance = 0 } }
    }
}

struct ProviderView: View {
    let id: ProviderID
    let state: ProviderState
    let store: Store
    let now: Date
    let animates: Bool
    @State var isAddingKey = false

    var body: some View {
        if isAddingKey {
            KeyEntry(id: id, store: store, isShown: $isAddingKey)
        } else if state.isSigningIn {
            row("Finish signing in using the Terminal window that opened.") {
                Button("Cancel") { store.cancelSignIn(id) }
            }
        } else {
            switch state.status {
            case .ready(let usage):
                VStack(alignment: .leading, spacing: 10) {
                    UsageView(id: id, usage: usage, now: now, animates: animates)
                    if let problem = state.refreshProblem, let at = state.updatedAt {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(problem) This reading is from \(at.formatted(date: .omitted, time: .shortened)).")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            retryButton
                            signInButton("Sign In…")
                        }
                        .controlSize(.small)
                    }
                }
            case .loading:
                VStack(alignment: .leading, spacing: 10) {
                    row("Reading your limits…") {}
                    LevelGauge(left: 0, color: .secondary, animates: false)
                }
            case .notInstalled:
                row("Its command-line tool isn't on this Mac.") {
                    Link("Get It", destination: id.installURL).font(.system(size: 11)).foregroundStyle(Level.fine.color)
                }
            case .signedOut:
                row(id.usesKey ? "Add a key to see your balance." : "Signed out") { signInButton(id.usesKey ? "Add Key…" : "Sign In…") }
            case .noSubscription where id.usesKey:
                row("No credits yet", link: ("Buy credits", id.plansURL)) { signInButton("Change Key…") }
            case .noSubscription(let plan):
                row(plan == "API key" ? "No subscription, only an API key" : "No subscription",
                    link: ("See plans", id.plansURL)) { signInButton("Switch Account…") }
            case .failed(let reason):
                row(reason) {
                    retryButton
                    signInButton("Sign In…")
                }
            }
        }
    }

    /// One quiet row for a service with nothing to measure.
    private func row(_ detail: String, link: (String, URL)? = nil, @ViewBuilder actions: () -> some View) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                ProviderName(id: id)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let link { Link(link.0, destination: link.1).foregroundStyle(Level.fine.color) }
                }
                .font(.system(size: 11))
            }
            Spacer(minLength: 8)
            actions().controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var retryButton: some View {
        Button { store.refresh(id) } label: { Image(systemName: "arrow.clockwise") }
            .help("Try again")
            .accessibilityLabel("Try \(id.name) again")
    }

    private func signInButton(_ title: String) -> some View {
        Button(id.usesKey && title == "Sign In…" ? "Change Key…" : title) {
            if id.usesKey { isAddingKey = true } else { store.signIn(id) }
        }
        .fixedSize()
    }
}

struct KeyEntry: View {
    let id: ProviderID
    let store: Store
    @Binding var isShown: Bool
    @State private var key = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProviderName(id: id)
            SecureField("Paste your key", text: $key).textFieldStyle(.roundedBorder).focused($isFocused).onSubmit(save)
                .accessibilityLabel("\(id.name) key")
            Text("Use a read-only management key: it can't spend credits or change your account. It's kept in your Keychain and sent only to \(id.name).")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Link("Get a key", destination: id.installURL).font(.system(size: 11)).foregroundStyle(Level.fine.color)
                Spacer()
                Button("Cancel") { isShown = false }
                Button("Save", action: save).disabled(trimmed.isEmpty)
            }
            .controlSize(.small)
        }
        .onAppear { isFocused = true }
        .onDisappear { key = "" }
    }

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard !trimmed.isEmpty else { return }
        store.saveKey(trimmed, for: id)
        isShown = false
    }
}

// MARK: - Usage

/// The tightest limit gets the big number and the gauge. The rest follow as slim rows.
/// Once the plan runs out and credits take over, the credits get the big number, and coins replace
/// the gauge. Services with no plan only ever have credits.
struct UsageView: View {
    let id: ProviderID
    let usage: Usage
    let now: Date
    let animates: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let main = usage.headline, credits = usage.creditsInUse
            if main != nil || credits != nil {
                let level = credits?.isEmpty == true ? .empty : main.map { Level(left: $0.leftPercent) } ?? .fine
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .lastTextBaseline, spacing: 0) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                ProviderName(id: id)
                                if let plan = usage.plan {
                                    Text(plan).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            HStack(spacing: 6) {
                                Text(main?.label ?? "Pay as you go").foregroundStyle(.secondary)
                                if let warning = level.warning {
                                    HStack(spacing: 3) {
                                        if credits == nil || credits?.isEmpty == true { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(level.color) }
                                        Text(warning)
                                    }
                                }
                            }
                            .font(.system(size: 11))
                        }
                        Spacer(minLength: 8)
                        if let credits {
                            if let figure = credits.figure() { bigNumber(figure, credits.unit, size: 26, spacing: 4) } else {
                                Text("On credits").font(.system(size: 20, weight: .semibold, design: .rounded)).fixedSize()
                            }
                        } else if let main, !main.isReported {
                            Text("Not reported").font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(.secondary).fixedSize()
                                .help("\(id.name)'s tool left out how much you've used.")
                        } else if let main {
                            bigNumber("\(Int(main.leftPercent.rounded(.down)))", "% left", size: 32, spacing: 1)
                        }
                    }
                    if let credits {
                        if let share = credits.share { Coins(share: share, color: credits.isEmpty ? level.color : Color(nsColor: .credits), animates: animates) }
                    } else if let main {
                        LevelGauge(left: main.isReported ? main.leftPercent : 0, color: main.isReported ? level.color : .secondary, animates: animates)
                    }
                    if let main {
                        HStack {
                            if let date = main.resetsAt {
                                Text("Resets in \(countdown(to: date, from: now))")
                                Spacer()
                                Text(resetMoment(date)).foregroundStyle(.secondary)
                            } else if let text = main.resetText {
                                Text("Resets \(text)")
                            } else if id == .nexus {
                                let isOn = UserDefaults.standard.bool(forKey: API.nexusResetsKey)
                                Text(isOn ? "Reset times aren't available right now" : "Nexus's tool doesn't report reset times").foregroundStyle(.secondary)
                                    .help(isOn ? "" : "You can turn them on under Advanced in the gear menu.")
                            }
                        }
                        .font(.system(size: 11)).monospacedDigit()
                    }
                }
                .accessibilityElement(children: .combine)

                ForEach(usage.windows.filter { $0.id != main?.id }) { window in
                    SlimRow(window: window, showsReset: window.resetsAt != main?.resetsAt, now: now)
                }
            }
            extras
        }
    }

    private func bigNumber(_ figure: String, _ unit: String, size: Double, spacing: Double) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: spacing) {
            Text(figure).font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit().kerning(-0.5)
            Text(unit).font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
        }
        .fixedSize()
    }

    @ViewBuilder private var extras: some View {
        if usage.credits != nil || id.creditsURL != nil || usage.bankedResets != nil {
            // Side by side when both fit, otherwise one above the other.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) { creditsNote; Spacer(minLength: 12); resetsNote }
                VStack(alignment: .leading, spacing: 8) { creditsNote; resetsNote }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private var creditsNote: some View {
        // Already the big number once they're in use.
        let balance = usage.creditsInUse == nil ? usage.credits : nil
        return HStack(spacing: 6) {
            if let balance, let figure = balance.figure() { Text("\(figure) \(balance.unit)") }
            if let url = id.creditsURL {
                Link(balance == nil ? "Buy credits" : "Buy more", destination: url).foregroundStyle(Level.fine.color)
                    .accessibilityLabel("Buy \(id.name) credits")
            }
        }
        .fixedSize()
    }

    @ViewBuilder private var resetsNote: some View {
        if let resets = usage.bankedResets {
            HStack(spacing: 6) {
                if resets > 0 { Image(systemName: "arrow.counterclockwise.circle.fill").foregroundStyle(Level.fine.color) }
                Text(earlyResets(resets)).foregroundStyle(resets > 0 ? .primary : .secondary)
            }
            .fixedSize()
        }
    }

    private func earlyResets(_ count: Int) -> String {
        guard count > 0 else { return "No early resets" }
        let text = "\(count) early reset\(count == 1 ? "" : "s")"
        guard let expiry = usage.bankedResetExpiry else { return text }
        return "\(text), use by \(expiry.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private func resetMoment(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }
}

struct SlimRow: View {
    let window: UsageWindow
    let showsReset: Bool
    let now: Date

    var body: some View {
        let color = Level(left: window.leftPercent).color
        HStack(spacing: 8) {
            Text(window.label).lineLimit(1)
            if showsReset, let date = window.resetsAt {
                Text("resets in \(countdown(to: date, from: now))").foregroundStyle(.secondary).fixedSize()
            }
            Spacer(minLength: 8)
            Capsule().fill(color.opacity(0.22))
                .overlay(alignment: .leading) {
                    Capsule().fill(color).frame(width: window.leftPercent > 0 ? max(4, 40 * window.leftPercent / 100) : 0)
                }
                .frame(width: 40, height: 4)
            Text(percentText(window.leftPercent)).frame(width: 34, alignment: .trailing)
        }
        .font(.system(size: 11)).monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.label), \(percentText(window.leftPercent)) left")
    }
}

/// A row of ticks, lit up to the level that's left. It fills when the panel opens.
struct LevelGauge: View {
    let left: Double
    let color: Color
    let animates: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filled = false

    var body: some View {
        let shown = filled || !animates || reduceMotion
        Ticks().fill(color.opacity(0.2))
            .overlay {
                GeometryReader { geometry in
                    Ticks().fill(color).mask(alignment: .leading) {
                        // The mask cuts through a tick, so the edge is exact rather than rounded to a tick.
                        Rectangle().frame(width: shown && left > 0 ? max(3, geometry.size.width * left / 100) : 0)
                    }
                }
            }
            .frame(height: 18)
            .animation(animates && !reduceMotion ? .spring(duration: 0.7, bounce: 0.15) : nil, value: shown)
            .animation(animates && !reduceMotion ? .spring(duration: 0.5) : nil, value: left)
            .onAppear { filled = true }
            .onDisappear { filled = false }
            .accessibilityHidden(true)
    }

    struct Ticks: Shape {
        static let count = 40
        func path(in rect: CGRect) -> Path {
            let gap = 3.0, width = (rect.width - gap * Double(Self.count - 1)) / Double(Self.count)
            return Path { path in
                for i in 0..<Self.count {
                    path.addRoundedRect(in: CGRect(x: rect.minX + Double(i) * (width + gap), y: rect.minY, width: width, height: rect.height),
                                        cornerSize: CGSize(width: width / 2, height: width / 2), style: .continuous)
                }
            }
        }
    }
}

/// A row of coins that go out as credits are spent. The last one lit dims before it goes.
struct Coins: View {
    let share: Double
    let color: Color
    let animates: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filled = false

    /// How lit each coin is, from 0 to 1. The first stays lit until the credits are gone.
    static func lit(_ share: Double) -> [Double] {
        (0..<Credits.coinCount).map { $0 == 0 && share > 0 ? 1 : min(1, max(0, share * Double(Credits.coinCount) - Double($0))) }
    }

    var body: some View {
        let moves = animates && !reduceMotion, lit = Self.lit(filled || !moves ? share : 0)
        HStack(spacing: 0) {
            ForEach(lit.indices, id: \.self) { index in
                if index > 0 { Spacer(minLength: 0) }
                Circle().fill(color).opacity(0.2 + 0.8 * lit[index]).frame(width: 10, height: 10)
                    .animation(moves ? .easeOut(duration: 0.25).delay(0.025 * Double(index)) : nil, value: lit[index])
            }
        }
        .frame(height: 18)
        .onAppear { filled = true }
        .onDisappear { filled = false }
        .accessibilityHidden(true)
    }
}

// MARK: - Settings

struct SettingsMenu: View {
    @ObservedObject var store: Store
    @Binding var isCustomizing: Bool
    @AppStorage("showPercentages") private var showPercentages = true
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Menu {
            Button("Customize Services…") { isCustomizing = true }
            Divider()
            Toggle("Show Percentages in Menu Bar", isOn: $showPercentages)
            Toggle("Open at Login", isOn: Binding(get: { opensAtLogin }, set: setOpensAtLogin))
            if showsNexusResets || hasKey {
                Menu("Advanced") {
                    if showsNexusResets { Toggle("Show Nexus Reset Times…", isOn: Binding(get: { nexusResets }, set: setNexusResets)) }
                    if hasKey { Button("Remove OpenRouter Key") { store.removeKey(.openrouter) } }
                }
            }
            Divider()
            Button("Quit \(appName)") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Settings")
    }

    @AppStorage(API.nexusResetsKey) private var nexusResets = false

    /// Only for people who use Nexus.
    private var showsNexusResets: Bool {
        if nexusResets { return true }
        if case .ready = store.state(.nexus).status { return store.shown.contains(.nexus) }
        return false
    }

    private var hasKey: Bool { ![.signedOut, .loading].contains(store.state(.openrouter).status) }

    private func setNexusResets(_ isOn: Bool) {
        if isOn {
            let alert = NSAlert()
            alert.messageText = "Show Nexus reset times?"
            alert.informativeText = "Nexus's own tool doesn't report them. If you turn this on, \(appName) gets your Nexus key from that tool at each check and uses it, with your account's email address, to ask Fireworks. Both are sent only to Fireworks, and the key isn't saved."
            alert.addButton(withTitle: "Turn On")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        store.setNexusResets(isOn)
    }

    private func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Open at Login"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}

// MARK: - Menu bar

struct MenuBarReading: Equatable {
    var id: ProviderID
    /// nil when the service didn't say.
    var left: Double?
    /// Set when the plan has run out and credits have taken over.
    var credits: Credits? = nil

    var number: String { credits?.shortText() ?? left.map { "\(Int($0.rounded(.down)))" } ?? "–" }

    var summary: String {
        guard let credits else { return left.map { "\(id.name) \(percentText($0)) left" } ?? "\(id.name) didn't report how much is left" }
        return credits.figure().map { "\(id.name) \($0) \(credits.unit) left" } ?? "\(id.name) on credits"
    }

    /// Credits still work, so running on them isn't a warning until they're gone.
    var level: Level { credits.map { $0.isEmpty ? .empty : .fine } ?? left.map(Level.init) ?? .fine }
}

/// Only services with a reading appear.
@MainActor
func menuBarReadings(_ store: Store) -> [MenuBarReading] {
    store.shown.compactMap { id in
        guard case .ready(let usage) = store.state(id).status, usage.headline != nil || usage.credits != nil else { return nil }
        let left = usage.headline.map { $0.isReported ? $0.leftPercent : nil } ?? 0
        return MenuBarReading(id: id, left: left, credits: usage.creditsInUse)
    }
}

private func menuBarColor(_ reading: MenuBarReading) -> NSColor {
    reading.level == .fine ? .labelColor : reading.level.nsColor
}

/// Each service's logo over a small level bar, with the number beside it if wanted. On credits, coins replace the bar.
func menuBarImage(_ readings: [MenuBarReading], showsNumbers: Bool) -> NSImage {
    let markWidth = 14.0, numberGap = 3.0, serviceGap = 8.0
    func number(_ r: MenuBarReading) -> NSAttributedString {
        NSAttributedString(string: r.number,
                           attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: menuBarColor(r)])
    }
    let widths = readings.map { markWidth + (showsNumbers ? numberGap + ceil(number($0).size().width) : 0) }
    let size = NSSize(width: widths.reduce(0, +) + serviceGap * Double(max(0, readings.count - 1)), height: 18)

    // Drawn on demand, so it picks up the right colors on each display.
    let image = NSImage(size: size, flipped: false) { _ in
        guard let context = NSGraphicsContext.current?.cgContext else { return false }
        var x = 0.0
        for (reading, width) in zip(readings, widths) {
            let color = menuBarColor(reading)
            let logo = NSRect(x: x + 0.5, y: 4.5, width: 13, height: 13)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            reading.id.logo.draw(in: logo)
            NSColor.labelColor.setFill()
            logo.fill(using: .sourceAtop) // recolors the logo and nothing around it
            context.endTransparencyLayer()

            let track = NSRect(x: x, y: 0.5, width: markWidth, height: 2.5)
            if reading.credits != nil {
                color.setFill() // not the credits color, which can vanish into a menu bar tinted by the wallpaper
                for dot in 0..<3 { NSBezierPath(ovalIn: NSRect(x: x + Double(dot) * 5.75, y: track.minY, width: 2.5, height: 2.5)).fill() }
            } else {
                color.withAlphaComponent(0.35).setFill()
                NSBezierPath(roundedRect: track, xRadius: 1.25, yRadius: 1.25).fill()
                if let left = reading.left, left > 0 {
                    color.setFill()
                    NSBezierPath(roundedRect: NSRect(x: x, y: track.minY, width: max(2.5, markWidth * left / 100), height: track.height),
                                 xRadius: 1.25, yRadius: 1.25).fill()
                }
            }
            if showsNumbers {
                let text = number(reading)
                text.draw(at: NSPoint(x: x + markWidth + numberGap, y: 9 - text.size().height / 2))
            }
            x += width + serviceGap
        }
        return true
    }
    // A template lets macOS tint it; that would erase the warning colors, so only when there are none.
    image.isTemplate = readings.allSatisfy { $0.level == .fine }
    return image
}
