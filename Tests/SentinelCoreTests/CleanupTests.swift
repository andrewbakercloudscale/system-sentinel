import XCTest
@testable import SentinelCore

final class CleanupTests: XCTestCase {
    var root: URL!
    var home: URL { root.appendingPathComponent("home") }
    var temp: URL { root.appendingPathComponent("tmp") }
    var fakeTrash: URL { root.appendingPathComponent("trash") }
    let fm = FileManager.default
    let now = Date()

    override func setUpWithError() throws {
        // The file system answers with /private/var; start from there so paths compare.
        let t = fm.temporaryDirectory.path
        root = URL(fileURLWithPath: (t.hasPrefix("/var/") ? "/private" + t : t)).appendingPathComponent("cleanup-\(UUID().uuidString)")
        for d in [home, temp, fakeTrash] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    /// A file of `kb` kilobytes, last changed and opened `days` ago.
    @discardableResult
    func file(_ rel: String, in base: URL? = nil, kb: Int = 8, days: Double) throws -> URL {
        let url = (base ?? home).appendingPathComponent(rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: kb * 1024).write(to: url)
        age(url, days: days)
        // Its folders too, as they would be had it arrived then.
        var dir = url.deletingLastPathComponent()
        let stop = (base ?? home).path
        while dir.path.count > stop.count { age(dir, days: days); dir.deleteLastPathComponent() }
        return url
    }

    func age(_ url: URL, days: Double) {
        let d = now.addingTimeInterval(-days * 86_400)
        var tv = [timeval(tv_sec: Int(d.timeIntervalSince1970), tv_usec: 0), timeval(tv_sec: Int(d.timeIntervalSince1970), tv_usec: 0)]
        _ = utimes(url.path, &tv)
    }

    func ctx(running: Set<String> = [], open: Set<String> = [], nodeModules: [String] = [], apps: [String] = []) -> CleanupContext {
        CleanupContext(home: home, temp: temp, now: now, running: running, open: open, nodeModules: nodeModules, installedApps: apps)
    }

    func settings(_ cats: CleanupCategory...) -> CleanupSettings {
        var s = CleanupSettings()
        s.enabled = Set(cats)
        return s
    }

    /// Moves into a temporary folder instead of the real Trash.
    func mover(_ url: URL) throws -> URL? {
        let to = fakeTrash.appendingPathComponent(url.lastPathComponent)
        try fm.moveItem(at: url, to: to)
        return to
    }

    // MARK: Off by default

    func testNothingIsOnByDefault() {
        let s = CleanupSettings()
        XCTAssertTrue(s.enabled.isEmpty)
        XCTAssertFalse(s.emptyTrash)
        XCTAssertFalse(s.anything)
        XCTAssertEqual(s.trashKeepDays, 7)
    }

    func testNothingTickedPlansNothing() throws {
        try file("Library/Logs/old.log", days: 400)
        try file("old.tmp", in: temp, days: 400)
        XCTAssertTrue(Cleanup.plan(CleanupSettings(), ctx: ctx()).isEmpty)
        XCTAssertNil(Cleanup.due(CleanupSettings(), clock: nil, lastRun: nil, freePercent: 1, now: now))
    }

    // MARK: Categories

    func testTemporaryFilesByAge() throws {
        try file("old.tmp", in: temp, days: 10)
        try file("new.tmp", in: temp, days: 1)
        try file("com.apple.thing/x", in: temp, days: 10)
        try file(".com.openai.codex.9B19D9/x", in: temp, days: 10)
        let items = Cleanup.plan(settings(.temporary), ctx: ctx(running: ["com.openai.codex"]))
        XCTAssertEqual(items.map(\.name), ["old.tmp"])
    }

    func testAFolderIsAsNewAsItsNewestFile() throws {
        try file("job/a", in: temp, days: 30)
        try file("job/b", in: temp, days: 0.5)
        age(temp.appendingPathComponent("job"), days: 30)
        XCTAssertTrue(Cleanup.plan(settings(.temporary), ctx: ctx()).isEmpty)
    }

    func testLogsAreFilesOverTheirAge() throws {
        try file("Library/Logs/App/old.log", days: 45)
        try file("Library/Logs/App/new.log", days: 2)
        var s = settings(.logs)
        XCTAssertEqual(Cleanup.plan(s, ctx: ctx()).map(\.name), ["old.log"])
        s.setDays(.logs, 90)
        XCTAssertTrue(Cleanup.plan(s, ctx: ctx()).isEmpty)
    }

    func testDeveloperCaches() throws {
        try file("Library/Developer/Xcode/DerivedData/Old-abc/x.o", days: 60)
        try file("Library/Developer/Xcode/DerivedData/New-def/x.o", days: 2)
        try file("Library/Caches/go-build/aa/blob", days: 40)
        let names = Set(Cleanup.plan(settings(.developer), ctx: ctx()).map(\.name))
        XCTAssertEqual(names, ["Old-abc", "aa"])
    }

    func testAppCachesSkipRunningAppsAndOtherCategories() throws {
        try file("Library/Caches/com.example.Closed/a", days: 30)
        try file("Library/Caches/com.example.Open/a", days: 30)
        try file("Library/Caches/com.apple.Safari/a", days: 30)
        try file("Library/Caches/go-build/aa/b", days: 30)
        try file("Library/Caches/com.example.Busy/old", days: 30)
        try file("Library/Caches/com.example.Busy/new", days: 1)
        let items = Cleanup.plan(settings(.appCaches), ctx: ctx(running: ["com.example.open"]))
        // Whole folders, and only those untouched throughout.
        XCTAssertEqual(items.map(\.path), [home.appendingPathComponent("Library/Caches/com.example.Closed").path])
    }

    func testBrowserCachesOnlyWhileClosed() throws {
        try file("Library/Caches/Google/Chrome/Default/Cache/f", days: 0)
        try file("Library/Application Support/Google/Chrome/Default/Service Worker/CacheStorage/abc/f", days: 0)
        try file("Library/Application Support/Google/Chrome/Default/Bookmarks", days: 0)
        let closed = Cleanup.plan(settings(.browsers), ctx: ctx())
        XCTAssertEqual(Set(closed.map(\.name)), ["Default", "abc"])
        XCTAssertFalse(closed.contains { $0.path.hasSuffix("Bookmarks") })
        XCTAssertTrue(Cleanup.plan(settings(.browsers), ctx: ctx(running: ["com.google.Chrome"])).isEmpty)
    }

    func testOldDownloads() throws {
        try file("Downloads/old.pdf", days: 200)
        try file("Downloads/new.pdf", days: 5)
        try file("Downloads/.hidden", days: 200)
        // Date added counts as a use: both just arrived, so neither goes yet.
        XCTAssertTrue(Cleanup.plan(settings(.downloads), ctx: ctx()).isEmpty)
        var later = ctx()
        later.now = now.addingTimeInterval(100 * 86_400)
        XCTAssertEqual(Set(Cleanup.plan(settings(.downloads), ctx: later).map(\.name)), ["old.pdf", "new.pdf"])
    }

    func testInstallersOfInstalledAppsOnly() throws {
        try file("Downloads/Slack-4.41.97-macOS.dmg", days: 0)
        try file("Downloads/googlechrome.dmg", days: 0)
        try file("Downloads/Mystery-1.0.pkg", days: 0)
        try file("Downloads/notes.zip", days: 0)
        var s = settings(.installers)
        s.setDays(.installers, 1)
        // Date added is set by the move into Downloads, so the age test runs on a fresh file
        // only when the limit allows it: check the matching first.
        XCTAssertEqual(Cleanup.installerApp("Slack-4.41.97-macOS.dmg", apps: ["slack", "notes"]), "slack")
        XCTAssertEqual(Cleanup.installerApp("googlechrome.dmg", apps: ["googlechrome"]), "googlechrome")
        XCTAssertNil(Cleanup.installerApp("Mystery-1.0.pkg", apps: ["slack"]))
        XCTAssertNil(Cleanup.installerApp("claude-burst.zip", apps: ["claude"]))
        XCTAssertNil(Cleanup.installerApp("Claudette.dmg", apps: ["claude"]))
        XCTAssertEqual(Cleanup.installerApp("Claude-arm64.dmg", apps: ["claude"]), "claude")
        XCTAssertEqual(Cleanup.installerApp("Docker.dmg", apps: ["docker"]), "docker")
        XCTAssertEqual(Cleanup.installerApp("Google Chrome 131 universal.pkg", apps: ["googlechrome"]), "googlechrome")
        let items = Cleanup.plan(s, ctx: ctx(apps: ["Slack", "Google Chrome"]))
        // Just arrived (date added is now), so nothing yet.
        XCTAssertTrue(items.isEmpty)
    }

    func testNodeModulesOfIdleProjectsEvenInDocuments() throws {
        try file("Documents/old/package.json", days: 200)
        try file("Documents/old/node_modules/x/index.js", days: 200)
        try file("Documents/live/package.json", days: 3)
        try file("Documents/live/node_modules/x/index.js", days: 200)
        let nm = ["Documents/old/node_modules", "Documents/live/node_modules"].map { home.appendingPathComponent($0).path }
        let items = Cleanup.plan(settings(.nodeModules), ctx: ctx(nodeModules: nm))
        XCTAssertEqual(items.map(\.path), [nm[0]])
    }

    // MARK: Safety

    func testNeverOutsideHomeOrInPersonalFolders() {
        let s = CleanupSettings(), h = home.path, t = temp.path
        XCTAssertFalse(Cleanup.allowed("/etc/hosts", category: .logs, settings: s, home: h, temp: t))
        XCTAssertFalse(Cleanup.allowed(h + "/Pictures/Photos Library.photoslibrary", category: .downloads, settings: s, home: h, temp: t))
        XCTAssertFalse(Cleanup.allowed(h + "/Documents/report.docx", category: .downloads, settings: s, home: h, temp: t))
        XCTAssertFalse(Cleanup.allowed(h + "/Desktop/a.png", category: .temporary, settings: s, home: h, temp: t))
        XCTAssertFalse(Cleanup.allowed(h + "/Library/Mobile Documents/x", category: .appCaches, settings: s, home: h, temp: t))
        XCTAssertFalse(Cleanup.allowed(h + "/Library/Caches/../../Documents", category: .appCaches, settings: s, home: h, temp: t))
        XCTAssertTrue(Cleanup.allowed(h + "/Documents/p/node_modules", category: .nodeModules, settings: s, home: h, temp: t))
        XCTAssertFalse(Cleanup.allowed(h + "/Documents/p/node_modules", category: .downloads, settings: s, home: h, temp: t))
        XCTAssertTrue(Cleanup.allowed(h + "/Library/Logs/a.log", category: .logs, settings: s, home: h, temp: t))
    }

    func testLinksAreLeftAlone() throws {
        let target = try file("Documents/precious.txt", days: 400)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: temp.appendingPathComponent("link"), withDestinationURL: target)
        age(temp.appendingPathComponent("link"), days: 400)
        let items = Cleanup.plan(settings(.temporary), ctx: ctx())
        XCTAssertFalse(items.contains { $0.name == "link" })
        XCTAssertTrue(fm.fileExists(atPath: target.path))
    }

