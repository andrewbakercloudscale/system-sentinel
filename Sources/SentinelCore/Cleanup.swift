import Foundation

// Automatic clean-up. The rules (owner, 2026-12-11):
// - nothing runs until the user ticks it, category by category;
// - nothing is deleted: files only ever go to the Trash, where they can be put back;
// - emptying the Trash is a separate permission, and only removes items that have been in
//   the Trash longer than a minimum the user sets. Newer ones always stay.
// Plan: docs/plan-auto-cleanup.md.

/// What clean-up may move to the Trash. Every category starts off.
public enum CleanupCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case temporary, logs, developer, appCaches, browsers, downloads, installers, nodeModules

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .temporary: "Temporary files"
        case .logs: "Old logs"
        case .developer: "Developer caches"
        case .appCaches: "Caches of closed apps"
        case .browsers: "Browser caches"
        case .downloads: "Old downloads"
        case .installers: "Installers of installed apps"
        case .nodeModules: "Old node_modules"
        }
    }

    public var about: String {
        switch self {
        case .temporary: "Files apps left in the temporary folder and have not touched since."
        case .logs: "Log files in your Library's Logs folder, including old crash reports."
        case .developer: "Xcode build data, Homebrew, npm, Yarn, pnpm, pip, uv, Go and Playwright or Puppeteer browsers. Downloaded again when a build needs them."
        case .appCaches: "Cache files of apps that are not open. Apps rebuild them."
        case .browsers: "Chrome, Edge, Brave, Firefox and Safari caches, only while that browser is closed. Pages load a little slower the first time."
        case .downloads: "Anything in Downloads you have not opened since."
        case .installers: "Disk images and packages in Downloads for apps already in Applications."
        case .nodeModules: "A project's node_modules when the project has not changed. npm install brings it back."
        }
    }

    public var symbol: String {
        switch self {
        case .temporary: "clock.arrow.circlepath"
        case .logs: "doc.text"
        case .developer: "hammer"
        case .appCaches: "square.stack.3d.up"
        case .browsers: "globe"
        case .downloads: "arrow.down.circle"
        case .installers: "shippingbox"
        case .nodeModules: "cube.box"
        }
    }

    /// Untouched for at least this many days; nil when age does not apply (browser caches
    /// go whenever the browser is closed).
    public var defaultDays: Int? {
        switch self {
        case .temporary: 3
        case .logs: 30
        case .developer: 30
        case .appCaches: 14
        case .browsers: nil
        case .downloads: 90
        case .installers: 7
        case .nodeModules: 90
        }
    }

    public var dayChoices: [Int] {
        switch self {
        case .temporary: [1, 3, 7, 30]
        case .logs: [7, 30, 90]
        case .developer, .appCaches: [7, 14, 30, 90]
        case .browsers: []
        case .downloads: [30, 90, 180, 365]
        case .installers: [1, 7, 30]
        case .nodeModules: [30, 90, 180]
        }
    }
}

public struct CleanupSettings: Codable, Equatable, Sendable {
    public enum Schedule: String, Codable, CaseIterable, Sendable {
        case daily, weekly, monthly
        public var seconds: TimeInterval {
            switch self { case .daily: 86_400; case .weekly: 7 * 86_400; case .monthly: 30 * 86_400 }
        }
        public var title: String { rawValue.capitalized }
    }

    public var enabled: Set<CleanupCategory> = []
    /// Age limits by category id; missing means the category's default.
    public var ages: [String: Int] = [:]
    public var schedule: Schedule = .weekly
    /// Under this much free disk, in percent, the ticked categories run at once. 0 is off.
    public var lowSpacePercent: Int = 10
    /// Permission to permanently remove Trash items older than `trashKeepDays`. Off by default.
    public var emptyTrash = false
    public var trashKeepDays = 7
    /// Folders (a path, ~ allowed) or names (anything in the path) never touched.
    public var exclusions: [String] = []

    public static let lowSpaceChoices = [0, 5, 10, 15, 20]
    public static let trashKeepChoices = [7, 14, 30, 60]

    public init() {}

    public func days(_ c: CleanupCategory) -> Int? {
        guard let d = c.defaultDays else { return nil }
        return ages[c.rawValue] ?? d
    }

