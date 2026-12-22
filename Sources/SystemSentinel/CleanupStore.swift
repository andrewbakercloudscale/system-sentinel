import AppKit
import SentinelCore
import SwiftUI

/// Automatic clean-up: the user's choices, the schedule, and the runs. Everything it moves
/// goes to the Trash; emptying old Trash items is a separate permission. See Cleanup.swift
/// and docs/plan-auto-cleanup.md.
@MainActor
final class CleanupStore: ObservableObject {
    static let settingsKey = "cleanup.settings.v1"
    static let askedKey = "cleanup.asked.v1"
    static let clockKey = "cleanup.clock.v1"

    struct Size: Equatable { var count: Int; var bytes: UInt64 }
    struct Preview: Equatable {
        var by: [CleanupCategory: Size] = [:]
        /// Trash items past the keep limit; nil when the Trash cannot be read.
        var oldTrash: Size?
        var at = Date()
        var settings = CleanupSettings()
    }

    @Published private(set) var settings: CleanupSettings
    /// The settings are the organisation's MDM defaults: the person has not saved their own yet.
    @Published private(set) var fromOrganisation = false
    @Published private(set) var preview: Preview?
    @Published private(set) var measuring = false
    @Published private(set) var running = false
    @Published private(set) var runs: [CleanupRun] = []
    /// The last 100 runs, newest last, per category; kept after the 30-day log lets them go.
    @Published private(set) var history: [CleanupHistoryEntry] = []

    weak var storage: StorageStore?
    private let log: CleanupLog
    private let historyLog: CleanupHistory
    private let readOnly: Bool
    private var pending: CleanupSettings?

    /// Whether the setup screen has been answered (Save or Not now).
    static var asked: Bool {
        get { UserDefaults.standard.bool(forKey: askedKey) }
        set { UserDefaults.standard.set(newValue, forKey: askedKey) }
    }

    /// When the schedule started counting (the first save with anything ticked).
    private var clock: Date? {
        get { UserDefaults.standard.object(forKey: Self.clockKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: Self.clockKey) }
    }

    init(supportDir: URL, readOnly: Bool) {
        self.readOnly = readOnly
        log = CleanupLog(fileURL: readOnly ? nil : supportDir.appendingPathComponent("cleanup-log.json"))
        runs = log.runs
        historyLog = CleanupHistory(fileURL: readOnly ? nil : supportDir.appendingPathComponent("cleanup-history.json"), seed: log.runs)
        history = historyLog.entries
        if let d = UserDefaults.standard.data(forKey: Self.settingsKey), let s = try? JSONDecoder().decode(CleanupSettings.self, from: d) {
            settings = s
        } else if let m = Managed.cleanupDefaults {
            // The organisation's starting point, until the person saves their own.
            settings = m
            fromOrganisation = true
        } else {
            settings = CleanupSettings()
        }
        // Ticked before the clock existed: start counting now, so the schedule still runs.
        if !readOnly, settings.anything, clock == nil { clock = Date() }
    }