    func testExclusions() throws {
        try file("Library/Logs/keep/a.log", days: 100)
        try file("Library/Logs/go/b.log", days: 100)
        var s = settings(.logs)
        s.exclusions = Cleanup.parseExclusions("~/Library/Logs/keep, nothing")
        XCTAssertEqual(Cleanup.plan(s, ctx: ctx()).map(\.name), ["b.log"])
        s.exclusions = ["go"]
        XCTAssertEqual(Cleanup.plan(s, ctx: ctx()).map(\.name), ["a.log"])
    }

    func testOpenFilesAreSkipped() throws {
        let busy = try file("job/a", in: temp, days: 30)
        age(temp.appendingPathComponent("job"), days: 30)
        try file("idle.tmp", in: temp, days: 30)
        let items = Cleanup.plan(settings(.temporary), ctx: ctx(open: [busy.path]))
        XCTAssertEqual(items.map(\.name), ["idle.tmp"])
    }

    // MARK: Moving and putting back

    func testTrashThenPutBack() throws {
        let a = try file("Library/Logs/a.log", days: 100)
        let items = Cleanup.plan(settings(.logs), ctx: ctx())
        let run = Cleanup.trash(items, trigger: .manual, mover: mover)
        XCTAssertEqual(run.moved.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: a.path))
        XCTAssertGreaterThan(run.movedBytes, 0)
        XCTAssertEqual(Cleanup.putBack(run.moved), [a.path])
        XCTAssertTrue(fm.fileExists(atPath: a.path))
    }

    func testPutBackNeverOverwrites() throws {
        let a = try file("Library/Logs/a.log", days: 100)
        let run = Cleanup.trash(Cleanup.plan(settings(.logs), ctx: ctx()), trigger: .manual, mover: mover)
        try Data("new".utf8).write(to: a)
        XCTAssertTrue(Cleanup.putBack(run.moved).isEmpty)
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), "new")
    }

    func testFailuresAreRecorded() throws {
        try file("Library/Logs/a.log", days: 100)
        let run = Cleanup.trash(Cleanup.plan(settings(.logs), ctx: ctx()), trigger: .manual) { _ in throw CocoaError(.fileWriteNoPermission) }
        XCTAssertEqual(run.failed.count, 1)
        XCTAssertTrue(run.moved.isEmpty)
    }

    // MARK: The Trash

    func testOldTrashKeepsTheMinimum() throws {
        let fresh = try file("fresh", in: fakeTrash, days: 0)
        let old = try file("old", in: fakeTrash, days: 30)
        // Date added and ctime are now for both (just written), so only what this app
        // recorded can make one old; dates in the past are ignored when a later one exists.
        let items = Cleanup.oldTrash(fakeTrash, keepDays: 7, now: now.addingTimeInterval(8 * 86_400))
        XCTAssertEqual(Set(items.map(\.name)), ["fresh", "old"])
        XCTAssertTrue(Cleanup.oldTrash(fakeTrash, keepDays: 7, now: now).isEmpty)
        XCTAssertTrue(Cleanup.oldTrash(fakeTrash, keepDays: 7, now: now.addingTimeInterval(8 * 86_400),
                                       recorded: [fresh.path: now.addingTimeInterval(5 * 86_400), old.path: now.addingTimeInterval(5 * 86_400)]).isEmpty)
    }

    func testRemoveOnlyTouchesTheTrash() throws {
        let inTrash = try file("x", in: fakeTrash, days: 0)
        let outside = try file("Library/Logs/keep.log", days: 0)
        let items = [CleanupItem(path: inTrash.path, bytes: 1, category: .temporary),
                     CleanupItem(path: outside.path, bytes: 1, category: .temporary)]
        let r = Cleanup.remove(items, trash: fakeTrash) { try FileManager.default.removeItem(at: $0) }
        XCTAssertEqual(r.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: inTrash.path))
        XCTAssertTrue(fm.fileExists(atPath: outside.path))
    }

    // MARK: When

    func testDue() {
        var s = settings(.logs)
        let day = 86_400.0
        XCTAssertNil(Cleanup.due(s, clock: nil, lastRun: nil, freePercent: 50, now: now), "no clock yet: not until saved")
        XCTAssertNil(Cleanup.due(s, clock: now.addingTimeInterval(-day), lastRun: nil, freePercent: 50, now: now))
        XCTAssertEqual(Cleanup.due(s, clock: now.addingTimeInterval(-8 * day), lastRun: nil, freePercent: 50, now: now), .schedule)
        XCTAssertNil(Cleanup.due(s, clock: now.addingTimeInterval(-8 * day), lastRun: now.addingTimeInterval(-day), freePercent: 50, now: now))
        XCTAssertEqual(Cleanup.due(s, clock: now, lastRun: now.addingTimeInterval(-7 * 3600), freePercent: 5, now: now), .lowSpace)
        XCTAssertNil(Cleanup.due(s, clock: now, lastRun: now.addingTimeInterval(-3600), freePercent: 5, now: now))
        s.lowSpacePercent = 0
        XCTAssertNil(Cleanup.due(s, clock: now, lastRun: nil, freePercent: 1, now: now))
        s.schedule = .daily
        XCTAssertEqual(Cleanup.due(s, clock: now.addingTimeInterval(-25 * 3600), lastRun: nil, freePercent: 50, now: now), .schedule)
    }

    func testSettingsRoundTrip() throws {
        var s = settings(.logs, .developer)
        s.setDays(.logs, 90)
        s.emptyTrash = true
        s.trashKeepDays = 14
        s.exclusions = ["~/keep"]
        let back = try JSONDecoder().decode(CleanupSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
        XCTAssertEqual(back.days(.logs), 90)
        XCTAssertEqual(back.days(.developer), 30)
        XCTAssertNil(back.days(.browsers))
    }

    func testLogKeepsThirtyDays() throws {
        let url = root.appendingPathComponent("log.json")
        let log = CleanupLog(fileURL: url)
        log.add(CleanupRun(date: now.addingTimeInterval(-40 * 86_400), trigger: .schedule), now: now)
        var r = CleanupRun(date: now, trigger: .manual)
        r.moved = [CleanupRecord(path: "/a", trashed: "/t/a", bytes: 5, category: .logs)]
        log.add(r, now: now)
        let again = CleanupLog(fileURL: url)
        XCTAssertEqual(again.runs.count, 1)
        XCTAssertEqual(again.trashedAt["/t/a"]?.timeIntervalSince1970 ?? 0, now.timeIntervalSince1970, accuracy: 1)
    }

    func testCleanedBytesAndThirtyDayTotal() {
        let now = Date()
        var a = CleanupRun(date: now.addingTimeInterval(-3_600), trigger: .schedule)
        a.moved = [CleanupRecord(path: "/a", trashed: nil, bytes: 1_000, category: .logs),
                   CleanupRecord(path: "/b", trashed: nil, bytes: 500, category: .logs)]
        a.putBack = ["/b"]
        a.emptiedCount = 2; a.emptiedBytes = 200
        XCTAssertEqual(a.cleanedBytes, 1_200)
        var old = CleanupRun(date: now.addingTimeInterval(-40 * 86_400), trigger: .manual)
        old.emptiedBytes = 9_999
        let t = CleanupLog.total([old, a], since: now.addingTimeInterval(-30 * 86_400))
        XCTAssertEqual(t.runs, 1)
        XCTAssertEqual(t.bytes, 1_200)
    }

    func run(_ date: Date, _ trigger: CleanupRun.Trigger = .schedule, moved: [(String, UInt64, CleanupCategory)] = []) -> CleanupRun {
        var r = CleanupRun(date: date, trigger: trigger)
        r.moved = moved.map { CleanupRecord(path: $0.0, trashed: "/t" + $0.0, bytes: $0.1, category: $0.2) }
        return r
    }

    func testHistoryEntrySumsPerCategory() {
        var r = run(now, .lowSpace, moved: [("/a", 100, .logs), ("/b", 50, .logs), ("/c", 1_000, .developer)])
        r.putBack = ["/b"]
        r.emptiedCount = 3; r.emptiedBytes = 7
        r.failed = ["/x"]
        let e = CleanupHistoryEntry(r)
        XCTAssertEqual(e.trigger, .lowSpace)
        XCTAssertEqual(e.parts.map(\.category), [.developer, .logs], "largest first")
        XCTAssertEqual(e.parts[1].count, 2)
        XCTAssertEqual(e.parts[1].bytes, 150)
        XCTAssertEqual(e.parts[1].putBackCount, 1)
        XCTAssertEqual(e.parts[1].clearedBytes, 100)
        XCTAssertEqual(e.movedCount, 3)
        XCTAssertEqual(e.movedBytes, 1_150)
        XCTAssertEqual(e.failedCount, 1)
        XCTAssertEqual(e.clearedBytes, 1_107, "moved, less put back, plus old Trash deleted")
        XCTAssertEqual(e.clearedBytes, r.cleanedBytes)
    }

    func testHistoryRecordsPersistsAndTotals() {
        let url = root.appendingPathComponent("history.json")
        let h = CleanupHistory(fileURL: url)
        XCTAssertNil(h.last)
        XCTAssertEqual(h.total.runs, 0)
        h.record(run(now.addingTimeInterval(-86_400), .manual, moved: [("/a", 10, .temporary)]))
        var later = run(now, .schedule, moved: [("/b", 20, .browsers)])
        later.emptiedBytes = 5
        h.record(later)
        XCTAssertEqual(h.newestFirst.map(\.trigger), [.schedule, .manual])
        XCTAssertEqual(h.total.runs, 2)
        XCTAssertEqual(h.total.bytes, 35)

        let again = CleanupHistory(fileURL: url)
        XCTAssertEqual(again.entries, h.entries)
        XCTAssertEqual(again.last?.clearedBytes, 25)
    }

    func testReclaimMergesRunsAndOwnActionsAutomaticApart() {
        let gb: UInt64 = 1 << 30
        let auto = CleanupHistory(fileURL: nil)
        auto.record(run(now.addingTimeInterval(-3600), .schedule, moved: [("/a", 2 * gb, .temporary)]))
        auto.record(run(now.addingTimeInterval(-1800), .manual, moved: [("/b", gb, .downloads)]))
        auto.record(run(now.addingTimeInterval(-900), .lowSpace, moved: []))   // cleared nothing: left out
        auto.record(run(now.addingTimeInterval(-200 * 86_400), .schedule, moved: [("/c", gb, .logs)]))   // too old
        let own = [ReclaimEvent(date: now.addingTimeInterval(-60), source: .manual, what: "Emptied the Trash", bytes: 3 * gb)]
        let m = ReclaimEvent.merged(own, runs: auto.entries, since: now.addingTimeInterval(-7 * 86_400))
        XCTAssertEqual(m.map(\.source), [.automatic, .manual, .manual], "oldest first; Run now counts as yours")
        XCTAssertEqual(m[1].what, "Clean-up you ran (Run now)")
        let t = ReclaimEvent.totals(m)
        XCTAssertEqual(t.automatic, 2 * gb)
        XCTAssertEqual(t.manual, 4 * gb)
    }

    func testReclaimFreedPrefersKnownSizeElseDiskGain() {
        XCTAssertEqual(ReclaimEvent.freed(known: 500, before: 100, after: 900), 500)
        XCTAssertEqual(ReclaimEvent.freed(known: 0, before: 100, after: 900), 800)
        XCTAssertEqual(ReclaimEvent.freed(known: nil, before: 900, after: 100), 0, "disk filled meanwhile: nothing to claim")
        XCTAssertEqual(ReclaimEvent.freed(known: nil, before: nil, after: 100), 0)
    }

    func testReclaimLogPersistsSkipsTinyAndAgesOut() {
        let url = root.appendingPathComponent("space-freed.json")
        let log = ReclaimLog(fileURL: url)
        log.add(ReclaimEvent(date: now.addingTimeInterval(-100 * 86_400), source: .manual, what: "old", bytes: 1 << 30), now: now)
        log.add(ReclaimEvent(date: now, source: .manual, what: "tiny", bytes: 1_000), now: now)
        log.add(ReclaimEvent(date: now, source: .manual, what: "Emptied the Trash", bytes: 1 << 30), now: now)
        XCTAssertEqual(log.events.map(\.what), ["Emptied the Trash"], "over 90 days and under 1 MB are dropped")
        XCTAssertEqual(ReclaimLog(fileURL: url).events, log.events)
    }

    func testHistoryPutBackReplacesTheSameRun() {
        let h = CleanupHistory(fileURL: root.appendingPathComponent("history.json"))
        var r = run(now, .manual, moved: [("/a", 10, .downloads), ("/b", 30, .downloads)])
        h.record(r)
        r.putBack = ["/b"]
        h.record(r)
        XCTAssertEqual(h.entries.count, 1)
        XCTAssertEqual(h.last?.clearedBytes, 10)
        XCTAssertEqual(h.last?.putBackCount, 1)
    }

    func testHistoryKeepsTheNewestUpToItsLimit() {
        let url = root.appendingPathComponent("history.json")
        let h = CleanupHistory(fileURL: url, limit: 3)
        for i in 0..<5 { h.record(run(now.addingTimeInterval(Double(i) * 60), moved: [("/\(i)", UInt64(i), .logs)])) }
        XCTAssertEqual(h.entries.count, 3)
        XCTAssertEqual(h.entries.map(\.movedBytes), [2, 3, 4], "oldest dropped first")
        XCTAssertEqual(CleanupHistory(fileURL: url, limit: 3).entries.count, 3)
        XCTAssertEqual(CleanupHistory.defaultLimit, 100)
        let big = CleanupHistory(fileURL: nil)
        for i in 0..<120 { big.record(run(now.addingTimeInterval(Double(i)))) }
        XCTAssertEqual(big.entries.count, 100)
    }

    func testHistorySeedsFromTheLogOnlyOnce() {
        let url = root.appendingPathComponent("history.json")
        let seeded = CleanupHistory(fileURL: url, seed: [run(now, moved: [("/a", 9, .nodeModules)]), run(now.addingTimeInterval(-60))])
        XCTAssertEqual(seeded.entries.map(\.movedBytes), [0, 9], "sorted oldest first")
        // A saved history wins over the log, which forgets runs after 30 days.
        let reopened = CleanupHistory(fileURL: url, seed: [run(now.addingTimeInterval(60))])
        XCTAssertEqual(reopened.entries.count, 2)
    }

    func testHistoryEntryRoundTrip() throws {
        let e = CleanupHistoryEntry(run(now, moved: [("/a", 4, .installers)]))
        let back = try JSONDecoder().decode([CleanupHistoryEntry].self, from: JSONEncoder().encode([e]))
        XCTAssertEqual(back, [e])
    }
}

