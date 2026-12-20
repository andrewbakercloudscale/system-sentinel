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
        XCTAssertEqual(ChromeTasks.memorySaver(localState: Data(#"{"performance_tuning":{"high_efficiency_mode":{"state":0}}}"#.utf8))?.on, false)
        XCTAssertNil(ChromeTasks.memorySaver(localState: Data("{}".utf8)))
    }
}
