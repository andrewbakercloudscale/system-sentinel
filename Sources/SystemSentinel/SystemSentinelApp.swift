import AppKit
import ApplicationServices
import SentinelCore
import ServiceManagement
import SwiftUI
import UserNotifications

@main
struct SystemSentinelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = Model()
    @ObservedObject private var bar = MenuBarState.shared
    @ObservedObject private var blink = PlugInBlink.shared

    init() {
        // macOS's own tooltips (left in menus and popovers) wait about a second and a half.
        UserDefaults.standard.set(200, forKey: "NSInitialToolTipDelay")
        // Before anything else: the watchdog process never gets further, and a second copy
        // leaves straight away.
        Watchdog.runIfAsked()
        UpdateCheckCLI.runIfAsked()
        #if DEBUG
        if !CommandLine.arguments.contains("--net-pdf-demo") { SingleInstance.claim() }
        #else
        SingleInstance.claim()
        #endif
        Managed.apply()
        SelfGuard.start()
        MenuBarState.placeRight()
        // Before Model reads any settings.
        Migration.fromCPUSentinel()
    }

    var body: some Scene {
        // Set only on a real change: SwiftUI writes the binding back on every update, and a
        // @Published that fires on each write keeps the scene updating forever.
        MenuBarExtra(isInserted: Binding(get: { bar.inserted }, set: { if bar.inserted != $0 { bar.inserted = $0 } })) {
            MenuView(model: model)
        } label: {
            // The menu bar draws SwiftUI images as monochrome templates, so the colour has to
            // be baked into a non-template NSImage.
            Image(nsImage: menuIcon)
            if let t = model.menuBarText { Text(t).monospacedDigit() }
        }
        .menuBarExtraStyle(.window)
    }

    private var menuIcon: NSImage {
        // About to run out: a red plug, flashing, above every other warning.
        if blink.active { return Self.plugIcon(lit: blink.lit) }
        let alert = model.level == .alert
        let h = model.health
        // The colour is the whole Mac's health. The glyph names the worst risk (red before
        // amber, then CPU, GPU, memory, disk, heat, battery); all green, it matches the figure
        // beside it, so a green chip next to watts does not read as a CPU figure.
        return Self.menuIcon(alert: alert, rag: h.rag, update: model.update != nil,
                             symbol: h.reasons.first?.symbol ?? model.menuBarGlyph)
    }

    /// Green under 40% of the Mac over the last minute, amber to 70%, red above or when
    /// something is flagged.
    static func color(_ rag: LoadRAG) -> NSColor {
        switch rag {
        case .green: NSColor(srgbRed: 0.13, green: 0.63, blue: 0.33, alpha: 1)
        case .amber: NSColor(srgbRed: 0.93, green: 0.58, blue: 0.05, alpha: 1)
        case .red: NSColor(srgbRed: 0.86, green: 0.15, blue: 0.15, alpha: 1)
        }
    }

    /// A red badge with a white plug, or a red outline with a red plug on the off beat, so it
    /// flashes without the icon's width changing.
    @MainActor private static var plugIcons: [Bool: NSImage] = [:]

    @MainActor static func plugIcon(lit: Bool) -> NSImage {
        if let hit = plugIcons[lit] { return hit }
        let img = drawPlugIcon(lit: lit)
        plugIcons[lit] = img
        return img
    }

    private static func drawPlugIcon(lit: Bool) -> NSImage {
        let red = color(.red)
        let glyph = NSImage(systemSymbolName: "powerplug.fill", accessibilityDescription: "Plug in")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [lit ? .white : red])))
        let img = NSImage(size: NSSize(width: 24, height: 18), flipped: false) { rect in
            let badge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 5, yRadius: 5)
            if lit { red.setFill(); badge.fill() } else { red.setStroke(); badge.lineWidth = 1.5; badge.stroke() }
            if let g = glyph {
                g.draw(in: NSRect(x: (rect.width - g.size.width) / 2, y: (rect.height - g.size.height) / 2,
                                  width: g.size.width, height: g.size.height))
            }
            return true
        }
        img.isTemplate = false
        img.accessibilityDescription = "Battery about to run out: plug in"
        return img
    }

    /// A solid coloured badge with a white chip glyph (a warning triangle when something is
    /// flagged): readable on light and dark menu bars, which a thin coloured outline symbol was not.
    /// The few icons there are, drawn once each: the menu bar asks on every model change.
    @MainActor private static var iconCache: [String: NSImage] = [:]

    @MainActor static func menuIcon(alert: Bool, rag: LoadRAG? = nil, update: Bool = false, symbol: String? = nil) -> NSImage {
        let key = "\(alert)|\(String(describing: rag))|\(update)|\(symbol ?? "")"
        if let hit = iconCache[key] { return hit }
        let img = drawMenuIcon(alert: alert, rag: rag, update: update, symbol: symbol)
        iconCache[key] = img
        return img
    }

    private static func drawMenuIcon(alert: Bool, rag: LoadRAG?, update: Bool, symbol: String?) -> NSImage {
        // A blue dot on the top right corner while an update is waiting.
        let size = NSSize(width: update ? 28 : 24, height: 18)
        let fill = color(rag ?? (alert ? .red : .green))
        let glyph = NSImage(systemSymbolName: alert ? "exclamationmark.triangle.fill" : (symbol ?? "cpu"), accessibilityDescription: "System Sentinel")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white])))
        let img = NSImage(size: size, flipped: false) { rect in
            let badge = NSRect(x: 0, y: 0, width: 24, height: 18)
            fill.setFill()
            NSBezierPath(roundedRect: badge.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5).fill()
            if let g = glyph {
                let r = NSRect(x: (badge.width - g.size.width) / 2, y: (badge.height - g.size.height) / 2,
                               width: g.size.width, height: g.size.height)
                g.draw(in: r)
            }
            if update {
                let dot = NSBezierPath(ovalIn: NSRect(x: rect.width - 10, y: rect.height - 10, width: 9, height: 9))
                NSColor.white.setFill(); dot.fill()
                NSColor(srgbRed: 0.15, green: 0.39, blue: 0.92, alpha: 1).setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.width - 9, y: rect.height - 9, width: 7, height: 7)).fill()
            }
            return true
        }
        img.isTemplate = false
        img.accessibilityDescription = "System Sentinel"
        return img
    }
}

struct MenuView: View {
    @ObservedObject var model: Model
    @AppStorage(Look.key) private var look = Look.system.rawValue
    private var dazzle: Bool { look == Look.dazzle.rawValue }
    @Environment(\.colorScheme) private var colorScheme
    /// Opens where it was left, across relaunches; Checkup only the first time.
    @State var tab: Tab = MenuView.lastTab
    /// Snapshots pick the page inside a tab rather than using the remembered one.
    var forcedPage: String?
    /// Snapshots render the whole page instead of a scrolling window.
    var fullLength = false
    /// Shown in the movable window rather than under the menu bar icon.
    var inWindow = false
    @StateObject private var tips = TipCenter()
    /// True for a frame after a tab click: the tab lights up at once and its page, which can
    /// take a moment to build, follows on the next frame.
    @State private var switching = false
    @State private var headerTwoRows = false
    @State private var headerNeeds: CGFloat = 0
    @State private var headerHas: CGFloat = 0

    static let width: CGFloat = 660

    /// Saved by title, not position, so reordering the tabs never reopens the wrong one.
    static var lastTab: Tab {
        let saved = UserDefaults.standard.string(forKey: "lastTab")
        return saved.flatMap(Tab.named)?.tab ?? .checkup
    }
    /// The About button and version line when a newer release is out.
    static let updateColor = Color(hex: "#ea580c")
    /// Fixed, so switching tabs never resizes the window (a resize made the menu jump).
    static let contentHeight: CGFloat = 560

    /// The header's amber and red reasons, on the tab that explains each one: the worst colour
    /// wins, and the reasons are joined for the hover text.
    static func tabWarnings(_ health: HealthRAG) -> [Tab: (rag: LoadRAG, why: String)] {
        var out: [Tab: (rag: LoadRAG, why: String)] = [:]
        for r in health.reasons {
            let t = HealthChip.tab(for: r.symbol)
            let text = r.text.prefix(1).uppercased() + r.text.dropFirst()
            if let w = out[t] {
                out[t] = (w.rag == .red || r.rag == .red ? .red : .amber, w.why + ", " + r.text)
            } else {
                out[t] = (r.rag, String(text))
            }
        }
        return out
    }

