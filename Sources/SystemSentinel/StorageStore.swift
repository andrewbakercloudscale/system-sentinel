import AppKit
import SentinelCore
import SwiftUI

/// The Storage tab's data: disk space every minute, a scan of known folders and Spotlight
/// finds every 6 hours, and a walk of the home folder once a day.
@MainActor
final class StorageStore: ObservableObject {
    @Published var disk: DiskSpace?
    @Published var found = StorageAnalysis.Found()
    @Published var foundAt: Date?
    @Published var largeFiles: [FoundItem] = []
    @Published var tree: FolderTree?
    @Published var scanning = false
    @Published var treeProgress: (bytes: UInt64, files: Int)?
    @Published var insights: [Insight] = []
    /// Actions running, by key, so their buttons show progress.
    @Published var working: Set<String> = []
    /// False when macOS hides the Trash (and Mail, Messages…) without Full Disk Access.
    @Published var fullAccess = Permissions.hasFullDiskAccess()
    /// The folder "Where the space is" is browsing, relative to home; set from "What grew" too.
    @Published var browse = ""
    /// Each app's cache, biggest first; nil until measured. See CachesCard.swift.
    @Published var caches: [AppCache]?
    @Published var cachesMeasuring = false

    let history: StorageHistory
    /// Space the person freed by hand (Empty Trash, quick clean-ups, caches, moving files off),
    /// for the disk chart beside the automatic clean-up's runs.
    @Published private(set) var reclaimed: [ReclaimEvent] = []
    private let reclaimLog: ReclaimLog
    /// Automatic clean-up: CleanupStore.swift.
    let cleanup: CleanupStore
    private let treeURL: URL
    private let scanURL: URL
    private var timer: Timer?
    private var treeCancelled = false
    var toast: (Model.Toast) -> Void = { _ in }
    /// Tells the model a scan finished, for the Diagnostics card.
    var ran: (TaskHealth.Job) -> Void = { _ in }
    /// Bytes this app moved to the Trash since it was last emptied.
    private var trashedHere: UInt64 = 0
    /// What the Trash holds, as last measured (or moved there by this app without Full Disk Access).
    var trashBytes: UInt64 { found.places["trash"] ?? trashedHere }
    let home = FileManager.default.homeDirectoryForCurrentUser

