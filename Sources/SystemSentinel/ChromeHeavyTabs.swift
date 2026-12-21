import AppKit
import SentinelCore
import Security
import SwiftUI

/// Which Chrome tab or add-on holds the memory, read from Chrome's own Task Manager, with
/// Close for each tab. Shared, so the Memory tab's card, a row's "Which tabs?" and the Dig in
/// window show the same reading.
/// What one Chrome showed: its processes from the Task Manager, and every tab from its tab strip.
struct ChromeReading: Identifiable {
    let browser: ChromeInstance
    var heavy: [ChromeTasks.Heavy]
    var strip: [ChromeTasks.StripTab]
    var problem: String?
    /// Read without Accessibility: tab names from Chrome over AppleScript, sizes only per page
    /// process, with no way to tell which process serves which tab.
    var limited = false
    /// Page processes of this Chrome that its Task Manager did not name (it shows some only as
    /// "Renderer"), largest first, by this Mac's own measure.
    var unnamed: [(pid: Int32, bytes: UInt64)] = []
    var id: Int32 { browser.pid }
    var unnamedBytes: UInt64 { unnamed.reduce(0) { $0 + $1.bytes } }
    /// Page processes left over that are big enough to be tabs, not just Chrome's spare one.
    var unnamedPages: Bool { unnamedBytes >= 100 << 20 }

    /// Tabs open that the Task Manager did not list.
    var unlisted: [ChromeTasks.StripTab] {
        guard problem == nil else { return strip.filter(\.crashed) }
        let loaded = Set(heavy.flatMap(\.titles))
        return strip.filter { $0.crashed || !loaded.contains($0.title) }
    }
    var loadedTabs: Int { heavy.filter { $0.kind == .tab || $0.kind == .app }.reduce(0) { $0 + $1.titles.count } }
}

/// A tab closed from here, kept so it can be opened again.
struct ClosedTab: Codable, Identifiable, Equatable {
    var title: String
    var url: String
    var bytes: UInt64
    var at: Date
    var id: String { url + "@" + String(at.timeIntervalSince1970) }
}

/// Which Chrome tab or add-on holds the memory, in every Chrome running, read from Chrome's
/// own Task Manager and tab strip, with Show, Sleep and Close for each tab. Shared, so the
/// Memory tab's card, a ring's "Which Chrome tabs?" and the Dig in window show the same reading.
@MainActor
final class ChromeTabsStore: ObservableObject {
    static let shared = ChromeTabsStore()

    @Published var readings: [ChromeReading]?
    @Published var reading = false
    @Published var problem: String?
    /// Accessibility is off, so the reading is the limited one.
    @Published var needsAccess = false
    @Published var note: String?
    @Published var readAt: Date?
    @Published var saver: ChromeTasks.MemorySaver?
    /// "Signed by Google" for the Chrome app, and any Chrome helper running from elsewhere.
    @Published var genuine: Bool?
    @Published var strays: [String] = []
    @Published private(set) var closed: [ClosedTab] = ChromeTabsStore.loadClosed()

    /// Every process, across every Chrome.
    var rows: [ChromeTasks.Heavy]? { readings.map { $0.flatMap(\.heavy) } }

