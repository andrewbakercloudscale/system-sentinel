import AppKit
import SentinelCore
import SwiftUI

/// "Dig in" on one app in the Memory tab: what kind of memory its largest process holds,
/// what that most likely means, and what to do. For Chrome, also which parts of Chrome hold
/// the memory and the add-ons installed, to decide which to keep.
struct DigView: View {
    @ObservedObject var model: Model
    let app: Model.MemoryApp

    struct Group: Identifiable {
        var name: String
        var what: String
        var bytes: UInt64
        var count: Int
        var id: String { name }
    }

    typealias Loaded = (report: MemoryDig.Report, role: MemoryDig.Role, groups: [Group], extensions: [ChromeExtensions.Extension])

    @State private var report: MemoryDig.Report?
    @State private var role: MemoryDig.Role?
    @State private var groups: [Group] = []
    @State private var extensions: [ChromeExtensions.Extension] = []
    @State private var problem: String?

    init(model: Model, app: Model.MemoryApp, loaded: Loaded? = nil) {
        self.model = model
        self.app = app
        _report = State(initialValue: loaded?.report)
        _role = State(initialValue: loaded?.role)
        _groups = State(initialValue: loaded?.groups ?? [])
        _extensions = State(initialValue: loaded?.extensions ?? [])
    }

    private var tint: Color { Tab.memory.color }
    private var away: Color { Color(hex: "#d97706") }
    private var gb: (UInt64) -> String { ReportDocument.bytes }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let report, let role {
                    Text(report.headline).font(.title3.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                    facts(report)
                    if !report.parts.isEmpty { parts(report) }
                    Card(title: "Most likely", symbol: "lightbulb.fill", tint: away) {
                        Text(report.likely).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    Card(title: "What to do", symbol: "checklist", tint: tint) {
                        ForEach(Array(report.steps.enumerated()), id: \.offset) { i, s in
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(i + 1).").font(.callout.weight(.bold)).foregroundStyle(tint)
                                Text(s).font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        buttons(role)
                        if let problem { Text(problem).font(.callout).foregroundStyle(Theme.heat(100)).fixedSize(horizontal: false, vertical: true) }
                    }
                    if role.isChrome {
                        if !groups.isEmpty { inside() }
                        addOns()
                    }
                } else {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading \(app.name)…").font(.callout) }
                }
            }
            .padding(18)
        }
        .frame(minWidth: 560, minHeight: 420)
        .task { if report == nil { await load() } }
    }

