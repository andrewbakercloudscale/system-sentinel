import AppKit
import SentinelCore
import Security
import SwiftUI

/// Which Chrome tab or add-on holds the memory, read from Chrome's own Task Manager, with
/// Close for each tab. Shared, so the Memory tab's card, a row's "Which tabs?" and the Dig in
/// window show the same reading.
@MainActor
final class ChromeTabsStore: ObservableObject {
    static let shared = ChromeTabsStore()

    @Published var rows: [ChromeTasks.Heavy]?
    @Published var reading = false
    @Published var problem: String?
    @Published var readAt: Date?
    @Published var saver: ChromeTasks.MemorySaver?
    /// "Signed by Google" for the Chrome app, and any Chrome helper running from elsewhere.
    @Published var genuine: Bool?
    @Published var strays: [String] = []

    func read(_ model: Model) async {
        guard !reading else { return }
        reading = true
        problem = nil
        saver = ChromeTabs.memorySaver()
        switch await ChromeTabs.readTaskManager() {
        case .success(let tasks):
            rows = ChromeTasks.heavy(tasks) { MemoryStatus.footprint($0) }
            readAt = Date()
        case .failure(let e):
            problem = e.text
        }
        reading = false
        checkGenuine(model)
    }

    func forget(_ pid: Int32) { rows?.removeAll { $0.pid == pid } }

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
                RowButton(title: store.rows == nil ? "Find the heavy tabs" : "Read again", symbol: "magnifyingglass", color: tint,
                          filled: store.rows == nil, busy: store.reading ? "Reading Chrome's Task Manager…" : nil) {
                    Task { await store.read(model) }
                }
                .tip("Reads Chrome's own Task Manager, which opens behind your windows for a second and closes again")
                Spacer(minLength: 0)
                if let at = store.readAt {
                    Text("Read at \(at.formatted(date: .omitted, time: .shortened))").font(.callout).foregroundStyle(.secondary)
                }
            }
            if store.rows == nil, store.problem == nil {
                Text("Chrome tells no other app which tab uses what; its own Task Manager does. This reads it (macOS asks once to allow Accessibility) and lists each tab and add-on by memory, with Close.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let p = store.problem {
                Text(p).font(.callout).foregroundStyle(Theme.heat(100)).fixedSize(horizontal: false, vertical: true)
            }
            if let rows = store.rows {
                let heavy = rows.filter { $0.bytes >= ChromeTasks.heavyBytes }
                Text(heavy.isEmpty ? "No tab or add-on holds 1 GB or more."
                     : "\(heavy.count) tab\(heavy.count == 1 ? "" : "s") or add-on\(heavy.count == 1 ? "" : "s") hold 1 GB or more: worth closing if you are not using \(heavy.count == 1 ? "it" : "them").")
                    .font(.callout.weight(.semibold)).foregroundStyle(heavy.isEmpty ? Color.secondary : Theme.heat(100))
                ForEach(rows.prefix(12)) { row($0) }
                if rows.count > 12 { Text("and \(rows.count - 12) smaller ones").font(.callout).foregroundStyle(.secondary) }
            }
            saverNote
            genuineNote
        }
        .onAppear { if store.saver == nil { store.saver = ChromeTabs.memorySaver() } }
    }

    private func row(_ h: ChromeTasks.Heavy) -> some View {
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
            actions(h)
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 7).fill(colour == .secondary ? Color.primary.opacity(0.04) : colour.opacity(0.1)))
    }

    @ViewBuilder
    private func actions(_ h: ChromeTasks.Heavy) -> some View {
        switch h.kind {
        case .tab, .app:
            RowButton(title: "Show", symbol: "eye", color: tint) {
                if case .failure(let e) = ChromeTabs.show(title: h.titles[0]) { store.problem = e.text }
            }
            .tip("Bring this tab to the front in Chrome")
            RowButton(title: h.titles.count > 1 ? "Close \(h.titles.count)…" : "Close…", symbol: "xmark", color: Theme.heat(100)) {
                Confirm.ask(h.titles.count > 1 ? "Close these \(h.titles.count) Chrome tabs?" : "Close this Chrome tab?",
                            h.titles.joined(separator: "\n"), symbol: "xmark.square.fill", tint: Theme.heat(100),
                            points: ["Frees about \(gb(h.bytes)).",
                                     h.titles.count > 1 ? "They share one process, so only closing all of them frees it." : "Chrome and your other tabs keep running.",
                                     "Anything typed into a form on it and not sent is lost."],
                            undo: "⇧⌘T in Chrome reopens a closed tab.", button: "Close", destructive: true, surface: surface) {
                    var failed: String?
                    for t in h.titles { if case .failure(let e) = ChromeTabs.close(title: t) { failed = e.text } }
                    if let failed { store.problem = failed } else { store.forget(h.pid); model.lastAction = "Closed \(h.titles[0])" }
                }
            }
            .tip("Close this tab. Asks first")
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
