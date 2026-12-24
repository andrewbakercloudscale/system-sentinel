import Foundation
import XCTest
@testable import SentinelCore

final class HealthScoreTests: XCTestCase {
    let GB: UInt64 = 1 << 30
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func status(_ p: MemoryStatus.Pressure = .normal, swap: UInt64 = 0) -> MemoryStatus {
        MemoryStatus(pressure: p, total: 32 * GB, used: 20 * GB, compressed: 2 * GB, swapUsed: swap, swapTotal: swap + GB)
    }

    /// `n` minutes ending now, each made by `f(i)`.
    private func points(_ n: Int, _ f: (Int) -> MemoryHistory.Point) -> [MemoryHistory.Point] {
        (0..<n).map { i in f(i) }
    }

    private func point(_ i: Int, n: Int, swap: UInt64 = 0, pressure: Int = 0, swapIn: Double = 0,
                       apps: [MemoryHistory.App] = []) -> MemoryHistory.Point {
        MemoryHistory.Point(t: Int(now.timeIntervalSince1970) - (n - i) * 60, used: 20 * GB, compressed: 0, swap: swap,
                            pressure: pressure, swapIn: swapIn, apps: apps)
    }

    func testQuietDayIsOK() {
        let p = points(600) { point($0, n: 600) }
        let v = HealthScore.memory(points: p, current: status(), at: now)
        XCTAssertEqual(v.now, .ok)
        XCTAssertEqual(v.overall, .ok)
        XCTAssertTrue(v.culprits.isEmpty)
    }

    func testNormalPressureWithLotsOfSwapIsNotOK() {
        // The Memory tab said "Pressure: Normal" with 9.6 GB in swap and 16 GB earlier.
        let chrome = MemoryHistory.App(key: "chrome", name: "Google Chrome", bytes: 9 * GB, outOfRAM: 4 * GB)
        let mcp = MemoryHistory.App(key: "mcp", name: "chrome-devtools-mcp", bytes: 1 * GB)
        let p = points(600) { i in point(i, n: 600, swap: i > 300 ? 16 * GB : 2 * GB, apps: [chrome, mcp]) }
        let v = HealthScore.memory(points: p, current: status(swap: 9_600 << 20), at: now)
        XCTAssertEqual(v.now, .strained)
        XCTAssertTrue(v.nowText.contains("in swap"))
        XCTAssertEqual(v.overall, .poor)
        XCTAssertTrue(v.overallText.hasPrefix("Swap peaked at 16"))
        XCTAssertEqual(v.culprits.map(\.name), ["Google Chrome", "chrome-devtools-mcp"])
        XCTAssertTrue(v.culprits[0].detail.contains("compressed or in swap"))
    }

    func testThrashingNowIsPoor() {
        let p = points(60) { point($0, n: 60, swap: 4 * GB, swapIn: 8 * 1_048_576) }
        let v = HealthScore.memory(points: p, current: status(swap: 4 * GB), at: now)
        XCTAssertEqual(v.now, .poor)
        XCTAssertEqual(v.overall, .poor)
        XCTAssertTrue(v.overallText.contains("slowed by swap for 1 h"))
    }

    func testShortHistorySaysSo() {
        let v = HealthScore.memory(points: points(5) { point($0, n: 5) }, current: status(.warning), at: now)
        XCTAssertEqual(v.now, .strained)
        XCTAssertEqual(v.overallText, "Not enough history yet")
    }

    func testOldMinutesAreOutsideTheWindow() {
        // Pressure two days ago does not count against today.
        var p = points(100) { MemoryHistory.Point(t: Int(self.now.timeIntervalSince1970) - 2 * 86_400 + $0 * 60, used: 0, compressed: 0, swap: 20 * self.GB, pressure: 2) }
        p += points(100) { point($0, n: 100) }
        XCTAssertEqual(HealthScore.memory(points: p, current: status(), at: now).overall, .ok)
    }