    /// Leaving Settings with unsaved changes asks first: save them, throw them away, or stay.
    private func leave(to next: Tab) {
        guard next != tab else { return }
        guard tab == .settings, !fullLength, let edits = model.settingsEdits, edits != SettingsDraft(model) else {
            tab = next; return
        }
        Confirm.ask(ConfirmRequest(
            surface: "main", symbol: "pencil.circle.fill", tint: Tab.settings.color,
            title: "Save your settings changes?",
            message: "You changed settings on this tab but have not saved them. They only take effect once saved.",
            confirm: .init(title: "Save") {
                model.settingsEdits?.apply(to: model)
                model.settingsEdits = nil
                model.lastAction = "Settings saved"
                tab = next
            },
            others: [.init(title: "Discard changes", destructive: true) {
                model.settingsEdits = nil
                tab = next
            }]))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            TabBar(selection: Binding(get: { tab }, set: { leave(to: $0) }), badges: [.events: model.flagged.count, .checkup: model.attention().count],
                   unsaved: model.settingsEdits.map { $0 != SettingsDraft(model) } == true ? [.settings] : [],
                   warnings: Self.tabWarnings(model.health))
                .onChange(of: tab) { _, t in
                    guard !fullLength else { return }
                    UserDefaults.standard.set(t.title, forKey: "lastTab")
                    switching = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                        Activity.set("drawing the \(t.title) tab")
                        switching = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if Activity.current?.hasPrefix("drawing") == true { Activity.set(nil) } }
                    }
                }
                .onChange(of: model.goTab) { _, t in
                    guard let t, let to = Tab.named(t) else { return }
                    if let page = to.page { UserDefaults.standard.set(page, forKey: to.tab.pageKey) }
                    leave(to: to.tab)
                    DispatchQueue.main.async { model.goTab = nil }
                }
            Group {
                if fullLength {
                    banners
                    page
                } else {
                    // Banners scroll with the page: a window that changes height while open
                    // can make AppKit abort mid-layout.
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            // Lazy only on Processes, whose bar pins; elsewhere scrollTo needs every card built.
                            if switching {
                                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 40)
                            } else if tab == .processes {
                                LazyVStack(spacing: 10, pinnedViews: [.sectionHeaders]) { banners; page }.padding(.trailing, 2)
                            } else {
                                VStack(spacing: 10) { banners; page }.padding(.trailing, 2)
                            }
                        }
                            // In the window the page takes whatever height the window is dragged to.
                            .frame(minHeight: inWindow ? 300 : Self.contentHeight, maxHeight: inWindow ? .infinity : Self.contentHeight)
                            .onChange(of: model.focus) { _, card in
                                guard let card else { return }
                                let id = String(card.split(separator: ":").first ?? "")
                                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(id, anchor: .top) }
                                // Cleared after the card has picked its view, so the same button works again.
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.focus = nil }
                            }
                    }
                }
            }
            .overlay(alignment: .top) {
                if let t = model.toast, t.surface == "main" { ToastView(toast: t) { model.toast = nil }.padding(.top, 6) }
            }
            .animation(.spring(duration: 0.3), value: model.toast)
            footer
        }
        .padding(14)
        .background { if dazzle { DazzleBackdrop() } }
        // Dazzle is always dark underneath, whatever the window was given.
        .environment(\.colorScheme, dazzle ? .dark : colorScheme)
        // The panel is fixed; the window fills whatever size it is dragged to. Never narrower than
        // the panel: the Processes columns are laid out for at least that width.
        .frame(minWidth: Self.width, maxWidth: inWindow ? .infinity : Self.width,
               maxHeight: inWindow ? .infinity : nil, alignment: .top)
        .tipsAndConfirmations(tips, surface: "main")
        // ⌘C copies the tab being shown here.
        .onAppear { if !fullLength { TabCopy.install(model); TabCopy.showing(tab, inWindow: inWindow) } }
        .onChange(of: tab) { _, t in if !fullLength { TabCopy.showing(t, inWindow: inWindow) } }
    }

    /// One row when everything fits; otherwise the figures move to a second row, so nothing
    /// is squeezed or wrapped. The choice is sticky: the figures change width every second, and a
    /// header flipping between one and two rows moved the page under the reader's scroll.
    private var header: some View {
        Group {
            if headerTwoRows {
                VStack(alignment: .leading, spacing: 8) {
                    // A long health chip ("Battery 12%, charger cannot keep up") beside the title can
                    // be wider than the window, which pushed the page off both edges: it goes under.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { titleBlock; Spacer(minLength: 8); status }
                        VStack(alignment: .leading, spacing: 8) { titleBlock; HStack(spacing: 10) { status; Spacer(minLength: 0) } }
                    }
                    HStack(spacing: 8) { Spacer(minLength: 0); figures }
                }
            } else {
                HStack(spacing: 10) { titleBlock; Spacer(minLength: 8); status; figures }
            }
        }
        // minWidth 0: without it the frame took the one-row header's own width, so a health chip
        // that grew ("Battery 79%, charger not keeping up") widened the frame with it, the
        // measured width always matched what was needed, it never went to two rows, and the
        // whole window was pushed off both edges.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        // The width one row needs, measured off screen, against the width there is.
        .background(alignment: .topLeading) {
            HStack(spacing: 10) { titleBlock; Spacer().frame(width: 8); status; figures }
                .fixedSize().hidden().allowsHitTesting(false).accessibilityHidden(true)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerNeeds = $0; placeHeader() }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerHas = $0; placeHeader() }
    }

    /// Two rows as soon as one would not fit; back to one only with room to spare (60 pt), so a
    /// figure growing by a digit never flips it back and forth.
    private func placeHeader() {
        guard headerHas > 0, headerNeeds > 0 else { return }
        if !headerTwoRows, headerNeeds > headerHas { headerTwoRows = true }
        else if headerTwoRows, headerNeeds < headerHas - 60 { headerTwoRows = false }
    }

    private var titleBlock: some View {
            Button { AboutWindow.show(model) } label: {
                HStack(spacing: 10) {
                    SymbolTile(symbol: "cpu", color: Color(hex: "#dc2626"), size: 28)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            Text("System Sentinel").font(.headline).dazzleText(dazzle)
                            ManagedBadge()
                        }
                        if let rel = model.update {
                            Text("v\(Model.appVersion) is out of date  ·  v\(rel.version) is out").font(.caption.weight(.semibold)).foregroundStyle(Self.updateColor)
                        } else {
                            Text("v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")  ·  \(Int(model.cores)) cores").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip(Managed.isManaged ? "About System Sentinel: who manages it, version and updates" : "About System Sentinel: version, updates and who made it")
            .fixedSize()
    }

    @ViewBuilder private var status: some View {
            HealthChip(health: model.health) { t in
                model.goTab = t.title
                // Runaways are listed at the top of Processes: scroll there even if already open.
                if t == .processes, !model.flagged.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { model.focus = "runaway" }
                }
            }
            .fixedSize()
            SnoozeButton()
    }

    @ViewBuilder private var figures: some View {
            let shown = Set(model.headerChips.split(separator: ",").map(String.init))
            if shown.contains("cpu") {
                LoadPill(name: "CPU", load: model.machineLoad, tip: "CPU: share of all \(Int(model.cores)) cores in use right now. Click to see which processes are using it.") {
                    // Processes, busiest right now at the top.
                    UserDefaults.standard.set("Now", forKey: "processSort")
                    model.goTab = Tab.processes.title
                }
            }
            if shown.contains("gpu"), let gpu = model.gpu {
                    LoadPill(name: "GPU", load: gpu, tip: "GPU: how busy the graphics chip is right now. Click to see which apps are drawing with it.") {
                        model.goTab = "Now"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { model.focus = "graphics" }
                    }
            }
            if shown.contains("power"), let w = model.battery?.watts {
                HeaderPill(text: String(format: "%.1f W", w), color: HeaderPill.power(w, alertAt: model.heatWatts),
                           tip: String(format: "Power: the whole Mac is drawing %.1f W. Green under %.0f W, amber from there, red at your heat alert's %.0f W. Click for what uses it.", w, model.heatWatts * 0.6, model.heatWatts)) {
                    model.goTab = Tab.battery.title
                }
            }
            if shown.contains("memory"), let m = model.memory, m.total > 0 {
                HeaderPill(text: "Memory \(Int((Double(m.used) / Double(m.total) * 100).rounded()))%",
                           color: m.pressure == .normal ? HeaderPill.green : m.pressure == .warning ? HeaderPill.amber : HeaderPill.red,
                           tip: "Memory: share in use. The colour is macOS's memory pressure, now \(m.pressure.label.lowercased()). Click for what holds it.") {
                    model.goTab = Tab.memory.title
                }
            }
            if shown.contains("temp"), let c = model.chipTemp.flatMap({ $0.cpu ?? $0.die }) {
                HeaderPill(text: String(format: "%.0f°C", c), color: HeaderPill.temp(c),
                           tip: "Temperature: the hottest CPU core. Green under 70°C, amber to 90°C, red above.") {
                    model.goTab = "Now"
                }
            }
    }

    @ViewBuilder
    private var banners: some View {
        CrashBanner(model: model)
        if let rel = model.update { UpdateBanner(model: model, rel: rel) }
        if Model.snapshotDir == nil { PermissionsGate(permissions: model.permissions) }
    }

    private var page: some View { TabContent(model: model, tab: tab, forcedPage: forcedPage) }

    private var footer: some View {
        HStack(spacing: 8) {
            if let err = model.lastError {
                Label(err, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(Theme.heat(100)).lineLimit(1)
            } else if let msg = model.lastAction {
                Label(msg, systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if !inWindow {
                FooterButton(title: "Window", symbol: "macwindow.on.rectangle", color: Theme.trends) {
                    PopOut.show(model)
                }
                .tip("Open in a window you can move, resize to any size and keep open. From any app: Control Option Command S (⌃⌥⌘S)")
            }
            if let rel = model.update {
                FooterButton(title: "About: v\(rel.version) is out", symbol: "arrow.down.circle.fill", color: Self.updateColor, attention: true) {
                    AboutWindow.show(model)
                }
                .tip("You are on v\(Model.appVersion), an old version. Open About to install v\(rel.version)")
            } else {
                FooterButton(title: "About", symbol: "info.circle", color: Tab.overview.color) {
                    AboutWindow.show(model)
                }
                .tip("Version, updates, links and who made it")
            }
            FooterButton(title: "Help", symbol: "questionmark.circle", color: Tab.memory.color) {
                NSWorkspace.shared.open(AboutView.guide)
            }
            .keyboardShortcut("?", modifiers: .command)
            .contextMenu {
                Button("User guide") { NSWorkspace.shared.open(AboutView.guide) }
                Button("Welcome tour") { WelcomeWindow.show(model) }
                Divider()
                Button("Save privacy profile for IT (MDM)…") { PrivacyProfileSaver.save() }
            }
            .tip("The user guide on cloudscale.consulting: every screen explained, with pictures (Cmd ?). Right-click for the welcome tour, or the privacy profile for your IT team (MDM)")
            FooterButton(title: "Share", symbol: "square.and.arrow.up", color: Tab.network.color) {
                ShareApp.show()
            }
            .tip("Share with a friend: an install message by Messages, Mail, WhatsApp, AirDrop and more")
            FooterButton(title: "PDF", symbol: "doc.richtext", color: Tab.storage.color) {
                TabPDF.save(model, tab: tab)
            }
            .tip("Save this tab as a PDF, all of it, not just the part on screen. You pick where")
            FooterButton(title: "Activity Monitor", symbol: "waveform.path.ecg", color: Tab.battery.color) {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
            FooterButton(title: "Quit", symbol: "power", color: Theme.heat(100)) {
                Confirm.ask("Quit System Sentinel?", "Watching stops until you open it again.", symbol: "power.circle.fill",
                            points: ["No alerts, rules or automatic clean-up while it is closed.", "Its history is saved first."],
                            undo: "Open System Sentinel again (it also starts at login, if set).", button: "Quit") { Self.quitApp(model) }
            }
        }
    }

    static func quitApp(_ model: Model) {
                model.sentinel.dailyUsage.save()
                model.sentinel.recentUsage.save()
                model.powerHistory.save()
                model.memoryHistory.save()
                model.energyUsage.save()
                NSApplication.shared.terminate(nil)
    }
}

/// One tab's page, below the tab bar: in the panel, in snapshots and in the tab's PDF.
struct TabContent: View {
    @ObservedObject var model: Model
    let tab: Tab
    var forcedPage: String?

    /// The tabs that open with how the Mac is doing now and over the day.
    static let graded: Set<Tab> = [.overview]

    @ViewBuilder
    var body: some View {
        if Self.graded.contains(tab) { HealthStrip(model: model) }
        switch tab {
        case .overview:
            TabPages(tab: .overview, forced: forcedPage) { page in
                if page == "Trends" { TrendsView(model: model) } else if page == "Next Mac" { DeviceRecommenderView(model: model) } else { OverviewView(model: model) }
            }
        case .processes: ProcessesView(model: model)
        case .memory: MemoryView(model: model)
        case .storage: StorageView(model: model, store: model.storage)
        case .network: NetworkView(model: model, store: model.network)
        case .checkup: CheckupView(model: model, store: model.checkup)
        case .battery: BatteryView(model: model)
        case .events: EventsView(model: model)
        case .settings:
            TabPages(tab: .settings, forced: forcedPage) { page in
                if page == "Rules" { RulesView(model: model) } else { SettingsView(model: model) }
            }
        }
    }
}

struct FooterButton: View {
    let title: String
    let symbol: String
    let color: Color
    /// Flashes, solid colour on and off, until the thing it points at is dealt with.
    var attention = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            if attention {
                label.phaseAnimator([false, true]) { v, on in
                    v.foregroundStyle(on ? Color.white : color)
                        .background(Capsule().fill(on ? color : color.opacity(0.15)))
                        .overlay(Capsule().strokeBorder(color, lineWidth: 1.5))
                } animation: { _ in .easeInOut(duration: 0.8) }
            } else {
                label.foregroundStyle(color)
                    .background(Capsule().fill(color.opacity(hover ? 0.2 : 0.1)))
            }
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }

    private var label: some View {
        Label(title, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .contentShape(Capsule())
    }
}

struct RulesView: View {
    @ObservedObject var model: Model

    var body: some View {
        let rules = model.sentinel.policies.policies.sorted { $0.key < $1.key }
        let autoKill = rules.filter { $0.value.killsSometimes }.count
        let ignored = rules.filter { if case .ignore = $0.value { return true }; if case .ignoreDuring = $0.value { return true }; return false }.count
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                StatTile(symbol: "bolt.fill", color: Theme.heat(100), value: "\(autoKill)", label: "auto-kill")
                StatTile(symbol: "moon.fill", color: Theme.rules, value: "\(ignored)", label: "ignored")
                StatTile(symbol: "bell.fill", color: Tab.events.color, value: "Alert", label: "everything else")
            }
            Card(title: "Rules", symbol: "slider.horizontal.3", tint: Theme.rules) {
                if rules.isEmpty {
                    Text("No rules yet. Every process alerts by default. Right-click a process on the Processes tab, or use a notification's buttons, to set one.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(rules, id: \.key) { path, policy in
                    HStack(spacing: 10) {
                        IconView(icon: IconCache.shared.icon(for: ProcessSample(pid: 0, uid: 501, cpu: 0, path: path)), size: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text((path as NSString).lastPathComponent).font(.callout.weight(.medium)).lineLimit(1)
                            Text(path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        rulePill(policy)
                        FooterButton(title: "Remove", symbol: "trash", color: Theme.heat(100)) {
                            Confirm.ask("Remove the rule for \((path as NSString).lastPathComponent)?", "It goes back to the default: alert me.",
                                        symbol: "trash.fill", undo: "Set it again: right-click the process on the Processes tab.", button: "Remove rule", destructive: true) {
                                model.sentinel.policies.set(.alert, for: path)
                                model.objectWillChange.send()
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            if !model.memoryRules.rules.isEmpty {
                Card(title: "Memory rules", symbol: "memorychip.fill", tint: Tab.memory.color) {
                    ForEach(model.memoryRules.rules.sorted { $0.key < $1.key }, id: \.key) { key, rule in
                        HStack(spacing: 10) {
                            SymbolTile(symbol: "memorychip.fill", color: Tab.memory.color, size: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.name).font(.callout.weight(.medium)).lineLimit(1)
                                Text("Quit when it holds over \(rule.limit >> 30) GB for 5 minutes in the background").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Pill(text: rule.label, symbol: "bolt.fill", color: Theme.heat(100))
                            FooterButton(title: "Remove", symbol: "trash", color: Theme.heat(100)) {
                                Confirm.ask("Remove the auto-quit rule for \(rule.name)?", "System Sentinel stops quitting it by itself when it grows.",
                                            symbol: "trash.fill", undo: "Set it again from the app's menu on the Memory tab.", button: "Remove rule", destructive: true) {
                                    model.memoryRules.set(nil, for: key)
                                    model.objectWillChange.send()
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            BackgroundItemsCard(model: model)
        }
    }

    @ViewBuilder
    private func rulePill(_ p: Policy) -> some View {
        switch p {
        case .alert: Pill(text: "alert", symbol: "bell.fill", color: Tab.events.color)
        case .ignore, .ignoreDuring: Pill(text: p.label, symbol: "moon.fill", color: Theme.rules)
        default: Pill(text: p.label, symbol: p == .autoKill ? "bolt.fill" : "battery.50percent", color: Theme.heat(p == .autoKill ? 100 : 80))
        }
    }

}

/// Every setting on this tab is a draft until Save, so dragging a slider past the value you
/// wanted does not change detection halfway through, and nothing here applies on its own.
struct SettingsDraft: Equatable {
    var threshold: Double
    var window: Double
    var login: Bool
    var menuBarShows: String
    var headerChips: String
    var alertHeat: Bool
    var heatWatts: Double
    var heatMinutes: Double
    var alertBlockers: Bool
    var blockerHours: Double
    var weeklyReport: Bool
    var autoUpdateCheck: Bool
    var alarmCPU: Bool, alarmCPUPercent: Double, alarmCPUMinutes: Double
    var alarmSwap: Bool, alarmSwapGB: Double
    var alarmPressure: Bool, alarmPressureMinutes: Double
    var alarmDisk: Bool, alarmDiskGB: Double
    var alarmRunaway: Bool, alarmRunawayGB: Double
    var alarmChromeTab: Bool, alarmChromeTabGB: Double
    var dnsWorkHost: String, hotspotAlerts: Bool
    var stopIdleScreenHelper: Bool
    var alertHangs: Bool
    var historyDays: Int
    var refresh: RefreshDraft
    var appearance: String
    var cleanup: CleanupSettings

    @MainActor init(_ m: Model) {
        threshold = m.threshold; window = m.windowSeconds; login = m.launchAtLogin
        menuBarShows = m.menuBarShows; headerChips = m.headerChips; alertHeat = m.alertHeat; heatWatts = m.heatWatts; heatMinutes = m.heatMinutes
        alertBlockers = m.alertBlockers; blockerHours = m.blockerHours; weeklyReport = m.weeklyReport
        autoUpdateCheck = m.autoUpdateCheck
        alarmCPU = m.alarmCPU; alarmCPUPercent = m.alarmCPUPercent; alarmCPUMinutes = m.alarmCPUMinutes
        alarmSwap = m.alarmSwap; alarmSwapGB = m.alarmSwapGB
        alarmPressure = m.alarmPressure; alarmPressureMinutes = m.alarmPressureMinutes
        alarmDisk = m.alarmDisk; alarmDiskGB = m.alarmDiskGB
        alarmRunaway = m.alarmRunaway; alarmRunawayGB = m.alarmRunawayGB
        alarmChromeTab = m.alarmChromeTab; alarmChromeTabGB = m.alarmChromeTabGB
        dnsWorkHost = m.dnsWorkHost; hotspotAlerts = m.hotspotAlerts
        stopIdleScreenHelper = m.stopIdleScreenHelper
        alertHangs = m.alertHangs
        historyDays = m.retentionDays
        appearance = Look.current.rawValue
        cleanup = m.storage.cleanup.settings
        refresh = RefreshDraft(processes: RefreshRates.clamp(m.refreshProcesses, RefreshRates.processes),
                               memory: RefreshRates.clamp(m.refreshMemory, RefreshRates.followers),
                               gpu: RefreshRates.clamp(m.refreshGPU, RefreshRates.followers),
                               power: RefreshRates.clamp(m.refreshPower, RefreshRates.followers),
                               energy: RefreshRates.clamp(m.refreshEnergy, RefreshRates.energy),
                               sleep: RefreshRates.clamp(m.refreshSleep, RefreshRates.sleep))
    }

    @MainActor func apply(to m: Model) {
        m.threshold = threshold; m.windowSeconds = window
        if login != m.launchAtLogin { m.launchAtLogin = login }
        m.menuBarShows = menuBarShows; m.headerChips = headerChips; m.alertHeat = alertHeat; m.heatWatts = heatWatts; m.heatMinutes = heatMinutes
        m.alertBlockers = alertBlockers; m.blockerHours = blockerHours; m.weeklyReport = weeklyReport
        m.autoUpdateCheck = autoUpdateCheck
        m.alarmCPU = alarmCPU; m.alarmCPUPercent = alarmCPUPercent; m.alarmCPUMinutes = alarmCPUMinutes
        m.alarmSwap = alarmSwap; m.alarmSwapGB = alarmSwapGB
        m.alarmPressure = alarmPressure; m.alarmPressureMinutes = alarmPressureMinutes
        m.alarmDisk = alarmDisk; m.alarmDiskGB = alarmDiskGB
        m.alarmRunaway = alarmRunaway; m.alarmRunawayGB = alarmRunawayGB
        m.alarmChromeTab = alarmChromeTab; m.alarmChromeTabGB = alarmChromeTabGB
        let hostChanged = m.dnsWorkHost != dnsWorkHost
        m.dnsWorkHost = dnsWorkHost.trimmingCharacters(in: .whitespaces); m.hotspotAlerts = hotspotAlerts
        if hostChanged { m.network.runDNSDoctor() }
        m.stopIdleScreenHelper = stopIdleScreenHelper
        m.alertHangs = alertHangs
        if historyDays != m.retentionDays { m.historyDays = historyDays }
        m.refreshMemory = refresh.memory; m.refreshGPU = refresh.gpu; m.refreshPower = refresh.power
        m.refreshSleep = refresh.sleep
        if m.refreshProcesses != refresh.processes { m.refreshProcesses = refresh.processes }
        if m.refreshEnergy != refresh.energy { m.refreshEnergy = refresh.energy }
        if appearance != Look.current.rawValue {
            UserDefaults.standard.set(appearance, forKey: Look.key)
            Look.apply()
        }
        if cleanup != m.storage.cleanup.settings { m.storage.cleanup.save(cleanup) }
    }
}

/// The Settings cards, each saved on its own.
enum SettingsSection {
    case badActor, startup, appearance, menuBar, heat, blockers, alarms, network, reports, refresh, history, cleanup, updates

    /// Copies this card's fields from `e` into `d`.
    func copy(into d: inout SettingsDraft, from e: SettingsDraft) {
        switch self {
        case .badActor: d.threshold = e.threshold; d.window = e.window; d.stopIdleScreenHelper = e.stopIdleScreenHelper; d.alertHangs = e.alertHangs
        case .startup: d.login = e.login
        case .appearance: d.appearance = e.appearance
        case .menuBar: d.menuBarShows = e.menuBarShows; d.headerChips = e.headerChips
        case .heat: d.alertHeat = e.alertHeat; d.heatWatts = e.heatWatts; d.heatMinutes = e.heatMinutes
        case .blockers: d.alertBlockers = e.alertBlockers; d.blockerHours = e.blockerHours
        case .alarms:
            d.alarmCPU = e.alarmCPU; d.alarmCPUPercent = e.alarmCPUPercent; d.alarmCPUMinutes = e.alarmCPUMinutes
            d.alarmSwap = e.alarmSwap; d.alarmSwapGB = e.alarmSwapGB
            d.alarmPressure = e.alarmPressure; d.alarmPressureMinutes = e.alarmPressureMinutes
            d.alarmDisk = e.alarmDisk; d.alarmDiskGB = e.alarmDiskGB
            d.alarmRunaway = e.alarmRunaway; d.alarmRunawayGB = e.alarmRunawayGB
            d.alarmChromeTab = e.alarmChromeTab; d.alarmChromeTabGB = e.alarmChromeTabGB
        case .network: d.dnsWorkHost = e.dnsWorkHost; d.hotspotAlerts = e.hotspotAlerts
        case .reports: d.weeklyReport = e.weeklyReport
        case .refresh: d.refresh = e.refresh
        case .history: d.historyDays = e.historyDays
        case .cleanup: d.cleanup = e.cleanup
        case .updates: d.autoUpdateCheck = e.autoUpdateCheck
        }
    }
}

extension Model {
    /// Save and Revert for one Settings card: only that card's changes, the others' stay pending.
    @MainActor func cardSave(_ section: SettingsSection) -> CardSave {
        let saved = SettingsDraft(self)
        var mine = saved
        if let e = settingsEdits { section.copy(into: &mine, from: e) }
        return CardSave(dirty: mine != saved,
            save: { [weak self] in
                guard let self, let e = self.settingsEdits else { return }
                var only = SettingsDraft(self)
                section.copy(into: &only, from: e)
                only.apply(to: self)
                if e == SettingsDraft(self) { self.settingsEdits = nil }
                self.lastAction = "Settings saved"
            },
            revert: { [weak self] in
                guard let self, var e = self.settingsEdits else { return }
                section.copy(into: &e, from: SettingsDraft(self))
                self.settingsEdits = e == SettingsDraft(self) ? nil : e
            })
    }
}

/// How often each kind of reading is taken, as edited in Settings.
struct RefreshDraft: Equatable {
    var processes: Double, memory: Double, gpu: Double, power: Double, energy: Double, sleep: Double
    static let standard = RefreshDraft(processes: RefreshRates.defaultProcesses, memory: 0, gpu: 0, power: 0,
                                       energy: RefreshRates.defaultEnergy, sleep: RefreshRates.defaultSleep)
}

/// Settings > Refresh rates: one row of chips per kind of reading.
struct RefreshSettingsCard: View {
    @Binding var rates: RefreshDraft
    private let tint = Tab.processes.color

    var body: some View {
        Card(title: "Refresh rates", symbol: "arrow.clockwise", tint: tint) {
            row("Processes and CPU", RefreshRates.processes, $rates.processes,
                "The main sample: the process list, CPU, per-core load, bad actor checks. Faster shows changes sooner but uses more CPU itself; every sample starts ps.")
            row("Memory", RefreshRates.followers, $rates.memory,
                "Memory pressure, swap and memory by app.")
            row("Graphics", RefreshRates.followers, $rates.gpu,
                "How busy the graphics chip is, and which apps use it.")
            row("Battery and power", RefreshRates.followers, $rates.power,
                "Charge, watts and the chip's power by part.")
            row("Energy by app", RefreshRates.energy, $rates.energy,
                "Energy impact, disk and network by app, and what keeps the Mac awake. Each reading runs top for about a second.")
            row("Sleep history", RefreshRates.sleep, $rates.sleep,
                "Sleep and wake over the last 24 hours, from the power log.")
            HStack {
                Text("\"Every sample\" follows the Processes and CPU rate.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Defaults") { rates = .standard }
                    .disabled(rates == .standard)
                    .tip("5 s for processes, every sample for memory, graphics and battery, 30 s for energy, 15 min for sleep")
            }
        }
    }

    private func row(_ title: String, _ choices: [Double], _ value: Binding<Double>, _ about: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.callout.weight(.semibold))
                Spacer()
                ChipPicker(options: choices.map(RefreshRates.label),
                           selection: Binding(get: { RefreshRates.label(value.wrappedValue) },
                                              set: { l in value.wrappedValue = choices.first { RefreshRates.label($0) == l } ?? value.wrappedValue }),
                           color: tint)
            }
            Text(about).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: Model
    /// Unsaved edits live on the model, so switching tab or closing the panel keeps them
    /// until Save or Revert.
    private var edits: SettingsDraft? {
        get { model.settingsEdits }
        nonmutating set { model.settingsEdits = newValue }
    }

    private var draft: Binding<SettingsDraft> {
        Binding(get: { edits ?? SettingsDraft(model) }, set: { edits = $0 })
    }
    private var t: Double { draft.wrappedValue.threshold }
    private var w: Double { draft.wrappedValue.window }

    var body: some View {
        VStack(spacing: 10) {
            Card(title: "When is a process a bad actor?", symbol: "flame.fill", tint: Theme.heat(100)) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Over")
                        Text("\(Fmt.cpu(t)) of the Mac").font(.body.weight(.bold)).foregroundStyle(Theme.heat(t))
                        Spacer()
                        Text(String(format: "%.1f cores flat out", t / 100)).font(.caption).foregroundStyle(.secondary)
                    }
                    Slider(value: draft.threshold, in: 30...400, step: 10).tint(Theme.heat(t))
                    Text("This Mac has \(Int(CPUScale.cores)) cores, so one core flat out is \(Fmt.cpu(100)) of the Mac.").font(.caption2).foregroundStyle(.secondary)
                }
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("for")
                        Text(Model.duration(w)).font(.body.weight(.bold)).foregroundStyle(Tab.events.color)
                        Text("without a break")
                    }
                    Slider(value: draft.window, in: 30...900, step: 30).tint(Tab.events.color)
                    Text("Short bursts never count; only a process that stays over the line the whole time.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Divider()
                Toggle("Stop ChatGPT's screen helper when idle", isOn: draft.stopIdleScreenHelper).toggleStyle(.sentinel)
                Text("Its computer-use helper keeps taking screenshots while ChatGPT sits unused, which keeps WindowServer busy. After 15 minutes without ChatGPT in front it is stopped; ChatGPT starts it again the next time you use it.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                Toggle("Tell me when an app stops responding", isOn: draft.alertHangs).toggleStyle(.sentinel)
                Text("A notification when an app shows the spinning wheel for 10 seconds, with the likely reason. Every hang is listed on the Events tab either way.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .environment(\.cardSave, model.cardSave(.badActor))
            Card(title: "Startup", symbol: "power", tint: Tab.processes.color) {
                Toggle("Launch System Sentinel at login", isOn: draft.login)
                    .toggleStyle(.sentinel)
                Text("Trends and insights only cover the time System Sentinel is running. If it ever crashes it opens again by itself; quitting it from the menu keeps it quit.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .environment(\.cardSave, model.cardSave(.startup))
            AppearanceCard(look: draft.appearance).environment(\.cardSave, model.cardSave(.appearance))
            MenuBarSettingsCard(model: model, draft: draft)
            AlarmsSettingsCard(model: model, draft: draft)
            Card(title: "Network", symbol: "network", tint: Tab.network.color) {
                HStack {
                    Text("Work name to check")
                    TextField("e.g. jira.corp.example.com", text: draft.dnsWorkHost).textFieldStyle(.roundedBorder)
                }
                Text("An internal name that only resolves on the office network or VPN. The DNS doctor checks it every 10 minutes and says when it stops resolving.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("Notify when the Mac joins a phone's hotspot, and as mobile data adds up", isOn: draft.hotspotAlerts).toggleStyle(.sentinel)
            }
            .environment(\.cardSave, model.cardSave(.network))
            Card(title: "Reports", symbol: "calendar.badge.clock", tint: Tab.events.color) {
                Toggle("Weekly report notification, Monday morning", isOn: draft.weeklyReport).toggleStyle(.sentinel)
                Text("Top apps, CPU hours, time on battery and average power draw for the last 7 days. The same report is always on the Events tab.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .environment(\.cardSave, model.cardSave(.reports))
            RefreshSettingsCard(rates: draft.refresh).environment(\.cardSave, model.cardSave(.refresh))
            HistorySettingsCard(days: draft.historyDays).environment(\.cardSave, model.cardSave(.history))
            CleanupSettingsCard(store: model.storage.cleanup, settings: draft.cleanup, dirty: model.cardSave(.cleanup).dirty)
                .environment(\.cardSave, model.cardSave(.cleanup))
            UpdatesCard(model: model, auto: draft.autoUpdateCheck).environment(\.cardSave, model.cardSave(.updates))
            PermissionsCard(permissions: model.permissions)
            FleetSettingsCard(model: model)
            DiagnosticsCard(model: model)
            Card(title: "Safety", symbol: "shield.lefthalf.filled", tint: Tab.settings.color) {
                Text("Protected and never killed automatically: WindowServer, kernel_task, launchd, loginwindow, Finder, Dock and other core macOS processes; these get a sudo button instead. Root processes can be killed by hand (asks for your password), never automatically. Auto-kill stops after 3 kills of the same app in an hour.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// How many days of CPU, memory, energy, power and DNS history to keep.
struct HistorySettingsCard: View {
    @Binding var days: Int

    var body: some View {
        Card(title: "History", symbol: "clock.arrow.circlepath", tint: Theme.trends) {
            HStack {
                Text("Keep")
                ChipPicker(options: HistoryRetention.choices.map { "\($0) days" },
                           selection: Binding(get: { "\(days) days" }, set: { days = Int($0.split(separator: " ")[0]) ?? days }),
                           color: Theme.trends)
                Spacer()
                Text("about \(HistoryRetention.megabytes(days: days)) MB").font(.callout.weight(.semibold))
            }
            Text("CPU, memory, energy, power and DNS readings. The CPU, memory, power and energy charts get 14, 28 and 90 day ranges to match. Past 28 days, memory and power are kept in 10 minute steps and the smallest apps of each hour are grouped as Other apps. A shorter setting deletes the older readings within a few minutes. CPU minute by minute is kept for 6 hours whatever this says.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// `--snapshot <dir>`: renders every tab, light and dark, to PNG files and quits. Used to
/// check the design without clicking through the menu.
@MainActor
enum Snapshot {
    static func run(_ model: Model, into dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Country data and threat lists first, so the Network tab's traffic map has them.
        ThreatIntelStore.shared.loadNow()
        // The exported report, both formats, through the same code as the Export buttons.
        let doc = model.reportDocument()
        try? doc.markdown.write(to: URL(fileURLWithPath: dir).appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
        try? ReportPDF.write(doc, to: URL(fileURLWithPath: dir).appendingPathComponent("report.pdf"))
        // A tab's PDF, as the footer's PDF button saves it.
        try? TabPDF.write(model, tab: .memory, page: nil, title: "Memory", to: URL(fileURLWithPath: dir).appendingPathComponent("tab-memory.pdf"))
        for alert in [false, true] {
            let icon = SystemSentinelApp.menuIcon(alert: alert)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 72, bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                       bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            icon.draw(in: NSRect(x: 0, y: 0, width: 96, height: 72))
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("menubar-\(alert ? "alert" : "normal").png"))
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for (tab, page) in Tab.allCases.flatMap({ t in t.pages.isEmpty ? [(t, nil)] : t.pages.map { (t, Optional($0.title)) } }) {
                let view = MenuView(model: model, tab: tab, forcedPage: page, fullLength: true)
                    .background(Color(nsColor: .windowBackgroundColor))
                let host = NSHostingView(rootView: view)
                host.appearance = NSAppearance(named: appearance)
                let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: MenuView.width, height: 400),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
                win.appearance = NSAppearance(named: appearance)
                win.contentView = host
                _ = TabPDF.settle(host, in: win)
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                // The first page keeps the tab's name; later ones are named after themselves.
                let title = page == nil || page == tab.pages.first?.title ? tab.title : page!
                let name = "\(tab.rawValue)-\(title.lowercased())-\(appearance == .aqua ? "light" : "dark").png"
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
                // What ⌘C puts on the clipboard as text for this tab.
                if appearance == .aqua {
                    try? TabCopy.text(of: host).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name.replacingOccurrences(of: "-light.png", with: ".txt")),
                                                      atomically: true, encoding: .utf8)
                }
            }
        }
        // The "Dig in" window, on Chrome when it is running, else the largest app.
        let digApp = model.memoryApps.first { $0.name.contains("Chrome") } ?? model.memoryApps.first
        let dug = digApp.map { DigView.job(model, $0)() }
        let permissionReport = PermissionLog.report()
        try? permissionReport.write(to: URL(fileURLWithPath: dir).appendingPathComponent("permission-report.txt"), atomically: true, encoding: .utf8)
        // The zoomed chart windows too.
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            var zooms: [(String, AnyView, NSSize)] = [
                ("zoom-now", AnyView(NowDonut(model: model, zoomed: true)), NSSize(width: 760, height: 440)),
                ("zoom-lasthour", AnyView(LastHourChart(model: model, zoomed: true)), NSSize(width: 960, height: 600)),
                ("optimise", AnyView(OptimiseView(model: model, store: .shared)), NSSize(width: 720, height: 1500)),
            ]
            zooms.append(("permission-diagnose", AnyView(PermissionDiagnoseView(preset: permissionReport)), NSSize(width: 900, height: 700)))
            if let digApp, let dug { zooms.append(("dig", AnyView(DigView(model: model, app: digApp, loaded: dug)), NSSize(width: 640, height: 2000))) }
            for (name, view, size) in zooms {
                let host = NSHostingView(rootView: view.padding(14).frame(width: size.width, height: size.height)
                    .background(Color(nsColor: .windowBackgroundColor)))
                host.appearance = NSAppearance(named: appearance)
                let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                win.appearance = NSAppearance(named: appearance)
                win.contentView = host
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(appearance == .aqua ? "light" : "dark").png"))
            }
        }
        // The traffic map, from one live reading of this Mac's connections, plus one Tor relay
        // from the built-in list so every colour shows.
        let intel = ThreatIntelStore.shared
        intel.loadNow()
        var traffic = NetWatch.parse(sh("/usr/bin/nettop", NetWatch.nettopArgs, timeout: 6)).map {
            Contacts.Traffic(ip: $0.remoteHost, process: $0.process, pid: $0.pid, port: $0.remotePort, bytesIn: $0.bytesIn, bytesOut: $0.bytesOut,
                             failed: $0.state == "SynSent" ? 1 : 0, first: Date(), last: Date())
        }
        if let tor = intel.lists.first(where: { $0.kind == .tor })?.exact.first {
            traffic.append(Contacts.Traffic(ip: tor, process: "demo (snapshot only)", pid: 0, port: 9001, bytesIn: 4_000_000, bytesOut: 900_000, first: Date(), last: Date()))
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let size = NSSize(width: 720, height: 1500)
            let host = NSHostingView(rootView: ContactsPanel(summary: intel.summarize(traffic), rows: 10).padding(14).frame(width: size.width)
                .background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: appearance)
            let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: appearance)
            win.contentView = host
            let fit = NSSize(width: size.width, height: host.fittingSize.height)
            win.setContentSize(fit)
            host.frame = NSRect(origin: .zero, size: fit)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("traffic-map-\(appearance == .aqua ? "light" : "dark").png"))
        }
        // The network check PDF, from three readings a second apart.
        var readings: [[NetWatch.Row]] = []
        for _ in 0..<3 { readings.append(NetWatch.parse(sh("/usr/bin/nettop", NetWatch.nettopArgs, timeout: 6))); usleep(1_000_000) }
        NetWatchStore.shared.snapshot(readings, link: model.network.link)
        try? NetCheckPDF.write(NetWatchStore.shared, network: model.network, to: URL(fileURLWithPath: dir).appendingPathComponent("network-check.pdf"))
        try? NetWatchStore.shared.report.write(to: URL(fileURLWithPath: dir).appendingPathComponent("network-check.txt"), atomically: true, encoding: .utf8)
        // The About window, at the size it opens at.
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let host = NSHostingView(rootView: AboutView(model: model).background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: appearance)
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: appearance)
            win.contentView = host
            // It scrolls; tall enough to show every card.
            let size = NSSize(width: host.fittingSize.width, height: 2300)
            win.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("about-\(appearance == .aqua ? "light" : "dark").png"))
        }
        // Fleet metrics: what would be sent.
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let host = NSHostingView(rootView: FleetView(model: model, store: model.fleet, uploader: model.fleet.uploader).background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: appearance)
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: appearance)
            win.contentView = host
            let size = NSSize(width: 760, height: 2600)
            win.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("fleet-\(appearance == .aqua ? "light" : "dark").png"))
        }
        // The permissions window.
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let host = NSHostingView(rootView: PermissionsSheet(permissions: model.permissions).background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: appearance)
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: appearance)
            win.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: 600, height: 900)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("permissions-\(appearance == .aqua ? "light" : "dark").png"))
        }
        // The welcome, each step.
        for step in 0..<WelcomeView.steps {
            let host = NSHostingView(rootView: WelcomeView(model: model, permissions: model.permissions, step: step)
                .background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: .aqua)
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .aqua)
            win.contentView = host
            let size = host.fittingSize
            win.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("0-welcome-\(step + 1)-light.png"))
        }
        // The clean-up setup screen.
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let host = NSHostingView(rootView: CleanupSetupView(store: model.storage.cleanup, settings: model.storage.cleanup.settings)
                .background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: appearance)
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: appearance)
            win.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: 620, height: 760)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("cleanup-setup-\(appearance == .aqua ? "light" : "dark").png"))
        }
        // "Where did it come from?" for the VM when one runs, else the busiest process.
        if let s = model.sentinel.latest.first(where: { $0.path.contains("Virtualization.VirtualMachine") }) ?? model.sentinel.latest.max(by: { $0.cpu < $1.cpu }) {
            let store = TraceStore(sample: s, model: model, now: true)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let host = NSHostingView(rootView: TraceView(model: model, store: store).background(Color(nsColor: .windowBackgroundColor)))
                host.appearance = NSAppearance(named: appearance)
                let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 1400), styleMask: [.borderless], backing: .buffered, defer: false)
                win.appearance = NSAppearance(named: appearance)
                win.contentView = host
                host.frame = NSRect(x: 0, y: 0, width: 620, height: 1400)
                host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: dir).appendingPathComponent("trace-\(appearance == .aqua ? "light" : "dark").png"))
            }
        }
        // The DNS map window, when `--dnsmap <name>` started one.
        if let r = DNSMapStore.shared.result {
            try? DNSMap.report(r).write(to: URL(fileURLWithPath: dir).appendingPathComponent("dnsmap.txt"), atomically: true, encoding: .utf8)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let host = NSHostingView(rootView: DNSMapView(store: .shared, fullLength: true).frame(width: 920))
                host.appearance = NSAppearance(named: appearance)
                let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
                win.appearance = NSAppearance(named: appearance)
                win.contentView = host
                let size = host.fittingSize
                win.setContentSize(size)
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: dir).appendingPathComponent("dnsmap-\(appearance == .aqua ? "light" : "dark").png"))
            }
        }
        exit(0)
    }
}