    func save(_ s: CleanupSettings) {
        guard s != settings || !Self.asked else { Self.asked = true; return }
        settings = s
        Self.asked = true
        fromOrganisation = false
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: Self.settingsKey) }
        // The schedule counts from the first save, so ticking a box never starts a run at once.
        if s.anything, clock == nil { clock = Date() }
        if !s.anything { clock = nil }
    }

    var lastRun: CleanupRun? { runs.last }

    /// "Last run Sat 12 Dec at 14:05 (2 days ago, on schedule): cleaned 3.2 GB ...".
    static func lastRunText(_ r: CleanupRun?, history: CleanupHistoryEntry? = nil) -> String {
        guard let r else {
            guard let h = history else { return "Not run yet." }
            return "Last run \(h.date.formatted(.relative(presentation: .named))): \(ReportDocument.bytes(h.clearedBytes)) cleared."
        }
        let when = r.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
        let ago = r.date.formatted(.relative(presentation: .named))
        let why = ["schedule": "on schedule", "lowSpace": "free space was low", "manual": "Run now"][r.trigger.rawValue] ?? ""
        var t = "Last run \(when) (\(ago), \(why)): "
        let kept = r.moved.filter { !r.putBack.contains($0.path) }
        guard r.cleanedBytes > 0 || !r.moved.isEmpty else { return t + "nothing needed cleaning." }
        t += "cleaned \(ReportDocument.bytes(r.cleanedBytes))"
        var parts: [String] = []
        if !kept.isEmpty { parts.append("\(ReportDocument.bytes(r.keptBytes)) in \(kept.count) item\(kept.count == 1 ? "" : "s") moved to the Trash") }
        if r.emptiedCount > 0 { parts.append("\(ReportDocument.bytes(r.emptiedBytes)) of old Trash items deleted") }
        if !r.putBack.isEmpty { parts.append("\(r.putBack.count) put back") }
        if !parts.isEmpty { t += ": " + parts.joined(separator: ", ") }
        return t + "."
    }

    /// "Last 30 days: 4 runs, 9.1 GB cleaned."
    var monthText: String? {
        let t = CleanupLog.total(runs, since: Date().addingTimeInterval(-CleanupLog.keepDays * 86_400))
        guard t.runs > 1 else { return nil }
        return "Last 30 days: \(t.runs) runs, \(ReportDocument.bytes(t.bytes)) cleaned."
    }

    /// "All 12 runs since 3 Oct: 41.2 GB cleared."
    var historyTotalText: String? {
        guard let first = history.first else { return nil }
        let bytes = history.reduce(UInt64(0)) { $0 + $1.clearedBytes }
        let n = history.count
        return "\(n == 1 ? "1 run" : "All \(n) runs") since \(first.date.formatted(.dateTime.day().month(.abbreviated).year())): \(ReportDocument.bytes(bytes)) cleared."
    }

    var nextRun: Date? {
        guard settings.anything, let start = [clock, lastRun?.date].compactMap({ $0 }).max() else { return nil }
        return start.addingTimeInterval(settings.schedule.seconds)
    }

    /// "Next run Fri 18 Dec at 23:33 (in 6 hours)", or why there is none.
    var nextRunText: String {
        guard settings.anything else { return "Next run: none, nothing is ticked." }
        guard let n = nextRun else { return "Next run: once you save." }
        if n <= Date() { return "Next run: within a minute, while System Sentinel is open." }
        let when = n.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
        return "Next run \(when) (\(n.formatted(.relative(presentation: .named))), \(settings.schedule.title.lowercased()))."
    }

    // MARK: Schedule

    /// Called every minute by the storage timer.
    func tick(disk: DiskSpace?) {
        guard !readOnly, !running else { return }
        let free = disk.map { $0.total == 0 ? 100 : Double($0.available) / Double($0.total) * 100 }
        if let why = Cleanup.due(settings, clock: clock, lastRun: lastRun?.date, freePercent: free, now: Date()) {
            run(why, settings: settings)
        }
    }

    // MARK: What the Mac looks like now

    private func context(deadline: TimeInterval) -> CleanupContext {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        let apps = ["/Applications", home.appendingPathComponent("Applications").path].flatMap { dir in
            ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        }
        return CleanupContext(home: home, temp: fm.temporaryDirectory, running: running,
                              nodeModules: storage?.found.nodeModules.map(\.path) ?? [], installedApps: apps,
                              own: Bundle.main.bundleIdentifier, deadline: Date().addingTimeInterval(deadline))
    }

    /// Every path any of the user's processes has open. Nil when lsof could not answer, in which
    /// case nothing is moved: what is open is not known.
    nonisolated static func openFiles() -> Set<String>? {
        let out = StorageStore.run("/usr/sbin/lsof", ["-nPw", "-b", "-Fn", "-u", "\(getuid())"])
        let names = out.split(separator: "\n").compactMap { $0.hasPrefix("n/") ? String($0.dropFirst()) : nil }
        return names.isEmpty ? nil : Set(names)
    }

    // MARK: Measuring

    /// What each category would move with `s`'s age limits, ticked or not, for the sizes beside
    /// each row. A repeat for the same choices within 10 minutes is skipped.
    func measure(_ s: CleanupSettings) {
        guard !readOnly else { return }
        if let p = preview, p.settings.ages == s.ages, p.settings.exclusions == s.exclusions,
           p.settings.trashKeepDays == s.trashKeepDays, Date().timeIntervalSince(p.at) < 600 { return }
        guard !measuring else { pending = s; return }
        measuring = true
        let ctx = context(deadline: 90)
        let full = Permissions.hasFullDiskAccess()
        let trashURL = ctx.home.appendingPathComponent(".Trash")
        let recorded = log.trashedAt
        Task.detached(priority: .utility) {
            let items = Cleanup.plan(s, ctx: ctx, only: Set(CleanupCategory.allCases))
            var by: [CleanupCategory: Size] = [:]
            for i in items { by[i.category, default: Size(count: 0, bytes: 0)].count += 1; by[i.category]!.bytes += i.bytes }
            var trash: Size?
            if full {
                let old = Cleanup.oldTrash(trashURL, keepDays: s.trashKeepDays, now: Date(), recorded: recorded)
                trash = Size(count: old.count, bytes: old.reduce(0) { $0 + $1.bytes })
            }
            let result = Preview(by: by, oldTrash: trash, at: Date(), settings: s)
            await MainActor.run {
                self.preview = result
                self.measuring = false
                if let next = self.pending { self.pending = nil; self.measure(next) }
            }
        }
    }

    // MARK: Running

    func run(_ trigger: CleanupRun.Trigger, settings s: CleanupSettings) {
        guard !readOnly, !running, s.anything else { return }
        running = true
        let ctx = context(deadline: 300)
        let trashURL = ctx.home.appendingPathComponent(".Trash")
        let recorded = log.trashedAt
        Task.detached(priority: .background) {
            var run = CleanupRun(date: Date(), trigger: trigger)
            var problem: String?
            if !s.enabled.isEmpty {
                if let open = CleanupStore.openFiles() {
                    var c = ctx
                    c.open = Set(open.map(Cleanup.norm))
                    let items = Cleanup.plan(s, ctx: c)
                    run = Cleanup.trash(items, at: run.date, trigger: trigger) { url in
                        var to: NSURL?
                        try FileManager.default.trashItem(at: url, resultingItemURL: &to)
                        return to as URL?
                    }
                } else {
                    problem = "Could not check which files are open, so nothing was moved. It tries again next time."
                }
            }
            if s.emptyTrash {
                let old = Cleanup.oldTrash(trashURL, keepDays: s.trashKeepDays, now: Date(), recorded: recorded)
                let gone = Cleanup.remove(old, trash: trashURL) { try FileManager.default.removeItem(at: $0) }
                run.emptiedCount = gone.count
                run.emptiedBytes = gone.bytes
            }
            let done = run, issue = problem
            await MainActor.run { self.finished(done, problem: issue) }
        }
    }

    private func finished(_ run: CleanupRun, problem: String?) {
        running = false
        // A run that found nothing still counts, so the schedule moves on.
        log.add(run)
        runs = log.runs
        historyLog.record(run)
        history = historyLog.entries
        let moved = run.movedBytes
        storage?.movedToTrash(Set(run.moved.map(\.path)), bytes: moved)
        if run.emptiedBytes > 0 { storage?.found.places["trash"].map { storage?.found.places["trash"] = $0 > run.emptiedBytes ? $0 - run.emptiedBytes : 0 } }
        storage?.readDisk()
        var parts: [String] = []
        if !run.moved.isEmpty { parts.append("moved \(ReportDocument.bytes(moved)) to the Trash") }
        if run.emptiedCount > 0 { parts.append("deleted \(run.emptiedCount) old Trash item\(run.emptiedCount == 1 ? "" : "s") (\(ReportDocument.bytes(run.emptiedBytes)))") }
        if let problem {
            storage?.toast(Model.Toast(ok: false, title: "Clean-up did not run", detail: problem))
        } else if !parts.isEmpty || run.trigger == .manual {
            let title = parts.isEmpty ? "Clean-up: nothing to move" : "Clean-up " + parts.joined(separator: ", ")
            let detail = run.failed.isEmpty ? (run.moved.isEmpty ? nil : "Put back from the Storage tab, or from the Trash, until it is emptied.")
                : "\(run.failed.count) item\(run.failed.count == 1 ? "" : "s") could not be moved and were left."
            storage?.toast(Model.Toast(ok: true, title: title, detail: detail))
        }
        preview = nil
    }

    /// Moves a run's items back from the Trash where nothing has taken their place.
    func putBack(_ run: CleanupRun) {
        let records = run.moved.filter { !run.putBack.contains($0.path) }
        Task.detached {
            let back = Cleanup.putBack(records)
            await MainActor.run {
                var r = run
                r.putBack += back
                self.log.update(r)
                self.runs = self.log.runs
                self.historyLog.record(r)
                self.history = self.historyLog.entries
                let bytes = records.filter { back.contains($0.path) }.reduce(UInt64(0)) { $0 + $1.bytes }
                if let t = self.storage?.found.places["trash"] { self.storage?.found.places["trash"] = t > bytes ? t - bytes : 0 }
                self.storage?.toast(Model.Toast(ok: !back.isEmpty, title: back.isEmpty ? "Nothing to put back" : "Put back \(back.count) item\(back.count == 1 ? "" : "s") (\(ReportDocument.bytes(bytes)))",
                                                detail: back.count < records.count ? "Items already gone from the Trash, or replaced since, were left." : nil))
            }
        }
    }
}