    /// `watch`: a quiet reading for the heavy-tab alarm, which does not ask for Accessibility.
    func read(_ model: Model, watch: Bool = false) async {
        guard !reading else { return }
        reading = true
        problem = nil
        if !watch { note = nil }
        saver = ChromeTabs.memorySaver()
        let trusted = watch ? ChromeTabs.trusted : ChromeTabs.askTrust()
        if !trusted && watch { reading = false; return }
        needsAccess = !trusted
        // Opening a Chrome's Task Manager brings that Chrome forward, which closes the panel
        // under the icon. Note what was showing, so it comes back once the reading is done.
        let panelWasOpen = !watch && NSApp.windows.contains { $0.isVisible && String(describing: type(of: $0)).contains("MenuBarExtra") }
        let windowWasOpen = !watch && PopOut.isOpen
        defer { if trusted, panelWasOpen || windowWasOpen { Self.comeBack(model, panel: panelWasOpen) } }
        var out: [ChromeReading] = []
        for b in ChromeTabs.instances() {
            if !trusted {
                out.append(limitedReading(b, model))
                continue
            }
            let strip = ChromeTabs.stripTabs(b.pid)
            // Nothing alive to measure: opening its Task Manager would only bring that Chrome forward.
            if !strip.isEmpty, strip.allSatisfy(\.crashed) {
                out.append(ChromeReading(browser: b, heavy: [], strip: strip))
                continue
            }
            switch await ChromeTabs.readTaskManager(b.pid) {
            case .success(let tasks):
                var heavy = ChromeTasks.heavy(tasks) { MemoryStatus.footprint($0) }
                for i in heavy.indices { heavy[i].browser = b.pid }
                let listed = Set(tasks.map(\.pid))
                let unnamed = model.sentinel.latest
                    .filter { $0.path.contains("Renderer") && !listed.contains($0.pid) && ProcessDetail.parent($0.pid) == b.pid }
                    .map { (pid: $0.pid, bytes: MemoryStatus.footprint($0.pid) ?? UInt64($0.rssKB) * 1024) }
                    .sorted { $0.bytes > $1.bytes }
                out.append(ChromeReading(browser: b, heavy: heavy, strip: strip, unnamed: unnamed))
            case .failure(let e):
                out.append(ChromeReading(browser: b, heavy: [], strip: strip, problem: e.text))
            }
        }
        if out.isEmpty { problem = "Chrome is not running." }
        readings = out
        readAt = Date()
        reading = false
        if !watch { checkGenuine(model) }
    }

    /// Puts System Sentinel back in front after a reading: the window, or the panel under the icon.
    private static func comeBack(_ model: Model, panel: Bool) {
        // macOS lets an app in front refuse to give way; through Accessibility it cannot.
        NSApp.activate(ignoringOtherApps: true)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if !panel { PopOut.show(model); return }
        let open = NSApp.windows.contains { $0.isVisible && String(describing: type(of: $0)).contains("MenuBarExtra") }
        if !open {
            IconWatch.statusButton?.performClick(nil)
        }
    }

    /// Without Accessibility: your Chrome's tabs by name (AppleScript, macOS asks once under
    /// Automation) and every page process by size, from this Mac's own process list.
    private func limitedReading(_ b: ChromeInstance, _ model: Model) -> ChromeReading {
        let pages = model.sentinel.latest
            .filter { $0.path.contains("Renderer") && ProcessDetail.parent($0.pid) == b.pid }
            .map { (pid: $0.pid, bytes: MemoryStatus.footprint($0.pid) ?? UInt64($0.rssKB) * 1024) }
            .sorted { $0.bytes > $1.bytes }
        var strip: [ChromeTasks.StripTab] = []
        var problem: String?
        if b.own {
            switch ChromeTabs.list() {
            case .success(let tabs): strip = tabs.map { ChromeTasks.StripTab(title: $0.title) }
            case .failure(let e): problem = e.text
            }
        }
        var r = ChromeReading(browser: b, heavy: [], strip: strip, problem: problem, unnamed: pages)
        r.limited = true
        return r
    }

    func forget(_ pid: Int32) {
        guard var r = readings else { return }
        for i in r.indices { r[i].heavy.removeAll { $0.pid == pid } }
        readings = r
    }

    func forgetTab(_ browser: Int32, _ title: String) {
        guard var r = readings else { return }
        for i in r.indices where r[i].browser.pid == browser {
            r[i].strip.removeAll { $0.title == title }
            for j in r[i].heavy.indices { r[i].heavy[j].titles.removeAll { $0 == title } }
            r[i].heavy.removeAll { $0.titles.isEmpty }
        }
        readings = r
    }

    // MARK: Closed here, to reopen

    private static var closedFile: URL { Model.supportDir.appendingPathComponent("closed-tabs.json") }