/// Opening the app from Finder, Launchpad or Spotlight shows its window: at once when it
/// was not running, and brought to the front when it was. A launch at login stays in the
/// menu bar.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var atLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        if let e = NSAppleEventManager.shared().currentAppleEvent, e.eventID == kAEOpenApplication,
           e.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem {
            atLogin = true
        }
        if LoginItem.launchedInBackground { atLogin = true }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !CommandLine.arguments.contains("--snapshot") {
            PermissionLog.note("launch \(Model.appVersion) from \(Bundle.main.bundlePath) pid \(getpid())", force: true)
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
                PermissionLog.note("quit", force: true, wait: true)
            }
        }
        #if DEBUG
        // Development only: a 20 s check, then its PDF to the given path, to check the layout.
        if let i = CommandLine.arguments.firstIndex(of: "--net-pdf-demo"), i + 1 < CommandLine.arguments.count {
            let out = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            let store = NetWatchStore.shared
            store.start(link: NetworkLink())
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { store.stop() }
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated {
                    guard store.phase == .done, !store.report.isEmpty else { return }
                    do { try NetCheckPDF.write(store, to: out); print("PDF written: \(out.path)") } catch { print("PDF failed: \(error)") }
                    exit(0)
                }
            }
            return
        }
        #endif
        if Model.snapshotDir == nil { IconWatch.start(); HotKey.start(); HangWatch.start(); ScreenRecordingWatch.start() }
        DispatchQueue.global(qos: .utility).async { IOSampler.killOrphanedNettop() }
        if Model.snapshotDir == nil {
            SingleInstance.listen()
            LoginItem.settle(newInstall: !WelcomeWindow.seen)
            Watchdog.start()
        }
        // The welcome shows once, even on a launch at login, so people who installed before it existed see it too.
        if Model.snapshotDir == nil, !WelcomeWindow.seen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if let m = Model.current { WelcomeWindow.showOnce(m) } }
        } else if Model.snapshotDir == nil, !CleanupStore.asked {
            // Installs from before clean-up existed are asked once too; new installs after the welcome.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if let m = Model.current { CleanupSetupWindow.showOnce(m.storage.cleanup) } }
        }
        guard !atLogin, Model.snapshotDir == nil else { return }
        // The model is created with the menu bar scene; give it a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if let m = Model.current { PopOut.show(m) } }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let m = Model.current { PopOut.show(m) }
        return true
    }
}