// MARK: Views

private let cleanTint = Tab.storage.color

private func daysLabel(_ d: Int) -> String {
    d == 365 ? "1 year" : d == 1 ? "1 day" : "\(d) days"
}

/// One category: tick-box, what it is, its size now, and its age limit when ticked.
struct CleanupCategoryRow: View {
    let category: CleanupCategory
    @Binding var settings: CleanupSettings
    let size: CleanupStore.Size?
    let measuring: Bool

    private var on: Binding<Bool> {
        Binding(get: { settings.enabled.contains(category) },
                set: { if $0 { settings.enabled.insert(category) } else { settings.enabled.remove(category) } })
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: on).toggleStyle(.checkbox).labelsHidden().padding(.top, 2)
            SymbolTile(symbol: category.symbol, color: cleanTint, size: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(category.title).font(.callout.weight(.semibold))
                Text(category.about).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !category.dayChoices.isEmpty, let d = settings.days(category) {
                    HStack(spacing: 6) {
                        Text(category == .downloads ? "Not opened for" : category == .installers ? "In Downloads for" : "Untouched for")
                            .font(.caption)
                        ChipPicker(options: category.dayChoices.map(daysLabel),
                                   selection: Binding(get: { daysLabel(d) },
                                                      set: { l in if let v = category.dayChoices.first(where: { daysLabel($0) == l }) { settings.setDays(category, v) } }),
                                   color: cleanTint)
                    }
                }
            }
            Spacer(minLength: 8)
            Group {
                if let size, size.bytes > 0 {
                    Text(ReportDocument.bytes(size.bytes)).font(.callout.weight(.bold)).monospacedDigit()
                } else if measuring {
                    ProgressView().controlSize(.small)
                } else if size != nil {
                    Text("none now").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 64, alignment: .trailing)
        }
    }
}

