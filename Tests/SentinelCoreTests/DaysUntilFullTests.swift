import XCTest
@testable import SentinelCore

final class DaysUntilFullTests: XCTestCase {
    func testTrashCountsAsFree() {
        let g: UInt64 = 1 << 30
        XCTAssertEqual(StorageAnalysis.daysUntilFull(free: 10 * g, perDay: Double(g)) ?? 0, 10, accuracy: 0.001)
        XCTAssertEqual(StorageAnalysis.daysUntilFull(free: 10 * g, trash: 5 * g, perDay: Double(g)) ?? 0, 15, accuracy: 0.001)
        XCTAssertNil(StorageAnalysis.daysUntilFull(free: 10 * g, trash: 5 * g, perDay: -Double(g)))
    }
}
