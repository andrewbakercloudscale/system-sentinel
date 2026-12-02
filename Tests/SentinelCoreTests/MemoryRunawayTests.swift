import XCTest
@testable import SentinelCore

final class MemoryRunawayTests: XCTestCase {
    private let gb = 1 << 20
    private func s(_ kb: Int, pid: Int32 = 7, path: String = "/usr/bin/python3") -> ProcessSample {
        ProcessSample(pid: pid, uid: 501, cpu: 50, path: path, rssKB: kb)
    }

    func testFastGrowthAlertsOnceAnHour() {
        var w = MemoryRunaway()
        let t0 = Date(timeIntervalSince1970: 0)
        XCTAssertTrue(w.check([s(gb / 2)], at: t0, growKB: 2 * gb).isEmpty)
        XCTAssertTrue(w.check([s(gb * 2)], at: t0 + 60, growKB: 2 * gb).isEmpty, "grew 1.5 GB: under the limit")
        let a = w.check([s(gb * 3)], at: t0 + 120, growKB: 2 * gb)
        XCTAssertEqual(a.count, 1)
        XCTAssertEqual(a.first?.grewKB, gb * 3 - gb / 2)
        XCTAssertEqual(a.first?.seconds, 120)
        XCTAssertTrue(w.check([s(gb * 5)], at: t0 + 180, growKB: 2 * gb).isEmpty, "quiet for an hour")
    }

    func testSlowGrowthOverHoursDoesNot() {
        var w = MemoryRunaway()
        let t0 = Date(timeIntervalSince1970: 0)
        for i in 0..<100 {   // 3 GB to 5 GB over 500 minutes
            XCTAssertTrue(w.check([s(3 * gb + i * gb / 50)], at: t0 + Double(i) * 300, growKB: 2 * gb).isEmpty)
        }
    }

    func testAPidReusedByAnotherProgramStartsAfresh() {
        var w = MemoryRunaway()
        let t0 = Date(timeIntervalSince1970: 0)
        _ = w.check([s(100)], at: t0, growKB: 2 * gb)
        XCTAssertTrue(w.check([s(3 * gb, path: "/usr/bin/other")], at: t0 + 60, growKB: 2 * gb).isEmpty)
    }
}