/// The permission to delete old Trash items, with its minimum.
struct CleanupTrashRow: View {
    @Binding var settings: CleanupSettings
    let size: CleanupStore.Size?
    let fullAccess: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: $settings.emptyTrash).toggleStyle(.checkbox).labelsHidden().padding(.top, 2)
            SymbolTile(symbol: "trash.slash", color: Theme.heat(100), size: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text("Empty old items from the Trash").font(.callout.weight(.semibold))
                Text("Deletes for good only what has been in the Trash longer than the minimum. Newer items always stay, even when the disk is nearly full.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text("Keep at least").font(.caption)
                    ChipPicker(options: CleanupSettings.trashKeepChoices.map(daysLabel),
                               selection: Binding(get: { daysLabel(settings.trashKeepDays) },
                                                  set: { l in settings.trashKeepDays = CleanupSettings.trashKeepChoices.first { daysLabel($0) == l } ?? 7 }),
                               color: Theme.heat(100))
                }
                if !fullAccess {
                    HStack(spacing: 6) {
                        Text("macOS only lets System Sentinel see the Trash with Full Disk Access.").font(.caption).foregroundStyle(.orange)
                        RowButton(title: "Open settings", symbol: "lock.open") { Permissions.showFullDiskAccess() }
                    }
                }
            }
            Spacer(minLength: 8)
            Group {
                if let size, size.bytes > 0 { Text(ReportDocument.bytes(size.bytes)).font(.callout.weight(.bold)).monospacedDigit() }
                else if size != nil { Text("none now").font(.caption).foregroundStyle(.secondary) }
            }
            .frame(minWidth: 64, alignment: .trailing)
        }
    }
}