/// Flashes the menu bar icon while the battery is about to run out. The timer runs only
/// then, so the icon is not redrawn twice a second the rest of the time.
@MainActor
final class PlugInBlink: ObservableObject {
    static let shared = PlugInBlink()
    @Published private(set) var lit = true
    private var timer: Timer?

    var active = false {
        didSet {
            guard active != oldValue else { return }
            timer?.invalidate(); timer = nil
            lit = true
            guard active else { return }
            timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { _ in
                Task { @MainActor in PlugInBlink.shared.lit.toggle() }
            }
        }
    }
}

/// Whether the icon is in the menu bar, and where it goes.
@MainActor
final class MenuBarState: ObservableObject {
    static let shared = MenuBarState()
    /// Snapshot runs put no icon in the menu bar: a second one there pushes the real one
    /// behind the notch while it runs.
    @Published var inserted = Model.snapshotDir == nil

    /// AppKit's own key for where a status item sits: points from the right edge of the screen.
    /// New items go to the far left, next to the notch, and that is the end macOS hides first
    /// when the bar is full. Near the right, by Control Centre, it is the last to go.
    static let positionKey = "NSStatusItem Preferred Position Item-0"
    static let rightSide: Double = 150

    /// Before the icon is created: on the right unless it has been placed already (a ⌘-drag
    /// sets this too, and is kept).
    static func placeRight(force: Bool = false) {
        guard force || UserDefaults.standard.object(forKey: positionKey) == nil else { return }
        UserDefaults.standard.set(rightSide, forKey: positionKey)
    }