    public mutating func setDays(_ c: CleanupCategory, _ days: Int) {
        ages[c.rawValue] = days == c.defaultDays ? nil : days
    }

    /// Whether anything at all is allowed.
    public var anything: Bool { !enabled.isEmpty || emptyTrash }

    /// An organisation's starting point from its MDM profile (DefaultCleanup… keys), used until
    /// the person saves their own. Unknown categories and values not offered on screen are
    /// dropped, so a typo can never set an age the app would not let a person pick. nil when the
    /// profile sets none of them.
    public static func managedDefaults(categories: [String]?, ages: [String: Int]?, schedule: String?,
                                       lowSpacePercent: Int?, emptyTrash: Bool?, trashKeepDays: Int?) -> CleanupSettings? {
        guard categories != nil || ages != nil || schedule != nil || lowSpacePercent != nil || emptyTrash != nil || trashKeepDays != nil
        else { return nil }
        var s = CleanupSettings()
        s.enabled = Set((categories ?? []).compactMap { CleanupCategory(rawValue: $0.trimmingCharacters(in: .whitespaces)) })
        for (k, d) in ages ?? [:] {
            if let c = CleanupCategory(rawValue: k), c.dayChoices.contains(d) { s.setDays(c, d) }
        }
        if let v = schedule.flatMap({ Schedule(rawValue: $0.lowercased()) }) { s.schedule = v }
        if let p = lowSpacePercent, lowSpaceChoices.contains(p) { s.lowSpacePercent = p }
        if let e = emptyTrash { s.emptyTrash = e }
        if let k = trashKeepDays, trashKeepChoices.contains(k) { s.trashKeepDays = k }
        return s
    }
}

/// One file or folder clean-up would move.
public struct CleanupItem: Equatable, Sendable, Identifiable, Codable {
    public var path: String
    public var bytes: UInt64
    public var category: CleanupCategory
    /// When it was last changed or opened, as far as the Mac knows.
    public var touched: Date?
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }

    public init(path: String, bytes: UInt64, category: CleanupCategory, touched: Date? = nil) {
        self.path = path; self.bytes = bytes; self.category = category; self.touched = touched
    }
}

/// What a scan needs to know about the Mac at the time.
public struct CleanupContext: Sendable {
    public var home: URL
    /// $TMPDIR.
    public var temp: URL
    public var now: Date
    /// Bundle ids of the apps open now, lowercased.
    public var running: Set<String>
    /// Paths some process has open (lsof); anything containing one is left alone.
    public var open: Set<String>
    /// node_modules folders found by the storage scan.
    public var nodeModules: [String]
    /// Names of the apps in /Applications ("Slack", "Google Chrome").
    public var installedApps: [String]
    /// This app's bundle id.
    public var own: String?
    /// Measuring stops here; what was not measured is left for next time.
    public var deadline: Date

    public init(home: URL, temp: URL, now: Date = Date(), running: Set<String> = [], open: Set<String> = [],
                nodeModules: [String] = [], installedApps: [String] = [], own: String? = nil,
                deadline: Date = .distantFuture) {
        self.home = home; self.temp = temp; self.now = now; self.running = Set(running.map { $0.lowercased() })
        self.open = Set(open.map(Cleanup.norm)); self.nodeModules = nodeModules; self.installedApps = installedApps; self.own = own
        self.deadline = deadline
    }
}

public enum Cleanup {
    // MARK: Where each category looks

    /// Developer caches, relative to home. Each child of these is one item.
    public static let developerRoots = [
        "Library/Developer/Xcode/DerivedData", "Library/Developer/CoreSimulator/Caches",
        "Library/Caches/Homebrew", ".npm/_cacache", "Library/Caches/Yarn", "Library/pnpm/store",
        "Library/Caches/pip", ".cache/pip", ".cache/uv", "Library/Caches/go-build",
        "Library/Caches/ms-playwright", "Library/Caches/ms-playwright-go", ".cache/puppeteer",
    ]

    /// Each browser's caches: folders relative to home, and folders inside each profile
    /// (relative to the profiles folder, `*` standing for the profile).
    public struct Browser: Sendable {
        public let id: String
        public let name: String
        public let folders: [String]
        public let profiles: String?
        public let inProfile: [String]
    }