/// Settings, Clean-up. Edited through the Settings draft, saved with Save.
struct CleanupSettingsCard: View {
    @ObservedObject var store: CleanupStore
    @Binding var settings: CleanupSettings
    let dirty: Bool
    @State private var exclusions = ""

    var body: some View {
        Card(title: "Automatic clean-up", symbol: "sparkles", tint: cleanTint) {
            Text("Nothing runs until you tick it. Files only go to the Trash, where you can put them back; emptying the Trash is its own choice below.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if store.fromOrganisation {
                Label("\(Managed.organization ?? "Your organisation") ticked these as a starting point. Change anything you like: once you save, your choice stays.",
                      systemImage: "building.2")
                    .font(.callout.weight(.semibold)).foregroundStyle(cleanTint).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(CleanupCategory.allCases) { c in
                CleanupCategoryRow(category: c, settings: $settings, size: store.preview?.by[c] ?? (store.preview == nil ? nil : .init(count: 0, bytes: 0)),
                                   measuring: store.measuring)
            }
            Divider()
            CleanupTrashRow(settings: $settings, size: store.preview?.oldTrash, fullAccess: Permissions.hasFullDiskAccess())
            Divider()
            HStack {
                Text("Run")
                ChipPicker(options: CleanupSettings.Schedule.allCases.map(\.title),
                           selection: Binding(get: { settings.schedule.title },
                                              set: { t in settings.schedule = CleanupSettings.Schedule.allCases.first { $0.title == t } ?? .weekly }),
                           color: cleanTint)
                Spacer()
            }
            HStack {
                Text("And at once when free space is under")
                ChipPicker(options: CleanupSettings.lowSpaceChoices.map { $0 == 0 ? "Off" : "\($0)%" },
                           selection: Binding(get: { settings.lowSpacePercent == 0 ? "Off" : "\(settings.lowSpacePercent)%" },
                                              set: { t in settings.lowSpacePercent = Int(t.dropLast()) ?? 0 }),
                           color: cleanTint)
                Spacer()
            }
            HStack {
                Text("Never touch")
                TextField("folders or names, separated by commas, e.g. ~/Library/Caches/JetBrains", text: $exclusions)
                    .textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 3) {
                Label(CleanupStore.lastRunText(store.lastRun, history: store.history.last), systemImage: "clock.arrow.circlepath")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                if let m = store.monthText { Text(m).font(.callout) }
                Label(store.nextRunText, systemImage: "calendar")
                    .font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if dirty { Text("Save first: Run now uses the saved choices.").font(.callout).foregroundStyle(.orange) }
            }
            HStack(spacing: 8) {
                if store.running {
                    BusyButton(title: "Cleaning…")
                } else {
                    RowButton(title: "Run now", symbol: "play.fill", color: cleanTint, filled: true) { CleanupStore.confirmRun(store) }
                        .disabled(dirty || store.settings.enabled.isEmpty && !store.settings.emptyTrash)
                        .tip(dirty ? "Save first: Run now uses the saved choices" : "Run the ticked categories now")
                }
                RowButton(title: "History", symbol: "list.bullet.rectangle", color: cleanTint) { CleanupHistoryWindow.show(store) }
                    .disabled(store.history.isEmpty)
                    .tip(store.history.isEmpty ? "Not run yet" : "Every run: when, why and how much it cleared")
                RowButton(title: "Review choices", symbol: "slider.horizontal.3", color: cleanTint) { CleanupSetupWindow.show(store) }
                    .tip("Open the setup screen from the first launch")
                Spacer(minLength: 0)
            }
        }
        .onAppear {
            exclusions = settings.exclusions.joined(separator: ", ")
            store.measure(settings)
        }
        .onChange(of: exclusions) { _, t in
            let parsed = Cleanup.parseExclusions(t)
            if parsed != settings.exclusions { settings.exclusions = parsed }
        }
        .onChange(of: settings.exclusions) { _, e in
            if Cleanup.parseExclusions(exclusions) != e { exclusions = e.joined(separator: ", ") }
        }
        .onChange(of: settings.ages) { _, _ in store.measure(settings) }
        .onChange(of: settings.trashKeepDays) { _, _ in store.measure(settings) }
    }
}

extension CleanupStore {
    /// Asks before a run by hand, saying what it will move.
    static func confirmRun(_ store: CleanupStore) {
        let s = store.settings
        let names = CleanupCategory.allCases.filter { s.enabled.contains($0) }.map(\.title)
        var text = names.isEmpty ? "" : "Moves to the Trash: \(names.joined(separator: ", ")). You can put them back until the Trash is emptied."
        if s.emptyTrash { text += (text.isEmpty ? "" : " ") + "Deletes Trash items older than \(daysLabel(s.trashKeepDays)) for good." }
        StorageStore.confirm("Clean up now?", text, button: s.enabled.isEmpty ? "Empty old Trash items" : "Move to Trash") {
            store.run(.manual, settings: s)
        }
    }
}

/// The setup screen: shown once at first launch (or the first launch after the update that
/// added it), and again from Settings, Review choices.
struct CleanupSetupView: View {
    @ObservedObject var store: CleanupStore
    @State var settings: CleanupSettings
    var close: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "sparkles", color: cleanTint, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set up automatic clean-up").font(.title2.weight(.bold))
                    Text("Tick what System Sentinel may tidy for you. You can change this any time in Settings.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Label("Nothing is on until you tick it.", systemImage: "checkmark.square")
                Label("Files are only moved to the Trash, so you can put them back.", systemImage: "trash")
                Label("Photos, Music, Movies, Documents, Desktop and Mail are never touched.", systemImage: "lock.shield")
            }
            .font(.callout)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(CleanupCategory.allCases) { c in
                        CleanupCategoryRow(category: c, settings: $settings,
                                           size: store.preview?.by[c] ?? (store.preview == nil ? nil : .init(count: 0, bytes: 0)),
                                           measuring: store.measuring)
                    }
                    Divider()
                    CleanupTrashRow(settings: $settings, size: store.preview?.oldTrash, fullAccess: Permissions.hasFullDiskAccess())
                    Divider()
                    HStack {
                        Text("Run")
                        ChipPicker(options: CleanupSettings.Schedule.allCases.map(\.title),
                                   selection: Binding(get: { settings.schedule.title },
                                                      set: { t in settings.schedule = CleanupSettings.Schedule.allCases.first { $0.title == t } ?? .weekly }),
                                   color: cleanTint)
                        Text("and at once when the disk is under \(settings.lowSpacePercent == 0 ? "10" : "\(settings.lowSpacePercent)")% free")
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
                .padding(.vertical, 4).padding(.trailing, 8)
            }
            HStack {
                Spacer()
                Button("Not now") {
                    CleanupStore.asked = true
                    close()
                }
                .tip("Leave everything off. Settings, Automatic clean-up has it any time")
                Button {
                    store.save(settings)
                    // Settings open with unsaved edits: keep them in step with what was just saved.
                    if let m = Model.current, m.settingsEdits != nil { m.settingsEdits?.cleanup = settings }
                    close()
                } label: { Label("Save", systemImage: "checkmark").frame(minWidth: 60) }
                    .buttonStyle(.borderedProminent).tint(cleanTint)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 620, height: 760)
        .onAppear { store.measure(settings) }
        .onChange(of: settings.ages) { _, _ in store.measure(settings) }
        .onChange(of: settings.trashKeepDays) { _, _ in store.measure(settings) }
    }
}