    /// Takes the icon out and puts it back on the right, where macOS hides icons last.
    func moveRight() {
        Self.placeRight(force: true)
        inserted = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.inserted = true }
    }
}

/// On a MacBook with a notch, menu bar icons that do not fit are hidden without a word,
/// newest first, and an app that has just started is the newest. Checks now and then
/// whether the icon is on screen; if it has been hidden for a while, says so once a day
/// and how to bring it back.
@MainActor
enum IconWatch {
    private static var hiddenSince: Date?
    private static var timer: Timer?
    private static var moved: Date?
    private static var closingPanel = false

    /// The icon's button, inside the status item's window.
    static var statusButton: NSButton? {
        func find(_ v: NSView) -> NSButton? {
            if let b = v as? NSButton { return b }
            for s in v.subviews { if let b = find(s) { return b } }
            return nil
        }
        return iconWindow?.contentView.flatMap(find)
    }

    static func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in Task { @MainActor in check() } }
        timer?.tolerance = 5
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { check() }
        // Clicking the icon while the window is open brings the window to the front instead
        // of opening a second copy under the icon.
        // The panel under the icon does not become key while the window is, so this watches
        // for it appearing at all.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { n in
                MainActor.assumeIsolated {
                    guard let w = n.object as? NSWindow, w.isVisible, String(describing: type(of: w)).contains("MenuBarExtra"),
                          PopOut.isOpen, !closingPanel else { return }
                    // SwiftUI keeps its own open flag for the panel; hiding the window behind its
                    // back would spend the next click closing it. Clicking the icon's button again
                    // closes it the way SwiftUI expects.
                    closingPanel = true
                    w.alphaValue = 0
                    DispatchQueue.main.async {
                        statusButton?.performClick(nil)
                        w.alphaValue = 1
                        if w.isVisible { w.orderOut(nil) }
                        closingPanel = false
                    }
                    if let m = Model.current { PopOut.show(m) }
                }
            }
        }
    }

    /// The status item's window: AppKit's own class, the only way to it from MenuBarExtra.
    static var iconWindow: NSWindow? {
        NSApp.windows.first { String(describing: type(of: $0)).contains("NSStatusBarWindow") }
    }

    /// Where the icon really is, from the accessibility tree of this app's own menu bar item.
    /// The status window's frame cannot be trusted: since macOS 26 Control Centre lays the icons
    /// out, and the frame AppKit reports can be far from where it is drawn.
    static func iconX() -> (minX: CGFloat, width: CGFloat)? {
        let app = AXUIElementCreateApplication(getpid())
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &bar) == .success, let bar else { return nil }
        var kids: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &kids) == .success,
              let item = (kids as? [AXUIElement])?.first else { return nil }
        var pos: CFTypeRef?, size: CFTypeRef?
        AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &pos)
        AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &size)
        var p = CGPoint.zero, sz = CGSize.zero
        guard let pos, let size, AXValueGetValue(pos as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &sz) else { return nil }
        return (p.x, sz.width)
    }

    static func isHidden() -> Bool {
        guard iconWindow != nil else { return true }
        guard let screen = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil }) ?? NSScreen.main else { return false }
        guard let x = iconX() else { return false } // cannot tell: say nothing rather than cry wolf
        // Behind the notch: the icon's middle falls in the gap between the two usable top areas.
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let mid = x.minX + x.width / 2 - screen.frame.minX
            if mid > left.maxX && mid < right.minX { return true }
        }
        return x.minX + x.width <= screen.frame.minX || x.minX >= screen.frame.maxX
    }

    static func check() {
        guard isHidden() else { hiddenSince = nil; return }
        let now = Date()
        // First, move it to the right end, which macOS hides last. At most every 10 minutes,
        // so a bar that is simply too full does not make it jump about.
        if moved.map({ now.timeIntervalSince($0) > 600 }) ?? true {
            moved = now
            Diagnostics.report("menu bar", "Icon was hidden behind the notch; moved it to the right end")
            MenuBarState.shared.moveRight()
            return
        }
        guard let since = hiddenSince else { hiddenSince = now; return }
        let last = UserDefaults.standard.double(forKey: "iconHiddenNotified")
        guard now.timeIntervalSince(since) >= 120, now.timeIntervalSince1970 - last > 86_400 else { return }
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "iconHiddenNotified")
        let content = UNMutableNotificationContent()
        content.title = "System Sentinel's menu bar icon is hidden"
        content.body = "The menu bar is full, so macOS hid it behind the notch. Hide menu bar icons you do not need (System Settings, Menu Bar), or show the icon without the number (System Sentinel Settings). Press \(HotKey.label) to open System Sentinel meanwhile."
        content.categoryIdentifier = "info"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "icon-hidden", content: content, trigger: nil))
    }
}

