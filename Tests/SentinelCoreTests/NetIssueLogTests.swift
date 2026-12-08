import XCTest
@testable import SentinelCore

final class NetIssueLogTests: XCTestCase {
    func testOpensUpdatesAndCloses() {
        let log = NetIssueLog(fileURL: nil)
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let dns = (key: "net-dns", title: "No DNS server answers", detail: "d", why: String?.none, steps: [String](), tone: 3)
        log.observe([dns], network: "Personal Hotspot", at: t)
        log.observe([dns], network: "Wi-Fi “Office”", at: t.addingTimeInterval(60))
        XCTAssertEqual(log.records.count, 1)
        XCTAssertEqual(log.records[0].network, "Personal Hotspot")
        XCTAssertEqual(log.records[0].otherNetworks, ["Wi-Fi “Office”"])
        XCTAssertTrue(log.records[0].ongoing)
        log.observe([], network: "Wi-Fi “Office”", at: t.addingTimeInterval(120))
        XCTAssertEqual(log.records[0].ended, t.addingTimeInterval(120))
        // It coming back is a new record.
        log.observe([dns], network: "Personal Hotspot", at: t.addingTimeInterval(300))
        XCTAssertEqual(log.records.count, 2)
        XCTAssertEqual(log.latest("net-dns")?.started, t.addingTimeInterval(300))
        // Older than the kept days is dropped.
        log.observe([], network: "x", at: t.addingTimeInterval(360))
        log.observe([], network: "x", at: t.addingTimeInterval(9 * 86_400))
        XCTAssertTrue(log.records.isEmpty)
    }
}
