import XCTest
@testable import SentinelCore

final class CleanupManagedDefaultsTests: XCTestCase {
    func testNothingSetIsNil() {
        XCTAssertNil(CleanupSettings.managedDefaults(categories: nil, ages: nil, schedule: nil, lowSpacePercent: nil, emptyTrash: nil, trashKeepDays: nil))
    }

    func testValidValuesApplied() throws {
        let c = CleanupCategory.developer
        let day = try XCTUnwrap(c.dayChoices.last)
        let s = try XCTUnwrap(CleanupSettings.managedDefaults(categories: ["temporary", "developer"], ages: ["developer": day],
                                                              schedule: "Daily", lowSpacePercent: 15, emptyTrash: true, trashKeepDays: 30))
        XCTAssertEqual(s.enabled, [.temporary, .developer])
        XCTAssertEqual(s.days(c), day)
        XCTAssertEqual(s.schedule, .daily)
        XCTAssertEqual(s.lowSpacePercent, 15)
        XCTAssertTrue(s.emptyTrash)
        XCTAssertEqual(s.trashKeepDays, 30)
    }

    func testInvalidValuesDropped() throws {
        let s = try XCTUnwrap(CleanupSettings.managedDefaults(categories: ["nope", "logs"], ages: ["logs": 3, "nope": 7],
                                                              schedule: "hourly", lowSpacePercent: 42, emptyTrash: nil, trashKeepDays: 1))
        let d = CleanupSettings()
        XCTAssertEqual(s.enabled, [.logs])
        XCTAssertEqual(s.days(.logs), CleanupCategory.logs.defaultDays)
        XCTAssertEqual(s.schedule, d.schedule)
        XCTAssertEqual(s.lowSpacePercent, d.lowSpacePercent)
        XCTAssertFalse(s.emptyTrash)
        XCTAssertEqual(s.trashKeepDays, d.trashKeepDays)
    }
}
