import XCTest
@testable import SentinelCore

final class FleetPolicyTests: XCTestCase {
    let device = FleetReport.Device(id: "C02XK1ABJG5H", model: "Mac15,6", chip: "Apple M3 Pro", memoryGB: 18, diskGB: 512, macOS: "15.2", app: "1.0.15", uptimeHours: 30)
    let t0 = Date(timeIntervalSince1970: 1_797_156_000)

    func testAnonymousIDIsStableAndFitsTheServersFormat() throws {
        let a = FleetPolicy.anonymousID(serial: "C02XK1ABJG5H", salt: nil)
        XCTAssertEqual(a, FleetPolicy.anonymousID(serial: "C02XK1ABJG5H", salt: nil))
        XCTAssertEqual(a, FleetPolicy.anonymousID(serial: "c02xk1abjg5h", salt: ""))  // case and empty salt
        XCTAssertNotNil(a.range(of: #"^ANON[0-9A-F]{16}$"#, options: .regularExpression))
        // The merge job and the console accept 6-20 capital letters and digits.
        XCTAssertNotNil(a.range(of: #"^[A-Z0-9]{6,20}$"#, options: .regularExpression))
        XCTAssertFalse(a.contains("C02XK1ABJG5H"))
        XCTAssertNotEqual(a, FleetPolicy.anonymousID(serial: "C02XK1ABJG5J", salt: nil))
    }

    func testSaltChangesTheID() {
        let none = FleetPolicy.anonymousID(serial: "C02XK1ABJG5H", salt: nil)
        let org = FleetPolicy.anonymousID(serial: "C02XK1ABJG5H", salt: "acme-2026")
        XCTAssertNotEqual(none, org)
        XCTAssertNotEqual(org, FleetPolicy.anonymousID(serial: "C02XK1ABJG5H", salt: "acme-2027"))
        XCTAssertEqual(org, FleetPolicy.anonymousID(serial: "C02XK1ABJG5H", salt: "acme-2026"))
    }

    func testDeviceIDIsTheSerialUnlessAnonymous() {
        var p = FleetPolicy()
        XCTAssertEqual(p.deviceID(serial: "C02XK1ABJG5H"), "C02XK1ABJG5H")
        p.anonymous = true
        p.salt = "acme"
        XCTAssertEqual(p.deviceID(serial: "C02XK1ABJG5H"), FleetPolicy.anonymousID(serial: "C02XK1ABJG5H", salt: "acme"))
    }

    private func full() -> FleetReport {
        var r = FleetReport(device: device, from: t0, to: t0.addingTimeInterval(120), awakeMinutes: 2)
        r.apps = [.init(name: "Safari", version: "18", cpuAvg: 5, cpuMax: 9, memoryMaxMB: 900, pageInMB: 0, gpuAvg: nil, processes: 3)]
        r.crashes = [.init(name: "Xcode", version: "16", count: 1)]
        r.network = [.init(m: 0, link: "wifi", vpn: "Zscaler")]
        r.storage = .init(totalGB: 512, freeGB: 100, growthGBPerDay: 1, daysUntilFull: 100,
                          scan: .init(at: t0, fullDiskAccess: true, folders: ["downloads": 3], recoverable: [:], localSnapshots: 0))
        return r
    }

    func testDefaultKeepsEverything() {
        XCTAssertEqual(FleetPolicy().apply(full()), full())
    }

    func testSectionsTurnedOffAreLeftOut() {
        var p = FleetPolicy()
        p.apps = false
        p.network = false
        let r = p.apply(full())
        XCTAssertTrue(r.apps.isEmpty)
        XCTAssertTrue(r.network.isEmpty)
        XCTAssertEqual(r.crashes.count, 1)
        XCTAssertNotNil(r.storage?.scan)
        p.crashes = false
        p.storageScan = false
        let r2 = p.apply(r)
        XCTAssertTrue(r2.crashes.isEmpty)
        XCTAssertNil(r2.storage?.scan)
        XCTAssertEqual(r2.storage?.freeGB, 100)  // free space stays
        XCTAssertEqual(p.apply(r2), r2)  // twice is the same
        let json = String(decoding: try! FleetReport.encoder.encode(r2), as: UTF8.self)
        XCTAssertFalse(json.contains("Safari") || json.contains("Zscaler") || json.contains("Xcode") || json.contains("downloads"))
    }

    func testUploadIntervalBatches() {
        var p = FleetPolicy()
        XCTAssertEqual(p.uploadEvery, 0)  // default: each report as it is made
        XCTAssertEqual(p.queueLimit, 5040)  // 7 days of use
        p.uploadMinutes = 10
        let now = t0
        XCTAssertFalse(FleetSend.due(now: now, pending: 4, lastSent: now.addingTimeInterval(-480), metered: false, failures: 0, lastTry: nil, every: p.uploadEvery))
        XCTAssertTrue(FleetSend.due(now: now, pending: 5, lastSent: now.addingTimeInterval(-598), metered: false, failures: 0, lastTry: nil, every: p.uploadEvery))
        XCTAssertTrue(FleetSend.due(now: now, pending: 1, lastSent: nil, metered: false, failures: 0, lastTry: nil, every: p.uploadEvery))
        // A full batch goes anyway.
        XCTAssertTrue(FleetSend.due(now: now, pending: FleetSend.batch, lastSent: now.addingTimeInterval(-60), metered: false, failures: 0, lastTry: nil, every: 3600))
    }

    func testSupportCodeReadsOutAndBack() {
        let a = FleetPolicy.anonymousID(serial: "C02XK1ABJG5H", salt: "acme")
        let spoken = FleetPolicy.spoken(a)
        XCTAssertEqual(spoken.count, 24)
        XCTAssertTrue(spoken.hasPrefix("ANON "))
        XCTAssertEqual(spoken.split(separator: " ").count, 5)
        XCTAssertEqual(FleetPolicy.unspoken(spoken), a)
        XCTAssertEqual(FleetPolicy.unspoken(spoken.lowercased().replacingOccurrences(of: " ", with: "-")), a)
        XCTAssertEqual(FleetPolicy.spoken("C02XK1ABJG5H"), "C02XK1ABJG5H")  // a serial stays as it is
    }

    /// Bucket and region go into host names: nothing that could point the upload elsewhere passes.
    func testBucketAndRegionMustBeNamesNotHosts() {
        for ok in ["capitec-fleet-metrics", "a.b-c", "abc"] { XCTAssertTrue(FleetPolicy.isValidBucket(ok), ok) }
        for bad in ["evil.com/x", "a@b", "b#", "b:443", "Caps", "-lead", "trail-", "a..b", "ab", "", "x y"] {
            XCTAssertFalse(FleetPolicy.isValidBucket(bad), bad)
        }
        for ok in ["af-south-1", "us-gov-west-1", "eu-central-2"] { XCTAssertTrue(FleetPolicy.isValidRegion(ok), ok) }
        for bad in ["evil.com#", "af-south-1.evil.com", "af-south-1/", "AF-SOUTH-1", "", "local"] {
            XCTAssertFalse(FleetPolicy.isValidRegion(bad), bad)
        }
    }
}