    func testCPU() {
        let busy = HealthScore.load(what: "CPU", minutes: Array(repeating: 85, count: 100) + Array(repeating: 10, count: 200),
                                    nowPercent: 30, shares: [.init(key: "a", name: "Xcode", average: 22), .init(key: "b", name: "Mail", average: 1)], span: "6 h")
        XCTAssertEqual(busy.now, .ok)
        XCTAssertEqual(busy.overall, .poor)
        XCTAssertEqual(busy.overallText, "Average 35%, over 70% for 1 h 40 min")
        XCTAssertEqual(busy.culprits.map(\.name), ["Xcode"])

        let calm = HealthScore.load(what: "CPU", minutes: Array(repeating: 5, count: 100) + [nil, nil], nowPercent: 90, shares: [], span: "6 h")
        XCTAssertEqual(calm.now, .poor)
        XCTAssertEqual(calm.overall, .ok)
        XCTAssertEqual(calm.worst, .poor)
    }

    // MARK: Rings

    func testMemoryRingNowAndOverTheDay() {
        let chrome = MemoryHistory.App(key: "chrome", name: "Google Chrome", bytes: 9 * GB, outOfRAM: 4 * GB)
        // A day mostly fine, with two hours under pressure and 12 GB in swap.
        let p = points(1440) { i in point(i, n: 1440, swap: i > 1200 && i < 1320 ? 12 * GB : 1 * GB,
                                           pressure: i > 1200 && i < 1320 ? 1 : 0, apps: [chrome]) }
        let quietNow = HealthScore.memoryRing(points: p, current: status(), span: .now,
                                              nowApps: [chrome, .init(key: "x", name: "Tiny", bytes: 100 << 20)], at: now)
        XCTAssertEqual(quietNow.score, 100)
        XCTAssertEqual(quietNow.grade, .ok)
        XCTAssertEqual(quietNow.culprits.map(\.name), ["Google Chrome"])
        XCTAssertTrue(quietNow.culprits[0].detail.contains("compressed or in swap"))

        let day = HealthScore.memoryRing(points: p, current: status(), span: .day, at: now)
        XCTAssertEqual(day.grade, .strained, "score \(day.score ?? -1)")
        XCTAssertEqual(day.culprits.first?.name, "Google Chrome")

        // 7 days with only a day of history still scores; 10 minutes is too little for a day.
        XCTAssertNotNil(HealthScore.memoryRing(points: p, current: status(), span: .week, at: now).score)
        XCTAssertNil(HealthScore.memoryRing(points: points(10) { point($0, n: 10) }, current: status(), span: .day, at: now).score)
    }

    func testOneSpikeCapsTheDayButNotTheMonth() {
        // Simulators jumped from 2 GB to 20 GB once; memory was fine otherwise. The day is
        // Strained, the month is OK (it said Strained while the workload said Enough).
        let p = points(3000) { i in
            point(i, n: 3000, apps: [.init(key: "sim", name: "iOS simulators", bytes: i >= 2990 ? 20 * self.GB : 2 * self.GB)])
        }
        let day = HealthScore.memoryRing(points: p, current: status(), span: .day, at: now)
        XCTAssertEqual(day.score, 79)
        let month = HealthScore.memoryRing(points: p, current: status(), span: .month, at: now)
        XCTAssertEqual(month.grade, .ok, "score \(month.score ?? -1)")
        XCTAssertEqual(month.culprits.first?.name, "iOS simulators", "still named")
    }

    func testMemoryScoreSteps() {
        let ram = 32 * GB
        XCTAssertEqual(HealthScore.memoryScore(pressure: 0, swap: 0, swapIn: 0, ram: ram), 100)
        XCTAssertEqual(HealthScore.memoryScore(pressure: 0, swap: 16 * GB, swapIn: 0, ram: ram), 70)
        XCTAssertEqual(HealthScore.memoryScore(pressure: 1, swap: 0, swapIn: 0, ram: ram), 50)
        XCTAssertEqual(HealthScore.memoryScore(pressure: 2, swap: 0, swapIn: 0, ram: ram), 20)
        XCTAssertEqual(HealthScore.memoryScore(pressure: 0, swap: 0, swapIn: 8 * 1_048_576, ram: ram), 25)
    }