    public static let browsers: [Browser] = [
        Browser(id: "com.google.chrome", name: "Chrome", folders: ["Library/Caches/Google/Chrome"],
                profiles: "Library/Application Support/Google/Chrome",
                inProfile: ["Service Worker/CacheStorage", "Service Worker/ScriptCache", "Code Cache", "GPUCache"]),
        Browser(id: "com.microsoft.edgemac", name: "Edge", folders: ["Library/Caches/Microsoft Edge"],
                profiles: "Library/Application Support/Microsoft Edge",
                inProfile: ["Service Worker/CacheStorage", "Service Worker/ScriptCache", "Code Cache", "GPUCache"]),
        Browser(id: "com.brave.browser", name: "Brave", folders: ["Library/Caches/BraveSoftware"],
                profiles: "Library/Application Support/BraveSoftware/Brave-Browser",
                inProfile: ["Service Worker/CacheStorage", "Service Worker/ScriptCache", "Code Cache", "GPUCache"]),
        Browser(id: "org.mozilla.firefox", name: "Firefox", folders: [],
                profiles: "Library/Caches/Firefox/Profiles", inProfile: ["cache2"]),
        Browser(id: "com.apple.safari", name: "Safari", folders: ["Library/Caches/com.apple.Safari"], profiles: nil, inProfile: []),
    ]

    /// Under home, never touched by any category: the user's own things.
    public static let neverInHome = [
        "Pictures", "Music", "Movies", "Library/Mail", "Library/Messages", "Library/Mobile Documents",
        "Library/Application Support/MobileSync", "Library/Containers/com.docker.docker",
        "Library/Group Containers", "Library/Keychains", ".Trash", ".ssh",
    ]
    /// Also never touched, except a node_modules folder inside them (a project there).
    public static let personalInHome = ["Documents", "Desktop"]

    // MARK: Safety

    /// Whether clean-up may touch `path` at all: inside home or the temporary folder, not a
    /// link, not in the folders above, not excluded by the user.
    public static func allowed(_ path: String, category: CleanupCategory, settings: CleanupSettings, home: String, temp: String) -> Bool {
        let path = norm(path), home = norm(home), temp = norm(temp)
        guard !path.contains("/../"), !path.hasSuffix("/.."), !path.contains("/./"), !path.hasSuffix("/."), !path.contains("//") else { return false }
        let inTemp = path.hasPrefix(temp.hasSuffix("/") ? temp : temp + "/")
        guard inTemp || path.hasPrefix(home + "/") else { return false }
        if !inTemp {
            let rest = String(path.dropFirst(home.count + 1))
            if neverInHome.contains(where: { rest == $0 || rest.hasPrefix($0 + "/") }) { return false }
            if personalInHome.contains(where: { rest == $0 || rest.hasPrefix($0 + "/") }),
               !(category == .nodeModules && (path as NSString).lastPathComponent == "node_modules") { return false }
        }
        if isLink(path) { return false }
        return !excluded(path, by: settings.exclusions, home: home)
    }

    /// /private/var and /var are the same folder; the file system answers with either.
    public static func norm(_ path: String) -> String {
        for p in ["/private/var/", "/private/tmp/", "/private/etc/"] where path.hasPrefix(p) { return String(path.dropFirst(8)) }
        return path
    }

    public static func excluded(_ path: String, by exclusions: [String], home: String) -> Bool {
        for raw in exclusions {
            var e = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !e.isEmpty else { continue }
            if e.hasPrefix("~") { e = home + e.dropFirst() }
            if e.hasPrefix("/") {
                let base = e.hasSuffix("/") ? String(e.dropLast()) : e
                if path == base || path.hasPrefix(base + "/") { return true }
            } else if path.localizedCaseInsensitiveContains(e) { return true }
        }
        return false
    }