    init(supportDir: URL, readOnly: Bool) {
        history = StorageHistory(fileURL: supportDir.appendingPathComponent("storage-90d.json"), readOnly: readOnly)
        cleanup = CleanupStore(supportDir: supportDir, readOnly: readOnly)
        reclaimLog = ReclaimLog(fileURL: readOnly ? nil : supportDir.appendingPathComponent("space-freed.json"))
        reclaimed = reclaimLog.events
        treeURL = supportDir.appendingPathComponent("storage-tree.json")
        if let d = try? Data(contentsOf: treeURL), let t = try? JSONDecoder().decode(FolderTree.self, from: d) { tree = t }
        // The last scan, so a relaunch does not walk the disk again within 6 hours.
        scanURL = supportDir.appendingPathComponent("storage-scan.json")
        if !readOnly, let d = try? Data(contentsOf: scanURL), let s = try? JSONDecoder().decode(SavedScan.self, from: d) {
            found = s.found
            largeFiles = s.large
            foundAt = s.at
        }
        readDisk()
        cleanup.storage = self
        // Snapshots run from a throwaway, ad-hoc signed copy that macOS sees as a new app every
        // build, so scanning Downloads and Documents there asks for permission every time.
        guard !readOnly else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.periodic() }
        }
        timer?.tolerance = 6
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard self?.foundAt.map({ Date().timeIntervalSince($0) >= 6 * 3600 }) ?? true else { return }
            SelfGuard.when("storage scan") { self?.scan() }
        }
    }

    private struct SavedScan: Codable {
        var found: StorageAnalysis.Found
        var large: [FoundItem]
        var at: Date
    }

    private func periodic() {
        readDisk()
        cleanup.tick(disk: disk)
        let now = Date()
        // Full Disk Access just granted: measure the folders that were left out.
        if !fullAccess, !scanning, Permissions.hasFullDiskAccess() { fullAccess = true; scan() }
        // One disk walk at a time: the 6-hourly scan and the daily folder walk used to overlap
        // and take one and a half cores for minutes.
        if !scanning, treeProgress == nil, foundAt.map({ now.timeIntervalSince($0) >= 6 * 3600 }) ?? true { SelfGuard.when("storage scan") { [weak self] in if self?.treeProgress == nil { self?.scan() } } }
        if !scanning, treeProgress == nil, tree.map({ now.timeIntervalSince($0.at) >= 86_400 }) ?? true, foundAt != nil { SelfGuard.when("folder sizes") { [weak self] in if self?.scanning == false { self?.scanTree() } } }
    }

    func readDisk() {
        guard let d = DiskSpace.read() else { return }
        disk = d
        history.record(d, at: Date())
        refreshInsights()
    }

    func refreshInsights() {
        guard let d = disk else { return }
        insights = StorageAnalysis.insights(disk: d, points: history.points, scans: history.scans, found: found, at: Date())
    }

    // MARK: Scans

    /// Known folders, Downloads, and what Spotlight finds: installers, videos, photos, old apps,
    /// node_modules and big files.
    func scan() {
        guard !scanning else { return }
        scanning = true
        let home = self.home
        Task.detached(priority: .background) {
            let result = StorageStore.findEverything(home: home)
            await MainActor.run {
                self.found = result.found
                // The Trash cannot be measured without Full Disk Access: count what was put there.
                if self.found.places["trash"] == nil, self.trashedHere > 0 { self.found.places["trash"] = self.trashedHere }
                self.largeFiles = result.large
                self.fullAccess = result.fullAccess
                self.foundAt = Date()
                self.scanning = false
                if let d = try? JSONEncoder().encode(SavedScan(found: result.found, large: result.large, at: Date())) {
                    Diagnostics.write(d, to: self.scanURL, what: "storage scan")
                }
                self.history.record(scan: result.found.places, children: result.children, at: Date())
                self.refreshInsights()
                self.ran(.storageScan)
            }
        }
    }

    nonisolated static func findEverything(home: URL) -> (found: StorageAnalysis.Found, large: [FoundItem], fullAccess: Bool, children: [String: [String: UInt64]]) {
        var f = StorageAnalysis.Found()
        let h = home.path
        let fm = FileManager.default
        let fullAccess = Permissions.hasFullDiskAccess()
        let guarded = FolderTree.guarded(fullAccess: fullAccess)
        let measured = DiskUsage.measurePlaces(home: home, skip: guarded)
        f.places = measured.sizes
        // Spotlight answers without opening folders, but measuring what it found would.
        let open: (String) -> Bool = { !FolderTree.isInside($0, guarded, home: h) }

        // Downloads: what is at the top, with when it arrived.
        let dl = home.appendingPathComponent("Downloads")
        f.downloads = (!fullAccess ? [] : (try? fm.contentsOfDirectory(at: dl, includingPropertiesForKeys: [.addedToDirectoryDateKey])) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .compactMap { url -> FoundItem? in
                guard var item = Spotlight.item(url.path, folderDeadline: 5) else { return nil }
                item.used = (try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate ?? item.modified
                return item
            }
            .sorted { $0.bytes > $1.bytes }

        let names = Clutter.installerExtensions.map { "kMDItemFSName == \"*.\($0)\"c" }.joined(separator: " || ")
        f.installers = Spotlight.find("(\(names)) && kMDItemFSSize > 10485760", in: h)
            .filter(open)
            .filter { !$0.contains("/Library/") && !$0.contains("/.Trash/") }
            .compactMap { Spotlight.item($0) }
            .sorted { $0.bytes > $1.bytes }

        f.movies = Spotlight.find("kMDItemContentTypeTree == \"public.movie\" && kMDItemFSSize > 104857600", in: h)
            .filter(open)
            .filter { !$0.contains("/Library/") && !$0.contains("/.Trash/") }
            .compactMap { Spotlight.item($0, lastUsed: true) }
            .sorted { $0.bytes > $1.bytes }

        let images = Spotlight.find("kMDItemContentTypeTree == \"public.image\" && kMDItemFSSize > 102400", in: h)
            .filter(open)
            .filter { !$0.contains("/Library/") && !$0.contains(".photoslibrary/") && !$0.contains("/.Trash/") }
            .compactMap { p -> FoundItem? in
                let v = try? URL(fileURLWithPath: p).resourceValues(forKeys: [.totalFileAllocatedSizeKey, .contentModificationDateKey])
                return v.map { FoundItem(path: p, bytes: UInt64($0.totalFileAllocatedSize ?? 0), modified: $0.contentModificationDate) }
            }
        f.photoFolders = Clutter.photoFolders(images)

        let me = Bundle.main.bundlePath
        f.unusedApps = (Spotlight.find("kMDItemContentType == \"com.apple.application-bundle\" && kMDItemLastUsedDate < $time.today(-180)", in: "/Applications")
            + Spotlight.find("kMDItemContentType == \"com.apple.application-bundle\" && kMDItemLastUsedDate < $time.today(-180)", in: home.appendingPathComponent("Applications").path))
            .filter { p in p != me && !p.dropFirst().contains(".app/") && !p.hasPrefix("/Applications/Utilities") && !p.contains("/Library/") }
            .compactMap { Spotlight.item($0, lastUsed: true) }
            .filter { $0.bytes >= 50 << 20 }
            .sorted { $0.bytes > $1.bytes }

        f.nodeModules = Clutter.topNodeModules(Spotlight.find("kMDItemFSName == \"node_modules\"", in: h).filter(open))
            .filter { !$0.contains("/Library/") && !$0.contains("/.Trash/") }
            .compactMap { p -> FoundItem? in
                guard var item = Spotlight.item(p, folderDeadline: 5) else { return nil }
                // The project's own date says when it was last worked on.
                let project = (p as NSString).deletingLastPathComponent
                item.modified = (try? URL(fileURLWithPath: project).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? item.modified
                return item
            }
            .filter { $0.bytes >= 50 << 20 }
            .sorted { $0.bytes > $1.bytes }

        let snap = run("/usr/bin/tmutil", ["listlocalsnapshots", "/"])
        f.localSnapshots = snap.split(separator: "\n").filter { $0.contains("com.apple") }.count

        let large = Spotlight.find("kMDItemFSSize > 524288000", in: h)
            .filter(open)
            .filter { !$0.contains("/.Trash/") }
            .compactMap { Spotlight.item($0, folderDeadline: 0, lastUsed: true) }
            .filter { $0.bytes >= 500 << 20 }
            .sorted { $0.bytes > $1.bytes }
        return (f, Array(large.prefix(30)), fullAccess, measured.children)
    }

    /// Walks the whole home folder for the folder breakdown. Minutes on a big disk, in the background.
    func scanTree() {
        guard treeProgress == nil else { return }
        treeProgress = (0, 0)
        treeCancelled = false
        let home = self.home, url = treeURL
        let skip = FolderTree.skipped.union(FolderTree.guarded(fullAccess: fullAccess))
        Task.detached(priority: .background) {
            let t = FolderTree.scan(home, skip: skip, progress: { b, n in
                Task { @MainActor in if self.treeProgress != nil { self.treeProgress = (b, n) } }
            }, cancelled: { StorageStore.cancelFlag })
            let cancelled = StorageStore.cancelFlag
            StorageStore.cancelFlag = false
            if !cancelled, let data = try? JSONEncoder().encode(t) { Diagnostics.write(data, to: url, what: "folder sizes") }
            await MainActor.run {
                if !cancelled { self.tree = t; self.ran(.folderTree) }
                self.treeProgress = nil
            }
        }
    }

    nonisolated(unsafe) static var cancelFlag = false
    func cancelTree() { StorageStore.cancelFlag = true }

    // MARK: Actions

    /// Notes space the person freed, for the disk chart. What the action knew it removed when it
    /// can tell; otherwise the extra room on the disk half a minute later, once macOS has handed it back.
    func noteFreed(_ what: String, known: UInt64?, before: DiskSpace?, at date: Date = Date()) {
        let add = { [weak self] (bytes: UInt64) in
            guard let self, bytes > 0 else { return }
            self.reclaimLog.add(ReclaimEvent(date: date, source: .manual, what: what, bytes: bytes))
            self.reclaimed = self.reclaimLog.events
        }
        if let k = known, k > 0 { return add(k) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 31) { [weak self] in
            add(ReclaimEvent.freed(known: nil, before: before?.available, after: self?.disk?.available))
        }
    }

    private func afterCleanup(_ title: String, before: DiskSpace?, detail: String? = nil, freed what: String? = nil, known: UInt64? = nil) {
        readDisk()
        if let what { noteFreed(what, known: known, before: before) }
        // macOS hands space back over the next half minute (APFS frees blocks lazily, Finder
        // empties in the background), so measure again rather than show a stale figure.
        for delay in [10.0, 30.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.readDisk() }
        }
        let freed = (disk?.available ?? 0) > (before?.available ?? 0) ? (disk?.available ?? 0) - (before?.available ?? 0) : 0
        toast(Model.Toast(ok: true, title: freed >= 1 << 20 ? "\(title): \(ReportDocument.bytes(freed)) freed" : title, detail: detail))
        scan()
    }

    /// Shows the result straight away instead of after the next scan (minutes away): the moved
    /// files leave their lists, and the Trash grows by their size, so its insight offers to
    /// empty it. Without Full Disk Access the Trash cannot be measured, so this is the only
    /// way its size is known.
    func movedToTrash(_ paths: Set<String>, bytes: UInt64) {
        guard !paths.isEmpty else { return }
        found = StorageAnalysis.removing(paths, from: found)
        found.places["trash", default: 0] += bytes
        trashedHere += bytes
        largeFiles.removeAll { paths.contains($0.path) }
        refreshInsights()
    }

    func emptyTrash() {
        guard !working.contains("trash") else { return }
        working.insert("trash")
        let before = disk, inTrash = trashBytes
        Task.detached {
            // A big Trash takes Finder longer than AppleScript's usual 2 minute wait.
            var r = StorageStore.osascriptResult("with timeout of 900 seconds\ntell application \"Finder\" to empty trash\nend timeout")
            // Not allowed to ask Finder: with Full Disk Access the Trash can be emptied directly.
            var direct: (removed: Int, failed: [String])?
            if !r.ok, r.code == -1743 || r.code == -1744 || r.code == -10004, Permissions.hasFullDiskAccess() {
                direct = StorageStore.emptyTrashDirectly()
                if direct?.failed.isEmpty == true { r = (true, 0, "") }
            }
            if r.ok {
                // Finder empties in the background; give it a moment before measuring.
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
            await MainActor.run {
                self.working.remove("trash")
                if r.ok {
                    self.found.places["trash"] = 0
                    self.trashedHere = 0
                    self.afterCleanup("Trash emptied", before: before, freed: "Emptied the Trash", known: inTrash)
                    return
                }
                var t = Model.Toast(ok: false, title: "The Trash was not emptied", detail: StorageStore.trashFailure(r.code, r.message, direct: direct))
                if [-1743, -1744, -10004].contains(r.code) {
                    t.linkTitle = "Open Automation settings"
                    t.link = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
                }
                self.toast(t)
                if direct != nil { self.readDisk() }
            }
        }
    }

    /// What went wrong, in words, from AppleScript's error number and Finder's own message.
    nonisolated static func trashFailure(_ code: Int, _ message: String, direct: (removed: Int, failed: [String])?) -> String {
        if let d = direct, !d.failed.isEmpty {
            return "\(d.removed) item\(d.removed == 1 ? "" : "s") deleted; \(d.failed.count) could not be: \(d.failed.prefix(3).joined(separator: ", ")). They may be in use or locked."
        }
        switch code {
        case -1743, -1744, -10004:
            return "System Sentinel is not allowed to control Finder. Turn it on under System Sentinel in System Settings, Privacy & Security, Automation, or empty the Trash from the Dock."
        case -1712:
            return "Finder took too long. It may still be emptying: check the Trash in a minute."
        case -128:
            return "Emptying was cancelled."
        default:
            let m = message.isEmpty ? "Finder gave no reason." : message
            return "Finder said: \(m) An item may be in use or locked; empty the Trash from the Dock to see which."
        }
    }

    /// Deletes everything in this person's Trash without Finder. Needs Full Disk Access.
    nonisolated static func emptyTrashDirectly() -> (removed: Int, failed: [String]) {
        let fm = FileManager.default
        let trash = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        guard let items = try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) else { return (0, ["the Trash folder"]) }
        var removed = 0, failed: [String] = []
        for u in items where u.lastPathComponent != ".DS_Store" {
            do { try fm.removeItem(at: u); removed += 1 } catch { failed.append(u.lastPathComponent) }
        }
        return (removed, failed)
    }

    func moveToTrash(_ items: [FoundItem], key: String) {
        guard !items.isEmpty, !working.contains(key) else { return }
        working.insert(key)
        Task.detached {
            var moved: UInt64 = 0, n = 0
            var failed: [String] = []
            var gone = Set<String>()
            for i in items {
                do {
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: i.path), resultingItemURL: nil)
                    moved += i.bytes; n += 1
                    gone.insert(i.path)
                } catch { failed.append(i.name) }
            }
            let (m, count, bad, done) = (moved, n, failed, gone)
            await MainActor.run {
                let (moved, n, failed) = (m, count, bad)
                self.working.remove(key)
                self.movedToTrash(done, bytes: moved)
                let detail = failed.isEmpty ? "Empty the Trash to get the space back."
                    : "Could not move \(failed.prefix(3).joined(separator: ", ")): it needs an administrator. Drag it to the Trash in Finder."
                self.toast(Model.Toast(ok: failed.isEmpty, title: "Moved \(n) item\(n == 1 ? "" : "s") (\(ReportDocument.bytes(moved))) to the Trash", detail: detail))
                self.scan()
            }
        }
    }

    func clean(_ place: StoragePlace) {
        guard let how = place.clean, !working.contains(place.key) else { return }
        if how == .emptyTrash { return emptyTrash() }
        let dir = home.appendingPathComponent(place.path)
        // A folder replaced by a symlink (say ~/.npm/_cacache pointing at Documents) must not
        // have its target emptied: only the real folder at the expected place is cleaned.
        if how == .deleteContents, dir.resolvingSymlinksInPath().path != dir.standardizedFileURL.path
            || ((try? FileManager.default.attributesOfItem(atPath: dir.path))?[.type] as? FileAttributeType) == .typeSymbolicLink {
            toast(Model.Toast(ok: false, title: "\(place.name) was not cleaned", detail: "\(place.path) is a link to somewhere else, so it was left alone."))
            return
        }
        working.insert(place.key)
        let before = disk, sizeBefore = found.places[place.key]
        Task.detached {
            var problem: String?
            switch how {
            case .deleteContents:
                for c in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                    do { try FileManager.default.removeItem(at: c) } catch { problem = "Some files could not be deleted." }
                }
            case .command(let path, let args):
                let tool = FileManager.default.isExecutableFile(atPath: path) ? path : (path.hasSuffix("/brew") ? "/usr/local/bin/brew" : path)
                if !FileManager.default.isExecutableFile(atPath: tool) { problem = "\(URL(fileURLWithPath: path).lastPathComponent) is not installed." }
                // Only a tool owned by root or by you: not one another account could have left there.
                else if !path.hasPrefix("/usr/bin/"), !ProcessTracer.isTrustedExecutable(tool) { problem = "\(URL(fileURLWithPath: path).lastPathComponent) belongs to another account, so it was not run." }
                else { _ = StorageStore.run(tool, args) }
            case .emptyTrash: break
            }
            let issue = problem
            // Measure it again now, so the card and its insight show what is left rather than
            // the size from before (the next full scan is hours away).
            let left = DiskUsage.size(of: dir, deadline: Date().addingTimeInterval(20))?.bytes
            await MainActor.run {
                let problem = issue
                if let left { self.found.places[place.key] = left }
                self.working.remove(place.key)
                let known = sizeBefore.flatMap { b in left.map { b > $0 ? b - $0 : 0 } }
                if let p = problem {
                    self.toast(Model.Toast(ok: false, title: "\(place.name) only partly cleaned", detail: p))
                    if let k = known, k > 0 { self.noteFreed("Cleaned \(place.name) (partly)", known: k, before: before) }
                } else { self.afterCleanup("\(place.name) cleaned", before: before, freed: "Cleaned \(place.name)", known: known) }
            }
        }
    }

    /// Moves items to a folder the user picks, usually an external drive, to archive them.
    func archive(_ items: [FoundItem], key: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Move here"
        panel.message = "Choose where to move \(items.count == 1 ? items[0].name : "\(items.count) items") (\(ReportDocument.bytes(items.reduce(0) { $0 + $1.bytes }))), for example an external drive."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        working.insert(key)
        let before = disk
        Task.detached {
            var failed: [String] = []
            var gone = Set<String>()
            for i in items {
                let src = URL(fileURLWithPath: i.path)
                do {
                    try FileManager.default.moveItem(at: src, to: dest.appendingPathComponent(src.lastPathComponent))
                    gone.insert(i.path)
                } catch { failed.append(i.name) }
            }
            let (bad, done) = (failed, gone)
            await MainActor.run {
                let failed = bad
                self.working.remove(key)
                self.found = StorageAnalysis.removing(done, from: self.found)
                self.found.photoFolders.removeAll { done.contains($0.path) }
                self.largeFiles.removeAll { done.contains($0.path) }
                self.refreshInsights()
                // Moved to another drive frees the space; within the same disk it frees none, and
                // the disk's own reading then records nothing.
                if failed.isEmpty { self.afterCleanup("Moved to \(dest.lastPathComponent)", before: before, freed: "Moved \(done.count == 1 ? "1 item" : "\(done.count) items") to \(dest.lastPathComponent)") }
                else { self.toast(Model.Toast(ok: false, title: "Not everything was moved", detail: "Failed: \(failed.prefix(3).joined(separator: ", ")).")) }
            }
        }
    }


    func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

    func openFullDiskAccess() { Permissions.showFullDiskAccess() }

    /// Runs AppleScript and keeps its error: the number (-1743 is "not allowed") and message.
    nonisolated static func osascriptResult(_ script: String) -> (ok: Bool, code: Int, message: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (false, 0, "osascript could not start.") }
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitOffMain()
        if p.terminationStatus == 0 { return (true, 0, "") }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // "execution error: Finder got an error: … (-1743)"
        var code = 0
        if let r = text.range(of: #"\((-?\d+)\)\s*$"#, options: .regularExpression) {
            code = Int(text[r].trimmingCharacters(in: CharacterSet(charactersIn: "() "))) ?? 0
        }
        var message = text
        if let r = message.range(of: "execution error: ") { message = String(message[r.upperBound...]) }
        message = message.replacingOccurrences(of: #"\s*\(-?\d+\)\s*$"#, with: "", options: .regularExpression)
        return (false, code, message.hasSuffix(".") || message.isEmpty ? message : message + ".")
    }

    nonisolated static func osascript(_ script: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        p.standardError = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitOffMain()
        return p.terminationStatus == 0
    }

    @discardableResult
    nonisolated static func run(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.qualityOfService = .background
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitOffMain()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