    func testLoadRing() {
        let shares: [HealthScore.Share] = [.init(key: "a", name: "Xcode", average: 22), .init(key: "b", name: "Mail", average: 1)]
        let now = HealthScore.loadRing(what: "CPU", span: .now, nowPercent: 90, hourly: [], shares: shares)
        XCTAssertEqual(now.score, 31)
        XCTAssertEqual(now.grade, .poor)
        XCTAssertEqual(now.culprits.map(\.name), ["Xcode"])

        let calmWeek = HealthScore.loadRing(what: "CPU", span: .week, nowPercent: 90, hourly: Array(repeating: 10, count: 100) + [nil], shares: shares)
        XCTAssertEqual(calmWeek.score, 100)
        XCTAssertEqual(calmWeek.summary, "Average 10%, busiest hour 10%")

        let busyDay = HealthScore.loadRing(what: "CPU", span: .day, nowPercent: 5, hourly: Array(repeating: 80, count: 6) + Array(repeating: 10, count: 18), shares: [])
        XCTAssertEqual(busyDay.grade, .strained, "score \(busyDay.score ?? -1)")
        XCTAssertTrue(busyDay.summary.contains("6 hours over 70%"))

        XCTAssertNil(HealthScore.loadRing(what: "CPU", span: .month, nowPercent: 5, hourly: [nil, 3], shares: []).score)
    }
}

final class ChromeTasksTests: XCTestCase {
    func testParseRowsAsChromeShowsThem() {
        let rows = [["Column Task", "Column Memory footprint", "Column CPU", "Column Network", "Column Process ID"],
                    ["Tab: DStv - Watch Live", "2,5 GB", "12,0", "0", "41285"],
                    ["Subframe: https://youtube.com/", "47.4 MB", "0.0", "0", "93260"],
                    ["Extension: Claude", "39.1 MB", "0.0", "0", "93075"],
                    ["Tool: Omnibox", "–", "–", "–", "93218"],
                    ["Browser", "400 MB", "1.0", "0", "100"],
                    ["Tab: no pid", "1 GB", "0", "0", ""]]
        let t = ChromeTasks.parse(rows: rows)
        XCTAssertEqual(t.count, 5)
        XCTAssertEqual(t[0], ChromeTasks.Task(kind: .tab, title: "DStv - Watch Live", pid: 41285, bytes: UInt64(2.5 * 1_073_741_824), cpu: 12))
        XCTAssertEqual(t[1].kind, .subframe)
        XCTAssertEqual(t[2].kind, .addOn)
        XCTAssertEqual(t[3].kind, .other)
        XCTAssertNil(t[3].bytes)
    }

    func testTabsSharingAProcessKeepTheirNames() {
        let rows = [["Tab: Example Domain", "21.0 MB", "0.0", "0", "92364"],
                    ["Tab: Example Domain 2", "", "", "", ""],
                    ["Tab: Example Domain 3", "", "", "", ""]]
        let t = ChromeTasks.parse(rows: rows)
        XCTAssertEqual(t.map(\.pid), [92364, 92364, 92364])
        XCTAssertEqual(ChromeTasks.heavy(t) { _ in nil }.first?.titles.count, 3)
    }