    public static func parseExclusions(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func isLink(_ path: String) -> Bool {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    /// Whether a process has `path`, or anything inside it, open.
    public static func isOpen(_ path: String, in open: Set<String>) -> Bool {
        let path = norm(path)
        if open.contains(path) { return true }
        let inside = path + "/"
        return open.contains { $0.hasPrefix(inside) }
    }

    // MARK: Measuring

    /// Size on disk, and the newest change or open of anything inside, without following links.
    public static func measure(_ url: URL, deadline: Date = .distantFuture) -> (bytes: UInt64, newest: Date?) {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .contentModificationDateKey, .contentAccessDateKey,
                                      .isSymbolicLinkKey, .isDirectoryKey]
        // A file's last open counts; a folder's does not, since listing it (this walk) opens it.
        func dates(_ v: URLResourceValues?) -> Date? {
            v?.isDirectory == true ? v?.contentModificationDate : [v?.contentModificationDate, v?.contentAccessDate].compactMap { $0 }.max()
        }
        guard let top = try? url.resourceValues(forKeys: Set(keys)) else { return (0, nil) }
        if top.isSymbolicLink == true { return (0, dates(top)) }
        guard top.isDirectory == true else { return (UInt64(top.totalFileAllocatedSize ?? 0), dates(top)) }
        var bytes: UInt64 = 0
        // The folder's own date counts too: something was added or removed then.
        var newest = top.contentModificationDate
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })
        var n = 0
        while let f = e?.nextObject() as? URL {
            let v = try? f.resourceValues(forKeys: Set(keys))
            bytes += UInt64(v?.totalFileAllocatedSize ?? 0)
            if let d = dates(v), d > (newest ?? .distantPast) { newest = d }
            n += 1
            if n % 2000 == 0, Date() > deadline { break }
        }
        return (bytes, newest)
    }

    static func children(_ url: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent != ".DS_Store" }
            .sorted { $0.path < $1.path }
    }

    static func old(_ newest: Date?, days: Int?, now: Date) -> Bool {
        guard let days else { return true }
        // Unknown dates are kept: better to leave a file than to guess.
        guard let newest else { return false }
        return now.timeIntervalSince(newest) >= Double(days) * 86_400
    }

    /// Children of `dir` untouched for `days`, as items.
    static func oldChildren(_ dir: URL, days: Int?, category: CleanupCategory, ctx: CleanupContext,
                            include: (URL) -> Bool = { _ in true }) -> [CleanupItem] {
        children(dir).filter(include).compactMap { url in
            guard Date() < ctx.deadline else { return nil }
            let m = measure(url, deadline: ctx.deadline)
            guard m.bytes > 0, old(m.newest, days: days, now: ctx.now) else { return nil }
            return CleanupItem(path: url.path, bytes: m.bytes, category: category, touched: m.newest)
        }
    }

    // MARK: Scanning

    /// What one category would move now, with its age limit from `settings`.
    public static func scan(_ c: CleanupCategory, settings: CleanupSettings, ctx: CleanupContext) -> [CleanupItem] {
        let home = ctx.home
        let days = settings.days(c)
        switch c {
        case .temporary:
            return oldChildren(ctx.temp, days: days, category: c, ctx: ctx) { u in
                // macOS's own, this app's, and those of apps open now stay.
                let n = u.lastPathComponent.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                if n.hasPrefix("com.apple.") || ctx.own.map({ n.hasPrefix($0.lowercased()) }) == true { return false }
                return !ctx.running.contains { n.hasPrefix($0) || $0.hasPrefix(n.split(separator: ".").prefix(3).joined(separator: ".")) && n.split(separator: ".").count >= 3 }
            }
        case .logs:
            var items: [CleanupItem] = []
            let root = home.appendingPathComponent("Library/Logs")
            let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            while let f = e?.nextObject() as? URL, Date() < ctx.deadline {
                guard (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                let m = measure(f)
                if m.bytes > 0, old(m.newest, days: days, now: ctx.now) {
                    items.append(CleanupItem(path: f.path, bytes: m.bytes, category: c, touched: m.newest))
                }
            }
            return items
        case .developer:
            return developerRoots.flatMap { oldChildren(home.appendingPathComponent($0), days: days, category: c, ctx: ctx) }
        case .appCaches:
            let dir = home.appendingPathComponent("Library/Caches")
            // Caches another category looks after.
            var paths: [String] = developerRoots
            for b in browsers { paths += b.folders; if let p = b.profiles { paths.append(p) } }
            var taken = Set<String>()
            for p in paths where p.hasPrefix("Library/Caches/") {
                if let first = p.dropFirst(15).split(separator: "/").first { taken.insert(String(first)) }
            }
            // Each app's cache folder goes whole, and only when nothing in it has been touched
            // for the age limit: moving some files of a cache (a database without its journal)
            // could leave the app a broken one.
            return oldChildren(dir, days: days, category: c, ctx: ctx) { u in
                let n = u.lastPathComponent
                // Folders named by bundle id, so whether the app is open is known.
                return n.contains(".") && AppCaches.offered(n, own: ctx.own) && !taken.contains(n) && !ctx.running.contains(n.lowercased())
            }
        case .browsers:
            return browsers.filter { !ctx.running.contains($0.id) }.flatMap { b -> [CleanupItem] in
                var dirs = b.folders.map { home.appendingPathComponent($0) }
                if let p = b.profiles {
                    for profile in children(home.appendingPathComponent(p)) {
                        dirs += b.inProfile.map { profile.appendingPathComponent($0) }
                    }
                }
                return dirs.flatMap { oldChildren($0, days: nil, category: c, ctx: ctx) }
            }
        case .downloads:
            let dir = home.appendingPathComponent("Downloads")
            return children(dir).filter { !$0.lastPathComponent.hasPrefix(".") }.compactMap { url in
                guard Date() < ctx.deadline else { return nil }
                let m = measure(url, deadline: ctx.deadline)
                let used = [m.newest, added(url), Spotlight.lastUsed(url.path)].compactMap { $0 }.max()
                guard m.bytes > 0, old(used, days: days, now: ctx.now) else { return nil }
                return CleanupItem(path: url.path, bytes: m.bytes, category: c, touched: used)
            }
        case .installers:
            let dir = home.appendingPathComponent("Downloads")
            let apps = ctx.installedApps.map(squash).filter { $0.count >= 4 }
            return children(dir).compactMap { url in
                let ext = url.pathExtension.lowercased()
                // Never disc images: a virtual machine may still be using one as its CD drive.
                guard Clutter.installerExtensions.contains(ext) || ext == "zip", !StorageAnalysis.discImageExtensions.contains(ext),
                      let app = installerApp(url.lastPathComponent, apps: apps), !app.isEmpty else { return nil }
                let m = measure(url, deadline: ctx.deadline)
                let arrived = added(url) ?? m.newest
                guard m.bytes > 0, old(arrived, days: days, now: ctx.now) else { return nil }
                return CleanupItem(path: url.path, bytes: m.bytes, category: c, touched: arrived)
            }
        case .nodeModules:
            return ctx.nodeModules.filter { $0.hasPrefix(home.path + "/") && ($0 as NSString).lastPathComponent == "node_modules" }
                .sorted().compactMap { p in
                    guard Date() < ctx.deadline else { return nil }
                    let project = URL(fileURLWithPath: (p as NSString).deletingLastPathComponent)
                    // The project's own files say when it was last worked on, not node_modules.
                    let touched = children(project).filter { $0.lastPathComponent != "node_modules" }
                        .compactMap { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
                        .max()
                    guard old(touched, days: days, now: ctx.now) else { return nil }
                    let m = measure(URL(fileURLWithPath: p), deadline: ctx.deadline)
                    return m.bytes > 0 ? CleanupItem(path: p, bytes: m.bytes, category: c, touched: touched) : nil
                }
        }
    }

    static func added(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
    }

    /// Letters and digits only, lowercased: "Google Chrome" and "googlechrome.dmg" meet.
    static func squash(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Words an installer's name may carry after the app's name.
    static let installerWords: Set<String> = ["mac", "macos", "osx", "darwin", "arm", "arm64", "aarch64", "x64", "x86", "amd64",
                                              "intel", "apple", "silicon", "universal", "installer", "install", "setup", "latest",
                                              "release", "stable", "beta", "full", "signed", "app", "v", "build", "dmg", "pkg"]

    /// The installed app an installer's file name is for: its name, then only a version and
    /// words like "macOS" or "universal" ("Slack-4.41.97-macOS.dmg" is Slack's;
    /// "claude-burst.zip" is not Claude's). `apps` are squashed names.
    public static func installerApp(_ fileName: String, apps: [String]) -> String? {
        let base = (fileName as NSString).deletingPathExtension.lowercased()
        let chars = Array(base)
        return apps.filter { app in
            // Walk the name, letters and digits matching the app's, anything else skipped.
            var i = 0, j = 0
            let a = Array(app)
            while i < chars.count, j < a.count {
                if chars[i] == a[j] { i += 1; j += 1 }
                else if !chars[i].isLetter && !chars[i].isNumber { i += 1 }
                else { return false }
            }
            guard j == a.count else { return false }
            // What follows must not run on into a longer word ("Claude" in "Claudette").
            if i < chars.count, chars[i].isLetter, chars[i - 1].isLetter { return false }
            let rest = String(chars[i...]).split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            return rest.allSatisfy { t in t.contains(where: \.isNumber) || installerWords.contains(String(t)) }
        }.max { $0.count < $1.count }
    }

    /// Everything the ticked categories would move now, each path once, minus anything not
    /// allowed or open.
    public static func plan(_ settings: CleanupSettings, ctx: CleanupContext, only: Set<CleanupCategory>? = nil) -> [CleanupItem] {
        var seen = Set<String>()
        var out: [CleanupItem] = []
        let home = ctx.home.path, temp = ctx.temp.standardizedFileURL.path
        for c in CleanupCategory.allCases where (only ?? settings.enabled).contains(c) {
            for i in scan(c, settings: settings, ctx: ctx) {
                guard !seen.contains(i.path), !seen.contains(where: { i.path.hasPrefix($0 + "/") }),
                      allowed(i.path, category: c, settings: settings, home: home, temp: temp),
                      !isOpen(i.path, in: ctx.open) else { continue }
                seen.insert(i.path)
                out.append(i)
            }
        }
        return out
    }

    // MARK: Moving to the Trash

    /// Moves each item with `mover` (the Trash; it returns where the item went) and records it.
    public static func trash(_ items: [CleanupItem], at now: Date = Date(), trigger: CleanupRun.Trigger,
                             mover: (URL) throws -> URL?) -> CleanupRun {
        var run = CleanupRun(date: now, trigger: trigger)
        for i in items {
            // Looked at again just before: a link that appeared since the scan is left alone.
            guard !isLink(i.path) else { continue }
            do {
                let to = try mover(URL(fileURLWithPath: i.path))
                run.moved.append(CleanupRecord(path: i.path, trashed: to?.path, bytes: i.bytes, category: i.category))
            } catch {
                run.failed.append(i.path)
            }
        }
        return run
    }

    /// Puts back what a run moved, where it is still in the Trash and nothing has taken its place.
    /// Returns the paths put back.
    public static func putBack(_ records: [CleanupRecord], fm: FileManager = .default) -> [String] {
        var back: [String] = []
        for r in records {
            guard let t = r.trashed, fm.fileExists(atPath: t), !fm.fileExists(atPath: r.path) else { continue }
            let to = URL(fileURLWithPath: r.path)
            try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.moveItem(at: URL(fileURLWithPath: t), to: to)) != nil { back.append(r.path) }
        }
        return back
    }

    // MARK: The Trash

    /// Trash items that have been there at least `keepDays`. When an item went in is the latest
    /// of: Finder's date added, the last change to its attributes (a move sets it), and when
    /// this app put it there. An item with no date at all stays.
    public static func oldTrash(_ trash: URL, keepDays: Int, now: Date, recorded: [String: Date] = [:]) -> [CleanupItem] {
        var mine: [String: Date] = [:]
        for (p, d) in recorded { mine[norm(p)] = d }
        return children(trash).compactMap { url in
            let v = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .attributeModificationDateKey])
            guard let when = [v?.addedToDirectoryDate, v?.attributeModificationDate, mine[norm(url.path)]].compactMap({ $0 }).max(),
                  now.timeIntervalSince(when) >= Double(max(keepDays, 1)) * 86_400 else { return nil }
            return CleanupItem(path: url.path, bytes: measure(url).bytes, category: .temporary, touched: when)
        }
    }

    /// Deletes the given Trash items for good. Only items directly inside `trash`.
    public static func remove(_ items: [CleanupItem], trash: URL, remover: (URL) throws -> Void) -> (count: Int, bytes: UInt64) {
        var n = 0, bytes: UInt64 = 0
        let dir = norm(trash.standardizedFileURL.path)
        for i in items {
            let url = URL(fileURLWithPath: i.path)
            guard norm(url.deletingLastPathComponent().standardizedFileURL.path) == dir else { continue }
            if (try? remover(url)) != nil { n += 1; bytes += i.bytes }
        }
        return (n, bytes)
    }

    // MARK: When

    /// Whether clean-up should run now, and why. Low space runs at most every 6 hours so a
    /// disk that stays full is not walked every minute.
    public static func due(_ s: CleanupSettings, clock: Date?, lastRun: Date?, freePercent: Double?, now: Date) -> CleanupRun.Trigger? {
        guard s.anything else { return nil }
        if s.lowSpacePercent > 0, let free = freePercent, free < Double(s.lowSpacePercent),
           lastRun.map({ now.timeIntervalSince($0) >= 6 * 3600 }) ?? true { return .lowSpace }
        guard let start = [clock, lastRun].compactMap({ $0 }).max() else { return nil }
        return now.timeIntervalSince(start) >= s.schedule.seconds ? .schedule : nil
    }
}

