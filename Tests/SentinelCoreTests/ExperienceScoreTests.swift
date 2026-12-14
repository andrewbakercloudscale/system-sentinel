import XCTest
@testable import SentinelCore

/// Must match the fleet console's formula in metrics/lambda/api/api.py.
final class ExperienceScoreTests: XCTestCase {
    let device = FleetReport.Device(model: "Mac15,6", chip: "Apple M3 Pro", memoryGB: 18, diskGB: 512, macOS: "15.2", app: "1.0.15", uptimeHours: 30)
    let t0 = Date(timeIntervalSince1970: 1_797_156_000)

    func report(awake: Double = 2) -> FleetReport {
        FleetReport(device: device, from: t0, to: t0.addingTimeInterval(120), awakeMinutes: awake)
    }

    func memory(critical: Double, swapIn: Double) -> FleetReport.Memory {
        let s = FleetStat(avg: 50, p95: 50, max: 50)
        return .init(usedPercent: s, warningMinutes: 0, criticalMinutes: critical, swapUsedMB: s, swapInMB: swapIn, swapOutMB: 0, compressedMB: 0)
    }

    func minute(_ m: Int, link: String = "wifi", rssi: Int? = nil, down: Double? = nil, routerMs: Double? = nil, routerLoss: Double? = nil,
                internetMs: Double? = nil, internetLoss: Double? = nil, dnsMs: Double? = nil, dnsFailed: Bool? = nil) -> FleetReport.NetMinute {
        .init(m: m, link: link, rssi: rssi, downMbps: down, routerMs: routerMs, routerLoss: routerLoss,
              internetMs: internetMs, internetLoss: internetLoss, dnsMs: dnsMs, dnsFailed: dnsFailed)
    }

    func testEmptyReportScoresFull() {
        let s = ExperienceScore(report())
        XCTAssertEqual(s.overall, 100)
        XCTAssertEqual(s.memory, 100)
        XCTAssertEqual(s.processor, 100)
        XCTAssertEqual(s.network, 100)
        XCTAssertNil(s.storage)
    }

    func testMemory() {
        var r = report()
        r.memory = memory(critical: 0.5, swapIn: 150)   // 40*0.5/2 + 10 = 20
        var s = ExperienceScore(r)
        XCTAssertEqual(s.mem, 20, accuracy: 1e-9)
        XCTAssertEqual(s.memory, 50, accuracy: 1e-9)
        XCTAssertEqual(s.overall, 80, accuracy: 1e-9)
        // Awake time floors at half a minute; the part caps at 40.
        r.awakeMinutes = 0.1
        r.memory = memory(critical: 0.1, swapIn: 0)    // 40*0.1/0.5 = 8, not 40
        XCTAssertEqual(ExperienceScore(r).mem, 8, accuracy: 1e-9)
        r.memory = memory(critical: 2, swapIn: 3000)
        s = ExperienceScore(r)
        XCTAssertEqual(s.mem, 40)
        XCTAssertEqual(s.memory, 0)
    }

    func testProcessorThresholdAndCaps() {
        var r = report()
        r.cpu = FleetStat(avg: 60, p95: 85, max: 90)
        XCTAssertEqual(ExperienceScore(r).cpu, 0)
        r.cpu = FleetStat(avg: 60, p95: 95, max: 99)
        XCTAssertEqual(ExperienceScore(r).cpu, 15, accuracy: 1e-9)
        r.cpu = FleetStat(avg: 90, p95: 100, max: 100)
        XCTAssertEqual(ExperienceScore(r).cpu, 20)          // (100-85)*1.5 = 22.5, capped
        r.power = .init(onBatteryMinutes: 0, watts: nil, lowPowerMode: false, hotMinutes: 1)
        var s = ExperienceScore(r)
        XCTAssertEqual(s.heat, 5)
        XCTAssertEqual(s.processor, 100 - 100 * 25 / 30, accuracy: 1e-9)
        r.power?.hotMinutes = 2
        s = ExperienceScore(r)
        XCTAssertEqual(s.heat, 10)
        XCTAssertEqual(s.processor, 0)
        XCTAssertEqual(s.overall, 70)
    }