    func testStripTabTitles() {
        let m = ChromeTasks.stripTab("Example Domain - Memory usage - 21.0 MB")
        XCTAssertEqual(m.title, "Example Domain")
        XCTAssertEqual(m.bytes, ChromeTasks.bytes("21.0 MB"))
        let c = ChromeTasks.stripTab("DStv - Watch Live sports – Crashed")
        XCTAssertEqual(c.title, "DStv - Watch Live sports")
        XCTAssertTrue(c.crashed)
        XCTAssertEqual(ChromeTasks.stripTab("Admin · Weekly Allowance"), ChromeTasks.StripTab(title: "Admin · Weekly Allowance"))
        XCTAssertTrue(ChromeTasks.stripTab("YouTube - Audio playing").audio)
        let i = ChromeTasks.stripTab("Admin · Weekly Allowance - Inactive tab - 89.4 MB freed up")
        XCTAssertEqual(i.title, "Admin · Weekly Allowance")
        XCTAssertTrue(i.asleep)
    }

    func testChromesOwnSubframesAreLeftOut() {
        let t = ChromeTasks.parse(rows: [["Tab: New tab", "40 MB", "0", "0", "44969"],
                                         ["Subframe: chrome-untrusted://new-tab-page/", "", "", "", ""],
                                         ["Subframe: https://ads.example", "", "", "", ""]])
        XCTAssertEqual(ChromeTasks.heavy(t) { _ in nil }.first?.titles, ["New tab", "https://ads.example"])
    }

    func testBytes() {
        XCTAssertEqual(ChromeTasks.bytes("141 MB"), 141 << 20)
        XCTAssertEqual(ChromeTasks.bytes("980 K"), 980 << 10)
        XCTAssertEqual(ChromeTasks.bytes("1,73 GB"), UInt64(1.73 * 1_073_741_824))
        XCTAssertEqual(ChromeTasks.bytes("1,234.5 MB"), UInt64(1234.5 * 1_048_576))
        XCTAssertNil(ChromeTasks.bytes("–"))
    }

    func testHeavyGroupsByProcessAndPrefersOurFootprint() {
        let t = [ChromeTasks.Task(kind: .subframe, title: "https://ads.example/", pid: 7, bytes: 50 << 20, cpu: 0),
                 ChromeTasks.Task(kind: .tab, title: "News", pid: 7, bytes: 50 << 20, cpu: 0),
                 ChromeTasks.Task(kind: .tab, title: "DStv", pid: 9, bytes: nil, cpu: 0),
                 ChromeTasks.Task(kind: .other, title: "GPU Process", pid: 3, bytes: 900 << 20, cpu: 0)]
        let h = ChromeTasks.heavy(t) { $0 == 9 ? 2_500 << 20 : nil }
        XCTAssertEqual(h.map(\.pid), [9, 7])
        XCTAssertEqual(h[0].bytes, 2_500 << 20)
        XCTAssertEqual(h[1].kind, .tab)
        XCTAssertEqual(h[1].titles, ["https://ads.example/", "News"])
    }

    func testMemorySaver() {
        let on = Data(#"{"performance_tuning":{"high_efficiency_mode":{"state":2}}}"#.utf8)
        XCTAssertEqual(ChromeTasks.memorySaver(localState: on), ChromeTasks.MemorySaver(on: true, level: nil))
        XCTAssertEqual(ChromeTasks.memorySaver(localState: on)?.levelName, "Balanced")
        let max = Data(#"{"performance_tuning":{"high_efficiency_mode":{"state":2},"memory_saver_mode":{"aggressiveness":2}}}"#.utf8)
        XCTAssertEqual(ChromeTasks.memorySaver(localState: max)?.levelName, "Maximum")
        let now = Data(#"{"performance_tuning":{"high_efficiency_mode":{"aggressiveness":2,"state":2}}}"#.utf8)
        XCTAssertEqual(ChromeTasks.memorySaver(localState: now)?.levelName, "Maximum")
        XCTAssertEqual(ChromeTasks.memorySaver(localState: Data(#"{"performance_tuning":{"high_efficiency_mode":{"state":0}}}"#.utf8))?.on, false)
        XCTAssertNil(ChromeTasks.memorySaver(localState: Data("{}".utf8)))
    }
}