extension NSWindow {
    /// A closed window keeps its SwiftUI view, which goes on redrawing every few seconds out of
    /// sight. Drops it on close; `forget` clears the caller's reference so the next show builds
    /// a fresh one.
    func dropContentOnClose(_ forget: @escaping @MainActor () -> Void) {
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let token { NotificationCenter.default.removeObserver(token) }
                self?.contentViewController = nil
                forget()
            }
        }
    }
}

/// The same screens in an ordinary window, which can be dragged anywhere and stays open;
/// a menu bar panel is pinned under its icon and closes when you click away.
@MainActor
enum PopOut {
    private static var window: NSWindow?

    static func owns(_ w: NSWindow) -> Bool { window === w }

    static var isOpen: Bool { window.map { $0.isVisible || $0.isMiniaturized } ?? false }

    static func show(_ model: Model) {
        if window == nil {
            let host = NSHostingController(rootView: MenuView(model: model, inWindow: true))
            // The window keeps the size it opened at, or was dragged to. Left to follow the content,
            // a header or banner changing height mid-layout resized the window inside AppKit's
            // layout pass, which aborts the app ("quit unexpectedly", 0.8.26 and 0.8.32).
            host.sizingOptions = []
            let w = NSWindow(contentViewController: host)
            // The page's height is flexible here, so it measures only its minimum; open at the
            // panel's size until the window has a saved frame of its own.
            let fit = host.view.fittingSize
            w.setContentSize(NSSize(width: max(fit.width, MenuView.width), height: max(fit.height, 750)))
            w.title = "System Sentinel"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            // As narrow as the menu bar panel at the least; any size above that.
            w.contentMinSize = NSSize(width: MenuView.width, height: 500)
            w.isReleasedWhenClosed = false
            w.setFrameAutosaveName("SystemSentinelWindow")
            if !w.setFrameUsingName("SystemSentinelWindow") { w.center() }
            w.dropContentOnClose { window = nil }
            window = w
        }
        if let w = window { keepOnScreen(w) }
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}

/// Pulls a window fully onto the screen it is on (or the main one): a saved position from a
/// display that is gone, or one partly under the Dock, otherwise leaves it out of reach.
@MainActor
func keepOnScreen(_ w: NSWindow) {
    guard let vis = (w.screen ?? NSScreen.main)?.visibleFrame else { return }
    var f = w.frame
    f.size.width = min(f.width, vis.width)
    f.size.height = min(f.height, vis.height)
    f.origin.x = min(max(f.minX, vis.minX), vis.maxX - f.width)
    f.origin.y = min(max(f.minY, vis.minY), vis.maxY - f.height)
    if f != w.frame { w.setFrame(f, display: true) }
}

/// The result of a kill, over the top of the page where it cannot be missed: green when the
/// process stopped, red when it did not, with what to do when it was relaunched at once.
struct ToastView: View {
    let toast: Model.Toast
    let close: () -> Void