public struct CleanupRecord: Codable, Equatable, Sendable {
    public var path: String
    /// Where it went in the Trash.
    public var trashed: String?
    public var bytes: UInt64
    public var category: CleanupCategory
}

public struct CleanupRun: Codable, Equatable, Sendable, Identifiable {
    public enum Trigger: String, Codable, Sendable { case schedule, lowSpace, manual }
    public var date: Date
    public var trigger: Trigger
    public var moved: [CleanupRecord] = []
    public var failed: [String] = []
    /// Old Trash items removed for good, when allowed.
    public var emptiedCount = 0
    public var emptiedBytes: UInt64 = 0
    public var putBack: [String] = []
    public var id: Date { date }
    public var movedBytes: UInt64 { moved.reduce(0) { $0 + $1.bytes } }
    /// Moved to the Trash and still there (not put back).
    public var keptBytes: UInt64 { moved.filter { !putBack.contains($0.path) }.reduce(0) { $0 + $1.bytes } }
    /// What this run cleaned up: moved to the Trash and not put back, plus old Trash items deleted.
    public var cleanedBytes: UInt64 { keptBytes + emptiedBytes }

    public init(date: Date, trigger: Trigger) { self.date = date; self.trigger = trigger }
}

/// Every run, kept 30 days.
public final class CleanupLog {
    public private(set) var runs: [CleanupRun] = []
    private let url: URL?
    public static let keepDays = 30.0