    func testWiFiAveragesWiFiMinutesOnly() {
        var r = report()
        r.network = [minute(0, rssi: -80), minute(1, link: "ethernet", rssi: -40)]
        XCTAssertEqual(ExperienceScore(r).wifi, 15, accuracy: 1e-9)
        r.network = [minute(0, rssi: -70)]
        XCTAssertEqual(ExperienceScore(r).wifi, 0)
        r.network = [minute(0, rssi: -95)]
        XCTAssertEqual(ExperienceScore(r).wifi, 20)          // 37.5, capped
    }

    func testRouterInternetAndDNS() {
        var r = report()
        r.network = [minute(0, down: 10, routerMs: 30, routerLoss: 1, internetMs: 200, internetLoss: 0, dnsMs: 140, dnsFailed: false),
                     minute(1, down: 10, routerMs: nil, internetMs: nil, dnsFailed: true)]
        let s = ExperienceScore(r)
        XCTAssertEqual(s.lan, 10, accuracy: 1e-9)            // (30-15)/3 + 1*5
        XCTAssertEqual(s.net, 15, accuracy: 1e-9)            // (200-30-80)/6
        XCTAssertEqual(s.dns, 9.5, accuracy: 1e-9)           // 1*7.5 + (140-100)/20
        XCTAssertEqual(s.network, 100 - 100 * 34.5 / 35, accuracy: 1e-9)
        XCTAssertEqual(s.overall, 65.5, accuracy: 1e-9)
    }

    func testNetworkCapsAndSlowDownload() {
        var r = report()
        r.network = [minute(0, down: 1, routerMs: 200, routerLoss: 50, internetMs: 2000, internetLoss: 50, dnsFailed: true),
                     minute(1, down: 1.5, dnsFailed: true)]
        let s = ExperienceScore(r)
        XCTAssertEqual(s.lan, 25)
        XCTAssertEqual(s.net, 35)
        XCTAssertEqual(s.dns, 15)
        XCTAssertEqual(s.network, 0)
        XCTAssertEqual(s.overall, 25)
        // Under 2 Mbit/s on average costs 8; no speed reading costs nothing.
        r.network = [minute(0, down: 1.9)]
        XCTAssertEqual(ExperienceScore(r).net, 8)
        r.network = [minute(0, down: 2)]
        XCTAssertEqual(ExperienceScore(r).net, 0)
        r.network = [minute(0)]
        XCTAssertEqual(ExperienceScore(r).net, 0)
    }

    func testOverallNeverBelowZero() {
        XCTAssertEqual(ExperienceScore(mem: 40, cpu: 20, heat: 10, wifi: 20, lan: 25, net: 35, dns: 15).overall, 0)
    }

    func testStorage() {
        func score(free: Double, days: Double? = nil) -> Double? {
            var r = report()
            r.storage = .init(totalGB: 100, freeGB: free, growthGBPerDay: nil, daysUntilFull: days, scan: nil)
            return ExperienceScore(r).storage
        }
        XCTAssertEqual(score(free: 1), 0)
        XCTAssertEqual(score(free: 2), 0)
        XCTAssertEqual(score(free: 11)!, 50, accuracy: 1e-9)
        XCTAssertEqual(score(free: 20), 100)
        XCTAssertEqual(score(free: 60), 100)
        XCTAssertEqual(score(free: 60, days: 29), 50)
        XCTAssertEqual(score(free: 60, days: 30), 100)
        XCTAssertEqual(score(free: 5, days: 10)!, 100.0 / 6, accuracy: 1e-9)   // already under the cap
        var r = report()
        r.storage = .init(totalGB: 0, freeGB: 0, growthGBPerDay: nil, daysUntilFull: nil, scan: nil)
        XCTAssertNil(ExperienceScore(r).storage)
    }

    func testBands() {
        XCTAssertEqual(ExperienceScore.band(85), .good)
        XCTAssertEqual(ExperienceScore.band(84.9), .warn)
        XCTAssertEqual(ExperienceScore.band(70), .warn)
        XCTAssertEqual(ExperienceScore.band(69.9), .bad)
    }
}