    var body: some View {
        // Solid green or red with white text: it sits over busy, colourful cards and has to win.
        let color = toast.ok ? Color(hex: "#15803d") : Color(hex: "#b91c1c")
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: toast.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .font(.title2).foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 3) {
                Text(toast.title).font(.body.weight(.semibold)).foregroundStyle(.white)
                if let d = toast.detail {
                    Text(d).font(.callout).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                }
                if let url = toast.link {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Label(toast.linkTitle ?? "Open", systemImage: "arrow.down.circle.fill")
                            .font(.callout.weight(.semibold)).foregroundStyle(color)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(.white))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
            }
            Spacer(minLength: 4)
            Button(action: close) {
                Image(systemName: "xmark").font(.callout.weight(.bold)).foregroundStyle(.white)
                    .padding(6).background(Circle().fill(.white.opacity(0.2)))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(maxWidth: 520)
        .background(RoundedRectangle(cornerRadius: 12).fill(color))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.35), lineWidth: 1))
        .shadow(color: color.opacity(0.45), radius: 14, y: 6)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// The app was CPU Sentinel until 0.7.0. Brings its settings, history and login item across
/// once, so the rename loses nothing.
enum Migration {
    static let oldDomain = "consulting.cloudscale.cpusentinel"
    static let flag = "migratedFromCPUSentinel"

