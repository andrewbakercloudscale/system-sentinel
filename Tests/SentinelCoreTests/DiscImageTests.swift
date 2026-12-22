import XCTest
@testable import SentinelCore

final class DiscImageTests: XCTestCase {
    func testDiscImagesSplitFromInstallers() {
        let g: UInt64 = 1 << 30
        var f = StorageAnalysis.Found()
        f.installers = [FoundItem(path: "/u/Downloads/Zoom.pkg", bytes: 2 * g), FoundItem(path: "/u/Downloads/App.dmg", bytes: g),
                        FoundItem(path: "/u/VMs/Windows11.ISO", bytes: 5 * g), FoundItem(path: "/u/pi/raspios.img", bytes: 2 * g)]
        XCTAssertEqual(StorageAnalysis.items(.installers, in: f, at: Date()).map(\.name), ["Zoom.pkg", "App.dmg"])
        XCTAssertEqual(StorageAnalysis.items(.discImages, in: f, at: Date()).map(\.name), ["Windows11.ISO", "raspios.img"])
        let ins = StorageAnalysis.insights(disk: DiskSpace(total: 500 * g, free: 200 * g, available: 200 * g), points: [], scans: [], found: f, at: Date())
        let pkg = ins.first { $0.id == "disk-installers" }, disc = ins.first { $0.id == "disk-discimages" }
        XCTAssertEqual(pkg?.fixes.first, .trashFound(.installers, count: 2))
        XCTAssertEqual(disc?.fixes.first, .archiveFound(.discImages, count: 2))
        XCTAssertFalse(disc?.fixes.contains { if case .trashFound = $0 { return true }; return false } ?? true)
    }
}
