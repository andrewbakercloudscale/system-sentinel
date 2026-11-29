import XCTest
@testable import SentinelCore

final class PowerRankingTests: XCTestCase {
    /// Two hours: the first, A does all the work at 12.5 W; the second, A and B split 6.5 W 3:1.
    func testSplitsEachHoursDrawByThatHoursImpact() {
        let h0 = 1_000 * 3600
        let usage = DailyUsage(fileURL: nil, maxStep: 60)
        func tick(_ t: Int, _ a: Double, _ b: Double) {
            usage.record([ProcessSample(pid: 1, uid: 501, cpu: a, path: "/A"),
                          ProcessSample(pid: 2, uid: 501, cpu: b, path: "/B")], at: Date(timeIntervalSince1970: TimeInterval(t)))
        }
        for m in 0...60 { tick(h0 + m * 60, 50, 0) }
        for m in 1...59 { tick(h0 + 3600 + m * 60, 30, 10) }
        var power: [PowerHistory.Point] = []
        for m in 0..<60 { power.append(.init(t: h0 + m * 60, watts: 12.5, onBattery: true, percent: 80, n: 1)) }
        for m in 0..<60 { power.append(.init(t: h0 + 3600 + m * 60, watts: 6.5, onBattery: true, percent: 79, n: 1)) }

        let rows = PowerRanking.top(usage: usage, power: power, at: Date(timeIntervalSince1970: TimeInterval(h0 + 7200)), hours: 3)
        XCTAssertEqual(rows.map(\.key), ["/A", "/B"])
        let a = rows[0], b = rows[1]
        // A: 10 Wh in the first hour, 3 of the second's 4 Wh.
        XCTAssertEqual(a.wattHours, 13, accuracy: 0.1)
        XCTAssertEqual(b.wattHours, 1, accuracy: 0.1)
        XCTAssertEqual(a.averageWatts, 6.5, accuracy: 0.1)
        XCTAssertEqual(a.busiestHourWatts, 10, accuracy: 0.1)
        XCTAssertEqual(a.peakWatts, 10, accuracy: 0.1)
        XCTAssertEqual(b.peakWatts, 1, accuracy: 0.1)
        XCTAssertEqual(a.share + b.share, 1, accuracy: 0.001)
    }

    func testNoPowerReadingsGivesNothing() {
        let usage = DailyUsage(fileURL: nil)
        XCTAssertTrue(PowerRanking.top(usage: usage, power: [], at: Date(), hours: 168).isEmpty)
    }

    func testMemoryAveragesOverReadingsAndKeepsSwapApart() {
        let g: UInt64 = 1 << 30
        func pt(_ t: Int, _ apps: [MemoryHistory.App]) -> MemoryHistory.Point {
            .init(t: t, used: 20 * g, compressed: 0, swap: 0, pressure: 0, apps: apps)
        }
        let points = [
            pt(100, [.init(key: "/A", name: "A", bytes: 4 * g, outOfRAM: 1 * g), .init(key: "/B", name: "B", bytes: 2 * g, outOfRAM: 0)]),
            pt(160, [.init(key: "/A", name: "A", bytes: 8 * g, outOfRAM: 3 * g)]),
            pt(220, []),   // thinned: no app list, not counted
            pt(10, [.init(key: "/C", name: "C", bytes: 30 * g)]),   // before the period
        ]
        let rows = MemoryRanking.top(points, since: 50)
        XCTAssertEqual(rows.map(\.key), ["/A", "/B"])
        XCTAssertEqual(rows[0].averageBytes, 6 * g)
        XCTAssertEqual(rows[0].peakBytes, 8 * g)
        XCTAssertEqual(rows[0].averageSwap, 2 * g)
        XCTAssertEqual(rows[0].peakSwap, 3 * g)
        XCTAssertEqual(rows[0].presence, 1)
        XCTAssertEqual(rows[1].presence, 0.5)
        XCTAssertEqual(rows[0].share, 12.0 / 14.0, accuracy: 0.001)
    }
}