    public init(fileURL: URL?) {
        url = fileURL
        if let u = fileURL, let d = try? Data(contentsOf: u), let r = try? JSONDecoder().decode([CleanupRun].self, from: d) { runs = r }
    }

    public func add(_ run: CleanupRun, now: Date = Date()) {
        runs.append(run)
        trim(now)
        save()
    }

    public func update(_ run: CleanupRun) {
        guard let i = runs.firstIndex(where: { $0.date == run.date }) else { return }
        runs[i] = run
        save()
    }

    public var last: CleanupRun? { runs.last }

    /// When this app put each Trash item there.
    public var trashedAt: [String: Date] {
        var out: [String: Date] = [:]
        for r in runs { for m in r.moved { if let t = m.trashed { out[t] = r.date } } }
        return out
    }

    /// Runs and bytes cleaned since `since` (the log keeps 30 days).
    public static func total(_ runs: [CleanupRun], since: Date) -> (runs: Int, bytes: UInt64) {
        let r = runs.filter { $0.date >= since }
        return (r.count, r.reduce(0) { $0 + $1.cleanedBytes })
    }

    func trim(_ now: Date) { runs.removeAll { now.timeIntervalSince($0.date) > Self.keepDays * 86_400 } }

    func save() {
        guard let u = url, let d = try? JSONEncoder().encode(runs) else { return }
        Diagnostics.write(d, to: u, what: "clean-up log")
    }
}