@MainActor
enum CleanupSetupWindow {
    private static var window: NSWindow?

    static func showOnce(_ store: CleanupStore) {
        guard !CleanupStore.asked else { return }
        show(store)
    }

    static func show(_ store: CleanupStore) {
        if window == nil {
            let host = NSHostingController(rootView: CleanupSetupView(store: store, settings: store.settings) { window?.close() })
            host.sizingOptions = []
            let w = NSWindow(contentViewController: host)
            w.setContentSize(NSSize(width: 620, height: 760))
            w.title = "Automatic clean-up"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            w.dropContentOnClose { window = nil }
            window = w
        }
        NSApp.activate()
        if let w = window { keepOnScreen(w) }
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}

/// Storage tab: what clean-up does, its last run with Put back, and what waits in the Trash.
struct CleanupCard: View {
    @ObservedObject var store: CleanupStore
    @ObservedObject var storage: StorageStore
    @State private var details = false

    var body: some View {
        let s = store.settings
        Card(title: "Automatic clean-up", symbol: "sparkles", tint: cleanTint) {
            if !s.anything {
                HStack {
                    Text("Off. Nothing is moved until you choose what may be.").font(.callout)
                    Spacer()
                    RowButton(title: "Set up", symbol: "slider.horizontal.3", filled: true) { CleanupSetupWindow.show(store) }
                }
            } else {
                let names = CleanupCategory.allCases.filter { s.enabled.contains($0) }.map(\.title)
                VStack(alignment: .leading, spacing: 3) {
                    Text((names.isEmpty ? "Old Trash items only" : names.joined(separator: ", ")) + ".").font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(schedule(s)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let r = store.lastRun { last(r) } else { Text(CleanupStore.lastRunText(nil, history: store.history.last)).font(.callout) }
                Label(store.nextRunText, systemImage: "calendar").font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if store.running { BusyButton(title: "Cleaning…") }
                    else {
                        RowButton(title: "Run now", symbol: "play.fill", color: cleanTint, filled: true) { CleanupStore.confirmRun(store) }
                            .tip("Run the ticked categories now")
                    }
                    RowButton(title: "History", symbol: "list.bullet.rectangle", color: cleanTint) { CleanupHistoryWindow.show(store) }
                        .disabled(store.history.isEmpty)
                        .tip(store.history.isEmpty ? "Not run yet" : "Every run: when, why and how much it cleared")
                    RowButton(title: "Change", symbol: "slider.horizontal.3", color: cleanTint) { CleanupSetupWindow.show(store) }
                    Spacer(minLength: 0)
                }
            }
            if let t = storage.found.places["trash"], t >= 100 << 20, !(s.emptyTrash) {
                HStack {
                    Text("\(ReportDocument.bytes(t)) in the Trash: freed once you empty it.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if storage.working.contains("trash") { BusyButton(title: "Emptying…") }
                    else {
                        RowButton(title: "Empty Trash", symbol: "trash.slash", color: Theme.heat(100)) {
                            StorageStore.confirm("Empty the Trash?", "Everything in the Trash is deleted for good. Frees about \(ReportDocument.bytes(t)).", button: "Empty Trash") {
                                storage.emptyTrash()
                            }
                        }
                    }
                }
            }
        }
    }

    private func schedule(_ s: CleanupSettings) -> String {
        var t = "\(s.schedule.title)"
                if s.lowSpacePercent > 0 { t += ", and at once under \(s.lowSpacePercent)% free" }
        if s.emptyTrash { t += ". Trash items older than \(daysLabel(s.trashKeepDays)) are deleted" }
        return t + "."
    }

    @ViewBuilder private func last(_ r: CleanupRun) -> some View {
        let left = r.moved.filter { !r.putBack.contains($0.path) }
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(CleanupStore.lastRunText(r)).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if let m = store.monthText { Text(m).font(.callout) }
            }
            Spacer()
            if !r.moved.isEmpty {
                Button(details ? "Hide details" : "Show details") { details.toggle() }
            }
            if !left.isEmpty {
                RowButton(title: "Put back", symbol: "arrow.uturn.backward") {
                    StorageStore.confirm("Put back \(left.count) item\(left.count == 1 ? "" : "s")?",
                                         "Moves them from the Trash to where they were. Anything already gone from the Trash, or replaced since, stays as it is.",
                                         button: "Put back", destructive: false) { store.putBack(r) }
                }
            }
        }
        if details {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(r.moved.sorted { $0.bytes > $1.bytes }.prefix(40).enumerated()), id: \.offset) { _, m in
                    HStack {
                        Text(m.category.title).font(.caption).foregroundStyle(.secondary).frame(width: 150, alignment: .leading)
                        Text(m.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.caption).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if r.putBack.contains(m.path) { Text("put back").font(.caption).foregroundStyle(.secondary) }
                        Text(ReportDocument.bytes(m.bytes)).font(.caption.weight(.semibold)).monospacedDigit()
                    }
                }
                if r.moved.count > 40 { Text("and \(r.moved.count - 40) more").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// Checkup tab: the way to automatic clean-up, saying whether it is on.
struct CleanupLink: View {
    @ObservedObject var model: Model
    @ObservedObject var store: CleanupStore

    private var status: String {
        guard store.settings.anything else { return "Off. Choose what may be moved to the Trash, and how often." }
        var t = "On: \(store.settings.schedule.title)"
        return t + ". " + CleanupStore.lastRunText(store.lastRun, history: store.history.last)
    }

    var body: some View {
        HStack(spacing: 10) {
            SymbolTile(symbol: "sparkles", color: cleanTint, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("Automatic file clean-up").font(.callout.weight(.semibold))
                Text(status).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if store.settings.anything {
                RowButton(title: "Change", symbol: "slider.horizontal.3") { CleanupSetupWindow.show(store) }
            } else {
                RowButton(title: "Set up", symbol: "slider.horizontal.3", filled: true) { CleanupSetupWindow.show(store) }
            }
            RowButton(title: "Open in Storage", symbol: "arrow.right") {
                model.goTab = Tab.storage.title
                // After the tab has drawn, so there is a card to scroll to.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { model.focus = "autocleanup" }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.cardStroke.opacity(0.5)))
    }
}

/// Every clean-up run, newest first: when, why, how much it cleared, and per category.
struct CleanupHistoryView: View {
    @ObservedObject var store: CleanupStore
    var close: () -> Void = {}

    static func why(_ t: CleanupRun.Trigger) -> String {
        switch t {
        case .schedule: "On schedule"
        case .lowSpace: "Free space was low"
        case .manual: "Run now"
        }
    }

    static func symbol(_ t: CleanupRun.Trigger) -> String {
        switch t {
        case .schedule: "calendar"
        case .lowSpace: "externaldrive.badge.exclamationmark"
        case .manual: "hand.tap"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "clock.arrow.circlepath", color: cleanTint, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clean-up history").font(.title2.weight(.bold))
                    Text(store.historyTotalText ?? "Not run yet. Runs show here once clean-up has run, on schedule, when space is low, or from Run now.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(store.history.reversed())) { e in
                        row(e)
                        Divider()
                    }
                }
                .padding(.vertical, 4).padding(.trailing, 8)
            }
            HStack {
                Text("Keeps the last \(CleanupHistory.defaultLimit) runs. Put back items are not counted as cleared.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { close() } label: { Text("Done").frame(minWidth: 60) }
                    .buttonStyle(.borderedProminent).tint(cleanTint)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 620, height: 640)
    }

    @ViewBuilder private func row(_ e: CleanupHistoryEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            SymbolTile(symbol: Self.symbol(e.trigger), color: cleanTint, size: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute()))
                    .font(.callout.weight(.semibold))
                Text("\(Self.why(e.trigger)), \(e.date.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(.secondary)
                if e.parts.isEmpty && e.emptiedCount == 0 {
                    Text("Nothing needed cleaning.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(e.parts, id: \.category) { p in
                    HStack {
                        Text(p.category.title).font(.caption).frame(width: 190, alignment: .leading)
                        Text("\(p.count) item\(p.count == 1 ? "" : "s")" + (p.putBackCount > 0 ? ", \(p.putBackCount) put back" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(ReportDocument.bytes(p.clearedBytes)).font(.caption.weight(.semibold)).monospacedDigit()
                    }
                }
                if e.emptiedCount > 0 {
                    HStack {
                        Text("Old Trash items deleted").font(.caption).frame(width: 190, alignment: .leading)
                        Text("\(e.emptiedCount) item\(e.emptiedCount == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(ReportDocument.bytes(e.emptiedBytes)).font(.caption.weight(.semibold)).monospacedDigit()
                    }
                }
                if e.failedCount > 0 {
                    Text("\(e.failedCount) item\(e.failedCount == 1 ? "" : "s") could not be moved and were left.").font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 8)
            Text(ReportDocument.bytes(e.clearedBytes)).font(.callout.weight(.bold)).monospacedDigit()
                .frame(minWidth: 64, alignment: .trailing)
        }
    }
}

@MainActor
enum CleanupHistoryWindow {
    private static var window: NSWindow?

    static func show(_ store: CleanupStore) {
        if window == nil {
            let host = NSHostingController(rootView: CleanupHistoryView(store: store) { window?.close() })
            host.sizingOptions = []
            let w = NSWindow(contentViewController: host)
            w.setContentSize(NSSize(width: 620, height: 640))
            w.title = "Clean-up history"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            w.dropContentOnClose { window = nil }
            window = w
        }
        NSApp.activate()
        if let w = window { keepOnScreen(w) }
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}
