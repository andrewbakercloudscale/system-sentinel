import XCTest
@testable import SentinelCore

final class FleetMetricsTests: XCTestCase {
    let device = FleetReport.Device(model: "Mac15,6", chip: "Apple M3 Pro", memoryGB: 18, diskGB: 512, macOS: "15.2", app: "1.0.15", uptimeHours: 30)
    // 2026-12-13 10:00:00 UTC
    let t0 = Date(timeIntervalSince1970: 1_797_156_000)

    func testWindowsAlignToTenMinutes() {
        XCTAssertEqual(Fleet.windowStart(t0.addingTimeInterval(599)), t0)
        XCTAssertEqual(Fleet.windowStart(t0.addingTimeInterval(600)), t0.addingTimeInterval(600))
    }

    func testStats() {
        let s = FleetStat.of((1...100).map(Double.init))!
        XCTAssertEqual(s.avg, 50.5)
        XCTAssertEqual(s.p95, 95)
        XCTAssertEqual(s.max, 100)
        XCTAssertNil(FleetStat.of([]))
    }

    func testOwnProjectsAreNotNamed() {
        let home = "/Users/sam"
        XCTAssertEqual(Fleet.label(name: "Slack", path: "/Applications/Slack.app/Contents/MacOS/Slack", home: home), "Slack")
        XCTAssertEqual(Fleet.label(name: "node", path: "/Users/sam/.nvm/versions/node/v22/bin/node", home: home), "node")
        XCTAssertEqual(Fleet.label(name: "Zoom", path: "/Users/sam/Applications/zoom.us.app/Contents/MacOS/zoom.us", home: home), "Zoom")
        XCTAssertEqual(Fleet.label(name: "helper", path: "/Users/sam/Library/Application Support/Foo/helper", home: home), "helper")
        XCTAssertEqual(Fleet.label(name: "acme-payroll-v2", path: "/Users/sam/code/acme-payroll-v2/target/acme-payroll-v2", home: home), Fleet.ownProgram)
        XCTAssertEqual(Fleet.label(name: "kernel_task", path: "kernel_task", home: home), "kernel_task")
    }

    func testCrashHeaders() {
        let crash = #"{"app_name":"Teams","app_version":"24.1","bug_type":"309","bundleID":"com.microsoft.teams2","name":"Teams"}"# + "\n{"
        XCTAssertEqual(Fleet.crash(header: crash, fileName: "Teams-2026-12-13-101500.ips")?.name, "Teams")
        XCTAssertEqual(Fleet.crash(header: crash, fileName: "Teams-2026-12-13-101500.ips")?.version, "24.1")
        let hang = #"{"app_name":"Teams","bug_type":"288"}"#
        XCTAssertNil(Fleet.crash(header: hang, fileName: "Teams-2026-12-13-101500.ips"))
        XCTAssertNil(Fleet.crash(header: "", fileName: "Autoupdate_2026-12-11-210254_X.diag"))
        XCTAssertNotNil(Fleet.crash(header: "{}", fileName: "JetsamEvent-2026-12-12-005242.ips"))
    }