    private static func loadClosed() -> [ClosedTab] {
        guard Model.snapshotDir == nil, let d = try? Data(contentsOf: closedFile) else { return [] }
        return (try? JSONDecoder().decode([ClosedTab].self, from: d)) ?? []
    }

    func remember(_ t: ClosedTab) {
        closed.removeAll { $0.url == t.url }
        closed.insert(t, at: 0)
        if closed.count > 30 { closed.removeLast(closed.count - 30) }
        saveClosed()
    }

    func drop(_ t: ClosedTab) {
        closed.removeAll { $0 == t }
        saveClosed()
    }

    private func saveClosed() {
        guard Model.snapshotDir == nil else { return }
        try? FileManager.default.createDirectory(at: Model.supportDir, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(closed) { try? d.write(to: Self.closedFile, options: .atomic) }
    }

    // MARK: Heavy-tab alarm

    private var told: [String: Date] = [:]

    /// Every 10 minutes, when the alarm is on: only if one of Chrome's page processes holds the
    /// limit (this Mac's own reading, no Chrome window involved) does it read Chrome's Task
    /// Manager, to name the tab. Each tab is named at most every 12 hours.
    func watch(_ model: Model, limit: UInt64) async -> [ChromeTasks.Heavy] {
        guard ChromeTabs.isRunning, ChromeTabs.trusted, !reading else { return [] }
        let big = model.sentinel.latest.contains { s in
            s.path.contains("Chrome Helper") && s.path.contains("Renderer") && (MemoryStatus.footprint(s.pid) ?? 0) >= limit
        }
        guard big else { return [] }
        await read(model, watch: true)
        let now = Date()
        told = told.filter { now.timeIntervalSince($0.value) < 12 * 3600 }
        let heavy = (rows ?? []).filter { ($0.kind == .tab || $0.kind == .app) && $0.bytes >= limit && told[$0.titles[0]] == nil }
        for h in heavy { told[h.titles[0]] = now }
        return heavy
    }

    /// The tip everyone gives for a Chrome helper using a lot ("is it really Chrome?"), done for
    /// you: Chrome's signature, and every "Google Chrome Helper" process running from inside it.
    private func checkGenuine(_ model: Model) {
        let app = "/Applications/Google Chrome.app"
        strays = Array(Set(model.sentinel.latest.filter { $0.path.contains("Google Chrome Helper") && !$0.path.hasPrefix(app + "/") }
            .map { Model.scrub($0.path) })).sorted()
        Task.detached {
            let ok = Self.signedByGoogle(app)
            await MainActor.run { self.genuine = ok }
        }
    }

    nonisolated static func signedByGoogle(_ path: String) -> Bool {
        var code: SecStaticCode?
        var req: SecRequirement?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
              // Google's Developer ID team.
              SecRequirementCreateWithString("anchor apple generic and certificate leaf[subject.OU] = EQHXZ8M8AV" as CFString, [], &req) == errSecSuccess
        else { return false }
        // The signature and who made it; not every file again, which takes a minute.
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), req) == errSecSuccess
    }
}