    private func facts(_ r: MemoryDig.Report) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
            ForEach(r.facts) { f in
                GridRow {
                    Text(f.label).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                    Text(f.value).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func parts(_ r: MemoryDig.Report) -> some View {
        let total = max(r.parts.reduce(0) { $0 + $1.bytes }, 1)
        return Card(title: "What the memory is", symbol: "square.stack.3d.up.fill", tint: tint) {
            ForEach(r.parts) { p in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(p.name).font(.callout.weight(.semibold))
                        Spacer()
                        Text(gb(p.bytes)).font(.callout.weight(.bold)).monospacedDigit()
                    }
                    bar(inRAM: p.bytes > p.away ? p.bytes - p.away : 0, away: p.away, of: total)
                    Text(p.what + (p.away > 0 ? ". \(gb(p.away)) of it compressed or in swap." : "."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func bar(inRAM: UInt64, away awayBytes: UInt64, of total: UInt64) -> some View {
        GeometryReader { g in
            HStack(spacing: 0) {
                Rectangle().fill(tint.gradient).frame(width: g.size.width * Double(inRAM) / Double(total))
                Rectangle().fill(away.gradient).frame(width: g.size.width * Double(awayBytes) / Double(total))
                Spacer(minLength: 0)
            }
            .background(Color.primary.opacity(0.07)).clipShape(Capsule())
        }
        .frame(height: 7)
    }

    @ViewBuilder
    private func buttons(_ role: MemoryDig.Role) -> some View {
        HStack(spacing: 8) {
            if Safety.canKillManually(app.sample), app.sample.pid != getpid() {
                if role == .chromeTab || role == .chromeExtension || role == .chromeGraphics {
                    RowButton(title: "Open Chrome's Task Manager", symbol: "list.bullet.rectangle", color: tint, filled: true) {
                        if case .failure(let e) = ChromeTabs.openTaskManager() { problem = e.text }
                    }
                    .tip("Chrome's own list names the tab or add-on behind each process")
                }
                RowButton(title: "Quit \(app.name)", symbol: "xmark.circle.fill", color: Theme.heat(100), filled: !role.isChrome) {
                    var points = ["\(app.name) is asked to quit the normal way, as ⌘Q would, so it can save first."]
                    if let m = model.memoryText(app.pids) { points.append(m) }
                    Confirm.ask("Quit \(app.name)?", "All of its windows close.", symbol: "xmark.circle.fill", tint: Theme.heat(100),
                                points: points, undo: "Open \(app.name) again to undo.", button: "Quit", surface: DigWindow.surface(app.key)) {
                        model.perform(.quit(pids: app.pids, name: app.name))
                    }
                }
                .tip("Ask it to quit, so it can save first, and give its memory back")
            }
            Spacer(minLength: 0)
        }
    }

    private func inside() -> some View {
        let total = max(groups.reduce(0) { $0 + $1.bytes }, 1)
        return Card(title: "Inside Chrome", symbol: "square.grid.2x2.fill", tint: tint) {
            ForEach(groups) { g in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(g.name).font(.callout.weight(.semibold))
                        Text("\(g.count) process\(g.count == 1 ? "" : "es")").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Text(gb(g.bytes)).font(.callout.weight(.bold)).monospacedDigit()
                    }
                    bar(inRAM: g.bytes, away: 0, of: total)
                    Text(g.what).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                RowButton(title: "Open Chrome's Task Manager", symbol: "list.bullet.rectangle", color: tint) {
                    if case .failure(let e) = ChromeTabs.openTaskManager() { problem = e.text }
                }
                Spacer(minLength: 0)
            }
            Text("Chrome does not tell other apps which tab or add-on each process belongs to; its Task Manager does.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func addOns() -> some View {
        let on = extensions.filter(\.enabled)
        return Card(title: "Add-ons (extensions)", symbol: "puzzlepiece.extension.fill", tint: tint) {
            if extensions.isEmpty {
                Text("None found in Chrome's profile.").font(.callout)
            } else {
                Text("\(on.count) on, \(extensions.count - on.count) off. Each one that is on and reads every site adds its work to every page you open. Turn off the ones you do not use.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                ForEach(extensions) { e in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: e.enabled ? "puzzlepiece.extension.fill" : "puzzlepiece.extension")
                            .foregroundStyle(e.enabled ? tint : Color.secondary).frame(width: 18)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(e.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                                if !e.enabled { Pill(text: "Off", symbol: "pause.fill", color: .gray) }
                                if e.source == .company { Pill(text: "Your company", symbol: "building.2.fill", color: Theme.accent) }
                            }
                            Text(about(e)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        RowButton(title: e.source == .company ? "Details" : (e.enabled ? "Turn off…" : "Manage"), symbol: "switch.2", color: tint) {
                            if case .failure(let err) = ChromeTabs.manageExtensions(id: e.id) { problem = err.text }
                        }
                        .tip("Open this add-on in Chrome's Extensions page, with its on/off switch and Remove")
                    }
                }
                HStack(spacing: 8) {
                    RowButton(title: "Open Chrome's Extensions page", symbol: "puzzlepiece.extension", color: tint) {
                        if case .failure(let err) = ChromeTabs.manageExtensions() { problem = err.text }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func about(_ e: ChromeExtensions.Extension) -> String {
        var bits: [String] = []
        if e.everySite { bits.append("Reads every site you visit") }
        if e.background { bits.append("runs in the background") }
        if bits.isEmpty { bits.append("Works only when you use it") }
        var s = bits.joined(separator: ", ") + "."
        if e.source == .company { s += " Installed by your company: only IT can turn it off." }
        if e.profiles.count > 1 { s += " In \(e.profiles.count) Chrome profiles." }
        return s
    }

    private func load() async {
        let job = Self.job(model, app)
        let out = await Task.detached { job() }.value
        report = out.report
        role = out.role
        groups = out.groups
        extensions = out.extensions
    }

    /// The reading, as work to run off the main thread (or right away, for snapshots).
    static func job(_ model: Model, _ app: Model.MemoryApp) -> @Sendable () -> Loaded {
        let pid = app.sample.pid
        let pids = app.pids
        let path = app.sample.path
        let name = app.name
        let cpu = app.sample.cpu
        let rss = UInt64(app.sample.rssKB) * 1024
        let started = model.started([pid])
        let usage = model.processUsage
        let paths = Dictionary(model.sentinel.latest.map { ($0.pid, $0.path) }, uniquingKeysWith: { a, _ in a })
        return { () -> Loaded in
            let role = MemoryDig.role(path: path, args: ProcessDetail.arguments(pid))
            let f = MemoryDig.read(pid: pid, role: role)
            let r = MemoryDig.report(name: name, pid: pid, role: role, footprint: f, rssBytes: rss, cpu: cpu,
                                     started: started, folder: ProcessDetail.folder(pid))
            guard role.isChrome else { return (r, role, [], []) }
            var sums: [String: Group] = [:]
            for p in pids {
                let ro = MemoryDig.role(path: paths[p] ?? "", args: ProcessDetail.arguments(p))
                let (n, w) = Self.group(ro)
                var g = sums[n] ?? Group(name: n, what: w, bytes: 0, count: 0)
                g.bytes += usage[p]?.footprint ?? 0
                g.count += 1
                sums[n] = g
            }
            return (r, role, sums.values.sorted { $0.bytes > $1.bytes }, ChromeExtensions.installed())
        }
    }

    nonisolated static func group(_ r: MemoryDig.Role) -> (String, String) {
        switch r {
        case .chromeTab: return ("Web pages", "Your tabs. One process can hold several tabs of the same site.")
        case .chromeExtension: return ("Add-ons", "Extensions that run all the time, each in its own process.")
        case .chromeGraphics: return ("Graphics", "Draws every tab and window.")
        case .chromeService: return ("Background services", "Network, storage, audio and similar helpers.")
        case .chromeUI, .chrome: return ("Chrome itself", "Windows, tab bar, menus, history and downloads.")
        default: return ("Other", "")
        }
    }
}

@MainActor
enum DigWindow {
    private static var windows: [String: NSWindow] = [:]

    static func surface(_ key: String) -> String { "dig-\(key)" }

    static func show(_ model: Model, app: Model.MemoryApp) {
        let key = app.key
        if windows[key] == nil {
            let host = NSHostingController(rootView: DigView(model: model, app: app).tipsAndConfirmations(TipCenter(), surface: surface(key)))
            host.sizingOptions = []
            let w = NSWindow(contentViewController: host)
            w.setContentSize(NSSize(width: 640, height: 720))
            w.title = "What \(app.name) is holding"
            w.styleMask = [.titled, .closable, .resizable]
            w.isReleasedWhenClosed = false
            w.center()
            w.dropContentOnClose { windows[key] = nil }
            windows[key] = w
        }
        NSApp.activate()
        if let w = windows[key] { keepOnScreen(w); w.makeKeyAndOrderFront(nil); w.orderFrontRegardless() }
    }
}