    func testOneWindowReport() {
        let c = FleetCollector(home: "/Users/sam")
        let mem = { (used: UInt64, swapIns: UInt64, p: MemoryStatus.Pressure) -> MemoryStatus in
            var m = MemoryStatus(pressure: p, total: 16 << 30, used: used, compressed: 1 << 30, swapUsed: 2 << 30, swapTotal: 3 << 30)
            m.swapIns = swapIns
            return m
        }
        for i in 0..<60 {
            let at = t0.addingTimeInterval(Double(i) * 10)
            c.observe(FleetCollector.Tick(
                at: at, cpu: i < 30 ? 20 : 40, memory: mem(i < 30 ? 8 << 30 : 12 << 30, UInt64(i) << 20, i >= 54 ? .warning : .normal),
                gpu: 5, battery: BatteryStatus(onBattery: true, percent: 80 - i / 10, watts: 10, cycleCount: 200, maxCapacity: 4000, designCapacity: 5000),
                thermal: 0, chipC: 60 + Double(i % 7),
                processes: [
                    .init(pid: 1, key: "/Applications/Slack.app", name: "Slack", path: "/Applications/Slack.app/Contents/MacOS/Slack", version: "4.41", cpu: 50, memory: 500 << 20, pageins: UInt64(i) * 100),
                    .init(pid: 2, key: "/Applications/Slack.app", name: "Slack", path: "/Applications/Slack.app/Contents/Frameworks/Slack Helper", cpu: 10, memory: 300 << 20),
                    .init(pid: 3, key: "/Users/sam/code/secret/run", name: "secret-tool", path: "/Users/sam/code/secret/run", cpu: 100, memory: 50 << 20),
                ]))
            c.observe(link: .init(at: at, link: "wifi", vpn: "Zscaler", wifi: WiFiInfo(ssid: "Home-1234", rssi: -60, noise: -90, txRate: 400, band: 5),
                                  down: 1_000_000, up: 125_000))
        }
        c.observe(test: LinkHealth(routerMs: 3, routerLoss: 0, internetMs: 40, internetLoss: 0, dnsMs: 12, at: t0.addingTimeInterval(125)))

        XCTAssertNil(c.seal(now: t0.addingTimeInterval(599), device: device, storage: nil, crashes: []))
        let r = c.seal(now: t0.addingTimeInterval(600), device: device, storage: nil, crashes: [.init(name: "Teams", version: "24.1", count: 2)])!
        XCTAssertEqual(r.from, t0)
        XCTAssertEqual(r.awakeMinutes, 9.83)
        XCTAssertEqual(r.cpu?.avg, 30)
        XCTAssertEqual(r.cpu?.max, 40)
        XCTAssertEqual(r.memory?.usedPercent.max, 75)
        XCTAssertEqual(r.memory?.swapInMB, 59)
        XCTAssertEqual(r.memory?.warningMinutes, 1)
        XCTAssertEqual(r.power?.onBatteryMinutes, 9.83)
        XCTAssertEqual(r.power?.batteryStart, 80)
        XCTAssertEqual(r.power?.batteryEnd, 75)
        XCTAssertEqual(r.power?.batteryHealth, 80)
        XCTAssertEqual(r.power?.chipMaxC, 66)

        // Per minute: ten minutes, the test in minute 2, 8 Mbit/s down, and never the Wi-Fi name.
        XCTAssertEqual(r.network.map(\.m), Array(0..<10))
        XCTAssertEqual(r.network[2].internetMs, 40)
        XCTAssertNil(r.network[3].internetMs)
        XCTAssertEqual(r.network[0].downMbps, 8)
        XCTAssertEqual(r.network[0].vpn, "Zscaler")
        let json = String(decoding: try! JSONEncoder().encode(r), as: UTF8.self)
        XCTAssertFalse(json.contains("Home-1234"))
        XCTAssertFalse(json.contains("secret"))

        let slack = r.apps.first { $0.name == "Slack" }!
        XCTAssertEqual(slack.processes, 2)
        XCTAssertEqual(slack.memoryMaxMB, 800)
        XCTAssertEqual(slack.version, "4.41")
        XCTAssertEqual(slack.cpuMax, 60)
        XCTAssertEqual(slack.pageInMB, (Double(5900 * Fleet.pageSize) / 1_048_576).rounded())
        XCTAssertNotNil(r.apps.first { $0.name == Fleet.ownProgram })
        XCTAssertEqual(r.crashes.first?.count, 2)

        // The next window starts empty.
        XCTAssertNil(c.draft(device: device, storage: nil, crashes: []))
    }

    func testSleepDoesNotCountAsAwake() {
        let c = FleetCollector()
        c.observe(.init(at: t0, cpu: 10))
        c.observe(.init(at: t0.addingTimeInterval(500), cpu: 10))
        XCTAssertEqual(c.draft(device: device, storage: nil, crashes: [])?.awakeMinutes, 1)
    }

    func testNothingSeenGivesNoReport() {
        let c = FleetCollector()
        c.observe(.init(at: t0, cpu: 10))
        XCTAssertNil(c.seal(now: t0.addingTimeInterval(700), device: device, storage: nil, crashes: []))
    }

    func testCompressedReportIsSmall() throws {
        let c = FleetCollector()
        for i in 0..<120 {
            let at = t0.addingTimeInterval(Double(i) * 5)
            c.observe(.init(at: at, cpu: Double(i % 50), gpu: 3, processes: (0..<300).map {
                .init(pid: Int32($0), key: "/Applications/App\($0).app", name: "App \($0)", path: "/Applications/App\($0).app/x",
                      version: "1.\($0)", cpu: Double(($0 * 7 + i) % 40), memory: UInt64($0) << 22, pageins: UInt64(i * $0))
            }))
            c.observe(link: .init(at: at, link: "wifi", wifi: WiFiInfo(rssi: -55, noise: -92, txRate: 600, band: 5), down: 3e5, up: 4e4))
        }
        let r = c.draft(device: device, storage: nil, crashes: [])!
        XCTAssertLessThanOrEqual(r.apps.count, 2 * Fleet.appsPerList + 10)
        let data = try FleetReport.encoder.encode(r)
        let gz = try AWSDeviceAuth.gzip(data)
        XCTAssertLessThan(gz.count, 15_000)
    }
}