struct ChromeHeavyTabs: View {
    @ObservedObject var model: Model
    @ObservedObject var store = ChromeTabsStore.shared
    @Environment(\.confirmSurface) private var surface
    private let tint = Tab.memory.color
    private let amber = Color(hex: "#d97706")
    private var gb: (UInt64) -> String { ReportDocument.bytes }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RowButton(title: store.readings == nil ? "Find the heavy tabs" : "Read again", symbol: "magnifyingglass", color: tint,
                          filled: store.readings == nil, busy: store.reading ? "Reading Chrome's Task Manager…" : nil) {
                    Task { await store.read(model) }
                }
                .tip("Reads every Chrome's own Task Manager (minimised at once, then closed) and its tabs")
                Spacer(minLength: 0)
                if let at = store.readAt {
                    Text("Read at \(at.formatted(date: .omitted, time: .shortened))").font(.callout).foregroundStyle(.secondary)
                }
            }
            if store.readings == nil, store.problem == nil {
                Text("Chrome tells no other app which tab uses what; its own Task Manager does. This reads it in every Chrome running (macOS asks once to allow Accessibility) and lists each tab and add-on by memory, with Show, Sleep and Close.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let p = store.problem {
                Text(p).font(.callout).foregroundStyle(Theme.heat(100)).fixedSize(horizontal: false, vertical: true)
            }
            if store.needsAccess { accessNote }
            if let n = store.note {
                Label(n, systemImage: "moon.zzz.fill").font(.callout.weight(.semibold)).foregroundStyle(tint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let readings = store.readings {
                ForEach(readings) { section($0, many: readings.count > 1) }
            }
            closedList
            saverNote
            genuineNote
        }
        // Read again while showing, so a change made in Chrome's settings appears within seconds.
        .task {
            while !Task.isCancelled {
                let now = ChromeTabs.memorySaver()
                if now != store.saver { store.saver = now }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Why the sizes are per process, not per tab, and the one switch that fixes it.
    private var accessNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Which tab uses what needs Accessibility", systemImage: "lock.shield").font(.callout.weight(.bold)).foregroundStyle(amber)
            Text("Chrome only says which tab uses what memory in its own Task Manager, and System Sentinel needs Accessibility to read it. Until then you see your tabs by name and Chrome's page processes by size, but not which is which. Turn System Sentinel on in the list, then press Read again. On a work Mac that blocks the switch, ask IT for the System Sentinel privacy profile.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Button {
                if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(u) }
            } label: { Label("Open Accessibility settings", systemImage: "gearshape") }
                .buttonStyle(.bordered).tint(amber)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(amber.opacity(0.12)))
    }

    @ViewBuilder
    private func section(_ r: ChromeReading, many: Bool) -> some View {
        let heavy = r.heavy.filter { $0.bytes >= ChromeTasks.heavyBytes }
        VStack(alignment: .leading, spacing: 6) {
            if many {
                Label("\(r.browser.label) · \(r.strip.count) tab\(r.strip.count == 1 ? "" : "s")", systemImage: "globe")
                    .font(.callout.weight(.bold)).padding(.top, 4)
            }
            if let p = r.problem {
                Text(p).font(.callout).foregroundStyle(Theme.heat(100)).fixedSize(horizontal: false, vertical: true)
            } else if r.limited {
                Text(r.unnamed.isEmpty ? "No page processes running." : "\(r.unnamed.count) page process\(r.unnamed.count == 1 ? "" : "es") hold\(r.unnamed.count == 1 ? "s" : "") \(gb(r.unnamedBytes)); the largest \(r.unnamed.prefix(3).map { gb($0.bytes) }.joined(separator: ", ")).\(r.browser.own ? "" : " Its tabs can only be named with Accessibility on.")")
                    .font(.callout.weight(.semibold)).foregroundStyle(r.unnamedBytes >= ChromeTasks.heavyBytes ? Theme.heat(100) : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if r.unnamedPages {
                Text("Chrome's Task Manager did not say which tab \(r.unnamed.count == 1 ? "its page process serves" : "\(r.unnamed.count) of its page processes serve") (it calls them just \"Renderer\"). Together they hold \(gb(r.unnamedBytes)); the largest \(r.unnamed.prefix(3).map { gb($0.bytes) }.joined(separator: ", ")). The tabs below without a size are among them.")
                    .font(.callout.weight(.semibold)).foregroundStyle(r.unnamedBytes >= ChromeTasks.heavyBytes ? Theme.heat(100) : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !r.strip.isEmpty, r.strip.allSatisfy(\.crashed) {
                Text("\(r.strip.count == 1 ? "Its only tab has" : "All \(r.strip.count) of its tabs have") crashed (Chrome shows \"Aw, Snap!\"), so \(r.strip.count == 1 ? "it holds" : "they hold") no memory. This happened before the reading, not because of it. Reload in that window to bring \(r.strip.count == 1 ? "it" : "them") back\(r.browser.own ? "" : ", or quit the program that started this Chrome").")
                    .font(.callout.weight(.semibold)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if r.loadedTabs == 0 && !r.strip.isEmpty {
                Text("None of \(r.strip.count == 1 ? "its tab" : "its \(r.strip.count) tabs") is loaded right now, so they hold no memory. What this Chrome holds is its own browser, graphics and helper processes.")
                    .font(.callout.weight(.semibold)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(heavy.isEmpty ? "No tab or add-on holds 1 GB or more. Largest first:"
                     : "\(heavy.count) tab\(heavy.count == 1 ? "" : "s") or add-on\(heavy.count == 1 ? "" : "s") hold 1 GB or more: worth closing or putting to sleep if you are not using \(heavy.count == 1 ? "it" : "them").")
                    .font(.callout.weight(.semibold)).foregroundStyle(heavy.isEmpty ? Color.secondary : Theme.heat(100))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(r.heavy.prefix(15)) { row($0, browser: r.browser) }
            if r.heavy.count > 15 { Text("and \(r.heavy.count - 15) smaller ones").font(.callout).foregroundStyle(.secondary) }
            ForEach(Array(r.unlisted.enumerated()), id: \.offset) { _, t in unloadedRow(t, browser: r.browser, named: !r.unnamedPages && !r.limited) }
        }
    }

    /// A tab with no process: asleep, or crashed (the "Aw, Snap!" page).
    /// `named`: the Task Manager named every page process, so a tab it did not list has none.
    private func unloadedRow(_ t: ChromeTasks.StripTab, browser: ChromeInstance, named: Bool) -> some View {
        let asleep = named || t.asleep
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: t.crashed ? "exclamationmark.triangle.fill" : asleep ? "moon.zzz.fill" : "questionmark.circle")
                .foregroundStyle(t.crashed ? amber : Color.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                Text(t.crashed ? "Crashed: holds no memory. Show it and reload, or close it."
                     : asleep ? "Asleep: holds no memory until you click it."
                     : t.bytes.map { "Tab · Chrome's tab strip says \(gb($0))" } ?? "Tab · Chrome did not say how much it holds")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 6)
            Text(t.crashed || asleep ? "0 MB" : t.bytes.map(gb) ?? "?").font(.callout.weight(.bold)).foregroundStyle(.secondary).monospacedDigit()
            RowButton(title: "Show", symbol: "eye", color: tint) {
                if case .failure(let e) = ChromeTabs.show(browser: browser.pid, title: t.title) { store.problem = e.text }
            }
            .tip("Bring this tab to the front in Chrome")
            closeButton(titles: [t.title], bytes: t.crashed || asleep ? 0 : t.bytes, browser: browser, pid: nil)
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.03)))
    }

    private func row(_ h: ChromeTasks.Heavy, browser: ChromeInstance) -> some View {
        let colour = h.bytes >= ChromeTasks.heavyBytes ? Theme.heat(100) : h.bytes >= ChromeTasks.largeBytes ? amber : Color.secondary
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol(h.kind)).foregroundStyle(colour).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(h.titles.first ?? "").font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                Text(([kindText(h)] + (h.titles.count > 1 ? ["with \(h.titles.dropFirst().prefix(2).joined(separator: ", "))\(h.titles.count > 3 ? " and \(h.titles.count - 3) more" : "")"] : []) + ["pid \(h.pid)"])
                    .joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.tail)
            }
            Spacer(minLength: 6)
            Text(gb(h.bytes)).font(.callout.weight(.bold)).foregroundStyle(colour == .secondary ? Color.primary : colour).monospacedDigit()
            actions(h, browser: browser)
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 7).fill(colour == .secondary ? Color.primary.opacity(0.04) : colour.opacity(0.1)))
    }

    private func closeButton(titles: [String], bytes: UInt64?, browser: ChromeInstance, pid: Int32?) -> some View {
        RowButton(title: titles.count > 1 ? "Close \(titles.count)…" : "Close…", symbol: "xmark", color: Theme.heat(100)) {
            Confirm.ask(titles.count > 1 ? "Close these \(titles.count) Chrome tabs?" : "Close this Chrome tab?",
                        titles.joined(separator: "\n"), symbol: "xmark.square.fill", tint: Theme.heat(100),
                        points: [bytes.map { $0 > 0 ? "Frees about \(gb($0))." : "It holds no memory now; this just tidies it away." } ?? "Frees whatever it holds.",
                                 titles.count > 1 ? "They share one process, so only closing all of them frees it." : "Chrome and your other tabs keep running.",
                                 "Anything typed into a form on it and not sent is lost."],
                        undo: "Closed tabs below opens it again (your own Chrome), or ⇧⌘T in Chrome.", button: "Close", destructive: true, surface: surface) {
                var failed: String?
                for t in titles {
                    let address = browser.own ? ChromeTabs.url(title: t) : nil
                    if case .failure(let e) = ChromeTabs.close(browser: browser.pid, title: t) { failed = e.text; continue }
                    if let address { store.remember(ClosedTab(title: t, url: address, bytes: titles.count == 1 ? bytes ?? 0 : 0, at: Date())) }
                    store.forgetTab(browser.pid, t)
                }
                if let failed { store.problem = failed } else {
                    if let pid { store.forget(pid) }
                    model.lastAction = "Closed \(titles[0])"
                }
            }
        }
        .tip("Close this tab. Asks first, and keeps its address to reopen")
    }

    @ViewBuilder
    private func actions(_ h: ChromeTasks.Heavy, browser: ChromeInstance) -> some View {
        switch h.kind {
        case .tab, .app:
            RowButton(title: "Show", symbol: "eye", color: tint) {
                if case .failure(let e) = ChromeTabs.show(browser: browser.pid, title: h.titles[0]) { store.problem = e.text }
            }
            .tip("Bring this tab to the front in Chrome")
            if browser.own {
                RowButton(title: "Sleep", symbol: "moon.zzz", color: tint) {
                    if case .failure(let e) = ChromeTabs.openDiscards() { store.problem = e.text; return }
                    store.note = "Chrome opened its Discards page. On the row for “\(h.titles[0])”, click Urgent discard: the tab stays in your tab strip, frees about \(gb(h.bytes)), and reloads when you click it. Chrome lets no other app do this itself."
                }
                .tip("Put this tab to sleep without closing it, from Chrome's own Discards page")
            }
            closeButton(titles: h.titles, bytes: h.bytes, browser: browser, pid: h.pid)
        case .addOn:
            RowButton(title: "Turn off…", symbol: "switch.2", color: tint) {
                let id = ChromeExtensions.installed().first { $0.name == h.titles[0] }?.id
                if case .failure(let e) = ChromeTabs.manageExtensions(id: id) { store.problem = e.text }
            }
            .tip("Open this add-on in Chrome's Extensions page, with its on/off switch and Remove")
        case .subframe, .other:
            RowButton(title: "End…", symbol: "xmark.octagon", color: Theme.heat(100)) {
                Confirm.ask("End this part of a page?", h.titles[0], symbol: "xmark.octagon.fill", tint: Theme.heat(100),
                            points: ["Something embedded in another page (a video, an ad or a sign-in box). Chrome shows a sad face where it was.",
                                     "Frees about \(gb(h.bytes))."],
                            undo: "Reload the page to bring it back.", button: "End", destructive: true, surface: surface) {
                    model.perform(.kill(pids: [h.pid], label: "End \(h.titles[0])"))
                    store.forget(h.pid)
                }
            }
            .tip("Stop just this embedded part. Asks first")
        }
    }

    /// Tabs closed from here, to open again in one click.
    @ViewBuilder
    private var closedList: some View {
        if !store.closed.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Label("Closed here", systemImage: "arrow.uturn.backward.circle").font(.callout.weight(.semibold)).padding(.top, 4)
                ForEach(store.closed.prefix(8)) { t in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.title).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                            Text([URL(string: t.url)?.host ?? t.url, t.at.formatted(date: .abbreviated, time: .shortened)]
                                 .joined(separator: " · ") + (t.bytes > 0 ? " · freed \(gb(t.bytes))" : ""))
                                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        RowButton(title: "Reopen", symbol: "arrow.uturn.backward", color: tint) {
                            if ChromeTabs.reopen(t.url) { store.drop(t) } else { store.problem = "That address cannot be opened." }
                        }
                        .tip("Open it again in Chrome")
                        RowButton(title: "Forget", symbol: "trash", color: Color.secondary) { store.drop(t) }
                            .tip("Remove it from this list. Nothing else changes")
                    }
                }
            }
        }
    }

    /// Why some tabs say "Inactive" and others never do, and where to change it.
    private var saverNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "moon.zzz.fill").foregroundStyle(tint)
                Text(store.saver.map { $0.on ? "Chrome's Memory Saver is on (\($0.levelName))" : "Chrome's Memory Saver is off" } ?? "Chrome's Memory Saver")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                RowButton(title: "Change in Chrome…", symbol: "gearshape", color: tint, filled: store.saver?.on == false) {
                    if case .failure(let e) = ChromeTabs.openPerformanceSettings() { store.problem = e.text }
                }
                .tip("Opens Chrome's Performance settings: Memory Saver, Moderate, Balanced or Maximum, and sites to keep active")
            }
            Text("Memory Saver is what makes tabs \"Inactive\": it puts unused tabs to sleep and wakes them when clicked. It never does that to a tab playing sound or video, using the camera, microphone or screen sharing, with a form half filled in, or on its \"Always keep these sites active\" list, so a video site like DStv can stay awake and keep its memory. Maximum puts tabs to sleep soonest; Chrome has no setting for the minutes. Close the heavy ones above, or pause the video before you leave the tab.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var genuineNote: some View {
        if let ok = store.genuine {
            Label(ok && store.strays.isEmpty ? "Chrome is genuine: signed by Google, and every Chrome helper runs from inside it"
                  : ok ? "Chrome is signed by Google, but Chrome helpers are running from elsewhere: \(store.strays.joined(separator: ", "))"
                  : "Chrome's signature could not be confirmed as Google's. Reinstall Chrome from google.com/chrome",
                  systemImage: ok && store.strays.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(ok && store.strays.isEmpty ? Color.secondary : Theme.heat(100))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func symbol(_ k: ChromeTasks.Kind) -> String {
        switch k {
        case .tab: return "rectangle.on.rectangle"
        case .addOn: return "puzzlepiece.extension.fill"
        case .subframe: return "rectangle.inset.filled"
        case .app: return "app.fill"
        case .other: return "gearshape"
        }
    }

    private func kindText(_ h: ChromeTasks.Heavy) -> String {
        switch h.kind {
        case .tab: return "Tab"
        case .addOn: return "Add-on"
        case .subframe: return "Embedded in another page"
        case .app: return "Web app"
        case .other: return "Chrome"
        }
    }
}

/// On the Memory tab when Chrome holds a lot: the heavy tabs, Memory Saver and the genuine check.
struct ChromeTabsCard: View {
    @ObservedObject var model: Model

    static func shown(_ model: Model) -> Bool {
        ChromeTabs.isRunning && model.memoryApps.contains { $0.name.contains("Chrome") && $0.bytes >= 1 << 30 }
    }

    var body: some View {
        let chrome = model.memoryApps.first { $0.name.contains("Chrome") }
        Card(title: "Chrome tabs", symbol: "rectangle.on.rectangle", tint: Tab.memory.color) {
            if let chrome {
                Text("Chrome holds \(ReportDocument.bytes(chrome.bytes)) in \(chrome.pids.count) processes. Most of it is tabs.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            ChromeHeavyTabs(model: model)
        }
        .id("chrome-tabs")
    }
}