/// One run in the history: what it cleaned, per category, without the file list. Small enough
/// to keep the last `CleanupHistory.limit` runs, long after the 30-day log has let them go.
public struct CleanupHistoryEntry: Codable, Equatable, Sendable, Identifiable {
    public struct Part: Codable, Equatable, Sendable {
        public var category: CleanupCategory
        /// Items moved to the Trash, and how much they held.
        public var count: Int
        public var bytes: UInt64
        /// Of those, put back since.
        public var putBackCount = 0
        public var putBackBytes: UInt64 = 0
        /// Moved and still in the Trash or deleted from it: what this category cleared.
        public var clearedBytes: UInt64 { bytes > putBackBytes ? bytes - putBackBytes : 0 }

        public init(category: CleanupCategory, count: Int, bytes: UInt64, putBackCount: Int = 0, putBackBytes: UInt64 = 0) {
            self.category = category; self.count = count; self.bytes = bytes
            self.putBackCount = putBackCount; self.putBackBytes = putBackBytes
        }
    }

    public var date: Date
    public var trigger: CleanupRun.Trigger
    /// Largest first; only categories that moved something.
    public var parts: [Part] = []
    /// Trash items older than the keep limit, deleted for good.
    public var emptiedCount = 0
    public var emptiedBytes: UInt64 = 0
    public var failedCount = 0
    public var id: Date { date }

