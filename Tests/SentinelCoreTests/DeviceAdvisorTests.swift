import XCTest
@testable import SentinelCore

final class DeviceAdvisorTests: XCTestCase {
    let g: UInt64 = 1 << 30

    func w(busy: Double, need: UInt64, peak: UInt64, pressure: Double = 0, used: UInt64 = 300, growth: Double? = nil,
           profiles: [DeviceAdvisor.Profile] = [], gpu: Double? = nil, days: Double = 20, ram: UInt64 = 32) -> DeviceAdvisor.Workload {
        DeviceAdvisor.Workload(days: days, cores: 10, memory: ram * g, disk: 1024 * g, diskUsed: used * g,
                               diskGrowthPerDay: growth, cpuTypical: busy / 3, cpuBusy: busy, cpuPeak: busy * 1.5,
                               memoryNeed: need * g, memoryPeak: peak * g, pressureShare: pressure,
                               gpuTypical: gpu.map { $0 / 3 }, gpuBusy: gpu, gpuPeak: gpu, gpuHours: 100,
                               profiles: profiles.map { .init(profile: $0, share: 1 / Double(profiles.count), apps: []) })
    }

    func testLightUserGetsAnAirOnBudgetAndAProAsGold() throws {
        let a = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 1, need: 10, peak: 14)))
        XCTAssertEqual(a.budget.model.name, "MacBook Air 13-inch")
        XCTAssertEqual(a.budget.memoryGB, 16)
        XCTAssertEqual(a.budget.price, 1099)
        XCTAssertEqual(a.gold.model.rung, 1)
        XCTAssertEqual(a.gold.memoryGB, 24)
        XCTAssertEqual(a.verdict.memory, .good)
    }

    /// The case that was over-specced: 32 GB nearly full, rarely low, 4 cores in a busy hour.
    func testThirtyTwoGBThatIsEnoughStaysThirtyTwo() throws {
        let a = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 3.7, need: 30, peak: 31, pressure: 0.04)))
        XCTAssertEqual(a.budget.model.name, "MacBook Air 13-inch")
        XCTAssertEqual(a.budget.memoryGB, 32)
        XCTAssertEqual(a.gold.model.chip, "M5 Pro")
        XCTAssertEqual(a.gold.memoryGB, 48)
        XCTAssertEqual(a.verdict.memory, .good)
    }

    func testShortOfMemoryStepsUp() throws {
        let a = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 2, need: 31, peak: 32, pressure: 0.2)))
        XCTAssertEqual(a.budget.model.chip, "M5 Pro")
        XCTAssertEqual(a.budget.memoryGB, 48)
        XCTAssertEqual(a.verdict.memory, .short)
        XCTAssertEqual(a.gold.memoryGB, 64)
    }

    func testVideoWantsFansAndGoldGoesMax() throws {
        let a = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 2, need: 12, peak: 16, profiles: [.video])))
        XCTAssertEqual(a.budget.model.rung, 1)
        XCTAssertEqual(a.gold.model.chip, "M5 Max")
    }

    func testLargeScreenPicksFifteenAndSixteenInch() throws {
        let a = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 1, need: 10, peak: 12), large: true))
        XCTAssertEqual(a.budget.model.name, "MacBook Air 15-inch")
        XCTAssertEqual(a.gold.model.name, "MacBook Pro 16-inch")
    }

    func testShortDiskHistoryAndClutterDoNotInflateTheSSD() throws {
        // 6 days of history at 2.2 GB a day, 432 GB used, 100 GB of it clearable: 512 GB still holds it all.
        var x = w(busy: 1, need: 10, peak: 12, used: 432, growth: 2.2 * Double(g))
        x.diskDays = 6
        x.diskClutter = 100 * g
        let a = try XCTUnwrap(DeviceAdvisor.advise(x))
        XCTAssertEqual(a.budget.storageGB, 512)
        XCTAssertTrue(a.budget.reasons.last?.contains("100 GB of it caches and old files you can clear") ?? false)
        XCTAssertTrue(a.budget.model.name.hasPrefix("MacBook Air"), "the disk never moves the chip")
    }

    func testDiskGrowthSizesTheSSD() throws {
        let a = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 1, need: 10, peak: 12, used: 600, growth: 2 * Double(g))))
        XCTAssertGreaterThanOrEqual(a.budget.storageGB, 2048)
        XCTAssertNotEqual(a.verdict.disk, .good)
    }

    func testTooLittleHistoryGivesNoAdvice() {
        XCTAssertNil(DeviceAdvisor.advise(w(busy: 1, need: 10, peak: 12, days: 1)))
    }

    func testLightWorkInEightGBGetsTheNeoAndGoldIsAnAir() throws {
        let a = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 1, need: 6, peak: 7, used: 150, ram: 8)))
        XCTAssertEqual(a.budget.model.name, "MacBook Neo")
        XCTAssertEqual(a.budget.price, 599)
        XCTAssertEqual(a.gold.model.name, "MacBook Air 13-inch")
        XCTAssertEqual(a.gold.memoryGB, 24)
    }

    func testEightGBNeoThatRunsShortGetsAnAir() throws {
        let a = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 1.5, need: 7, peak: 8, pressure: 0.3, used: 200, ram: 8)))
        XCTAssertEqual(a.budget.model.name, "MacBook Air 13-inch")
        XCTAssertEqual(a.budget.memoryGB, 16)
        XCTAssertEqual(a.verdict.memory, .short)
    }

    func testLightWorkOnABiggerMacGetsTheNeoWithAnHonestMemoryNote() throws {
        // Email, Office and a browser on a 16 GB Air: 5 GB in busy minutes, 1.2 cores.
        let a = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 1.2, need: 5, peak: 9, used: 180, ram: 16)))
        XCTAssertEqual(a.budget.model.name, "MacBook Neo")
        XCTAssertEqual(a.budget.memoryGB, 8)
        XCTAssertEqual(a.budget.storageGB, 256)
        XCTAssertTrue(a.budget.reasons[0].hasPrefix("MacBook Neo: plenty for this work"))
        XCTAssertTrue(a.budget.reasons[0].contains("$500 less than the Air"))
        XCTAssertTrue(a.budget.reasons[1].contains("never be upgraded"))
        XCTAssertEqual(a.gold.model.name, "MacBook Air 13-inch")
    }

    func testNeoNeedsRoomInEightGB() throws {
        // 7 GB of busy minutes on a 16 GB Mac would fill the Neo: the Air.
        let a = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 1, need: 7, peak: 9, used: 180, ram: 16)))
        XCTAssertEqual(a.budget.model.name, "MacBook Air 13-inch")
        // An 8 GB Mac that ran low 4% of the time: not short, but too tight to buy the same 8 GB again.
        let b = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 1, need: 7, peak: 8, pressure: 0.04, used: 180, ram: 8)))
        XCTAssertEqual(b.budget.model.name, "MacBook Air 13-inch")
    }

    func testBusyOrBigWorkNeverGetsTheNeo() throws {
        // Busy hours keep 4 cores working: more than the Neo's two fast cores.
        XCTAssertNotEqual(try XCTUnwrap(DeviceAdvisor.advise(w(busy: 4, need: 5, peak: 7, used: 180, ram: 16))).budget.model.name, "MacBook Neo")
        // Graphics a fifth busy.
        XCTAssertNotEqual(try XCTUnwrap(DeviceAdvisor.advise(w(busy: 1, need: 5, peak: 7, used: 180, gpu: 20, ram: 16))).budget.model.name, "MacBook Neo")
        // 600 GB on disk: past the Neo's 512 GB.
        XCTAssertNotEqual(try XCTUnwrap(DeviceAdvisor.advise(w(busy: 1, need: 5, peak: 7, used: 600, ram: 16))).budget.model.name, "MacBook Neo")
        // Video work that runs flat out.
        XCTAssertNotEqual(try XCTUnwrap(DeviceAdvisor.advise(w(busy: 1, need: 5, peak: 7, used: 180, profiles: [.video], ram: 16))).budget.model.name, "MacBook Neo")
        // A large screen: the Neo is 13-inch only.
        XCTAssertEqual(try XCTUnwrap(DeviceAdvisor.advise(w(busy: 1, need: 5, peak: 7, used: 180, ram: 16), large: true)).budget.model.name, "MacBook Air 15-inch")
    }

    func testBusyGraphicsChipWantsTheProChipAndGoldGoesMax() throws {
        let a = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 2, need: 12, peak: 16, gpu: 75)))
        XCTAssertEqual(a.budget.model.chip, "M5 Pro")
        XCTAssertEqual(a.gold.model.chip, "M5 Max")
        XCTAssertEqual(a.verdict.gpu, .short)
    }

    func testAThirdBusyGraphicsChipStaysOnTheAir() throws {
        // An Air at 27% graphics in a busy hour feels fine: no Pro for that.
        let a = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 2, need: 12, peak: 16, gpu: 27)))
        XCTAssertTrue(a.budget.model.name.hasPrefix("MacBook Air"))
        let b = try XCTUnwrap(DeviceAdvisor.advise(w(busy: 2, need: 12, peak: 16, gpu: 55)))
        XCTAssertTrue(b.budget.model.name.hasPrefix("MacBook Pro"))
        XCTAssertEqual(b.budget.model.chip, "M5", "fans, not the Pro chip, at half busy")
    }

    func testProfilesMatchWholeWordsAndRankByShare() {
        let p = DeviceAdvisor.profiles(in: [("Xcode", 0.3), ("Google Chrome", 0.2), ("Cursor", 0.1), ("Mongo", 0.3),
                                            ("Wireshark", 0.05), ("Microsoft Teams", 0.01), ("WindowServer", 0.2)])
        XCTAssertEqual(p.first?.profile, .software)
        XCTAssertEqual(p.first?.apps, ["Xcode", "Cursor"])
        XCTAssertEqual(p.map(\.profile), [.software, .browser, .cyber])   // Teams under 3% of matched work
        XCTAssertEqual(p.first?.share ?? 0, 0.4 / 0.66, accuracy: 0.001)
        XCTAssertNil(DeviceAdvisor.profile(of: "Xcodebuild helper"))
        XCTAssertEqual(DeviceAdvisor.profile(of: "python3 train.py"), .data)
    }
}