    static func fromCPUSentinel() {
        guard !CommandLine.arguments.contains("--snapshot") else { return }
        let d = UserDefaults.standard
        guard !d.bool(forKey: flag) else { return }
        d.set(true, forKey: flag)
        let old = UserDefaults.standard.persistentDomain(forName: oldDomain) ?? [:]
        for (k, v) in old where d.object(forKey: k) == nil && !k.hasPrefix("NS") && !k.hasPrefix("Apple") {
            d.set(v, forKey: k)
        }
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let oldDir = base.appendingPathComponent("CPUSentinel", isDirectory: true)
        let newDir = base.appendingPathComponent("SystemSentinel", isDirectory: true)
        if fm.fileExists(atPath: oldDir.path), !fm.fileExists(atPath: newDir.path) {
            try? fm.moveItem(at: oldDir, to: newDir)
        }
        // macOS ties the login item to the app, so the old one cannot carry over: re-add it
        // for anyone who used CPU Sentinel. Settings turns it off.
        if !old.isEmpty, !LoginItem.enabled {
            try? LoginItem.set(true)
        }
    }
}

/// "CPU 22%" in the header, coloured by how busy it is.
/// A header figure other than a load: power, memory or temperature, in its own colour.
private struct HeaderPill: View {
    let text: String
    let color: Color
    let tip: String
    let open: () -> Void
    static let green = Color(hex: "#16a34a"), amber = Color(hex: "#d97706"), red = Color(hex: "#dc2626")
    static func power(_ w: Double, alertAt: Double) -> Color { w >= alertAt ? red : w >= alertAt * 0.6 ? amber : green }
    static func temp(_ c: Double) -> Color { c >= 90 ? red : c >= 70 ? amber : green }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(text).font(.callout.weight(.semibold)).monospacedDigit()
            }
            .fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(color.opacity(0.13)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .tip(tip)
    }
}

private struct LoadPill: View {
    let name: String
    let load: Double
    let tip: String
    /// Opens where the load is explained.
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Circle().fill(Theme.machineHeat(load)).frame(width: 8, height: 8)
                Text("\(name) \(Int(load))%").font(.callout.weight(.semibold)).monospacedDigit()
            }
            .fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(Theme.machineHeat(load).opacity(0.13)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .tip(tip)
    }
}