    public var movedCount: Int { parts.reduce(0) { $0 + $1.count } }
    public var movedBytes: UInt64 { parts.reduce(0) { $0 + $1.bytes } }
    public var putBackCount: Int { parts.reduce(0) { $0 + $1.putBackCount } }
    /// Moved to the Trash and not put back, plus old Trash items deleted.
    public var clearedBytes: UInt64 { parts.reduce(0) { $0 + $1.clearedBytes } + emptiedBytes }

    public init(date: Date, trigger: CleanupRun.Trigger) { self.date = date; self.trigger = trigger }

    public init(_ run: CleanupRun) {
        self.init(date: run.date, trigger: run.trigger)
        let back = Set(run.putBack)
        var by: [CleanupCategory: Part] = [:]
        for m in run.moved {
            var p = by[m.category] ?? Part(category: m.category, count: 0, bytes: 0)
            p.count += 1
            p.bytes += m.bytes
            if back.contains(m.path) { p.putBackCount += 1; p.putBackBytes += m.bytes }
            by[m.category] = p
        }
        parts = by.values.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.category.rawValue < $1.category.rawValue }
        emptiedCount = run.emptiedCount
        emptiedBytes = run.emptiedBytes
        failedCount = run.failed.count
    }
}

/// Every clean-up run, scheduled, low space or Clean now, newest last, capped at `limit`.
public final class CleanupHistory {
    public private(set) var entries: [CleanupHistoryEntry] = []
    private let url: URL?
    public let limit: Int
    public static let defaultLimit = 100

    /// `seed` fills a history that has never been saved, so runs from before it existed show.
    public init(fileURL: URL?, limit: Int = CleanupHistory.defaultLimit, seed: [CleanupRun] = []) {
        url = fileURL
        self.limit = max(1, limit)
        if let u = fileURL, let d = try? Data(contentsOf: u), let e = try? JSONDecoder().decode([CleanupHistoryEntry].self, from: d) {
            entries = e
        } else if !seed.isEmpty {
            entries = seed.map(CleanupHistoryEntry.init).sorted { $0.date < $1.date }
            cap()
            save()
        }
    }

    /// Adds a run, or replaces the entry for the same run (after Put back).
    public func record(_ run: CleanupRun) {
        let e = CleanupHistoryEntry(run)
        if let i = entries.firstIndex(where: { $0.date == run.date }) {
            entries[i] = e
        } else {
            entries.append(e)
            entries.sort { $0.date < $1.date }
            cap()
        }
        save()
    }

    public var last: CleanupHistoryEntry? { entries.last }
    public var newestFirst: [CleanupHistoryEntry] { entries.reversed() }

    /// Runs and bytes cleared over everything kept.
    public var total: (runs: Int, bytes: UInt64) { (entries.count, entries.reduce(0) { $0 + $1.clearedBytes }) }

    private func cap() { if entries.count > limit { entries.removeFirst(entries.count - limit) } }

    private func save() {
        guard let u = url, let d = try? JSONEncoder().encode(entries) else { return }
        Diagnostics.write(d, to: u, what: "clean-up history")
    }
}
