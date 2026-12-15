import XCTest
@testable import SentinelCore

final class FleetMetricsTests: XCTestCase {
    let device = FleetReport.Device(model: "Mac15,6", chip: "Apple M3 Pro", memoryGB: 18, diskGB: 512, macOS: "15.2", app: "1.0.15", uptimeHours: 30)
    // 2026-12-13 10:00:00 UTC
    let t0 = Date(timeIntervalSince1970: 1_797_156_000)

    func testWindowsAlignToTwoMinutes() {
        XCTAssertEqual(Fleet.window, 120)
        XCTAssertEqual(Fleet.windowStart(t0.addingTimeInterval(119)), t0)
        XCTAssertEqual(Fleet.windowStart(t0.addingTimeInterval(120)), t0.addingTimeInterval(120))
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
            let at = t0.addingTimeInterval(Double(i) * 2)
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
        c.observe(test: LinkHealth(routerMs: 3, routerLoss: 0, internetMs: 40, internetLoss: 0, dnsMs: 12, at: t0.addingTimeInterval(65)))

        XCTAssertNil(c.seal(now: t0.addingTimeInterval(119), device: device, storage: nil, crashes: []))
        let r = c.seal(now: t0.addingTimeInterval(120), device: device, storage: nil, crashes: [.init(name: "Teams", version: "24.1", count: 2)])!
        XCTAssertEqual(r.from, t0)
        XCTAssertEqual(r.awakeMinutes, 1.97)
        XCTAssertEqual(r.cpu?.avg, 30)
        XCTAssertEqual(r.cpu?.max, 40)
        XCTAssertEqual(r.memory?.usedPercent.max, 75)
        XCTAssertEqual(r.memory?.swapInMB, 59)
        XCTAssertEqual(r.memory?.warningMinutes, 0.2)
        XCTAssertEqual(r.power?.onBatteryMinutes, 1.97)
        XCTAssertEqual(r.power?.batteryStart, 80)
        XCTAssertEqual(r.power?.batteryEnd, 75)
        XCTAssertEqual(r.power?.batteryHealth, 80)
        XCTAssertEqual(r.power?.chipMaxC, 66)

        // Per minute: two minutes, the test in minute 1, 8 Mbit/s down, and never the Wi-Fi name.
        XCTAssertEqual(r.network.map(\.m), [0, 1])
        XCTAssertEqual(r.network[1].internetMs, 40)
        XCTAssertNil(r.network[0].internetMs)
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

    func testAppNetworkTraffic() {
        let c = FleetCollector(home: "/Users/sam")
        for i in 0..<12 {
            let at = t0.addingTimeInterval(Double(i) * 10)
            c.observe(FleetCollector.Tick(at: at, cpu: 10, memory: nil, gpu: nil, battery: nil, thermal: 0, chipC: nil, processes: [
                .init(pid: 1, key: "/Applications/Slack.app", name: "Slack", path: "/Applications/Slack.app/Contents/MacOS/Slack", cpu: 0.2, memory: 50 << 20)]))
            c.observe(traffic: ["/Applications/Slack.app": ("Slack", "/Applications/Slack.app/Contents/MacOS/Slack", 1 << 20, 256 << 10),
                                // Not in any tick: still reported, by its own name.
                                "/Applications/OneDrive.app": ("OneDrive", "/Applications/OneDrive.app/Contents/MacOS/OneDrive", 0, 5 << 20),
                                // A program of the person's own: never named.
                                "/Users/sam/code/secret/run": ("secret-tool", "/Users/sam/code/secret/run", 2 << 20, 0)], at: at)
        }
        let r = c.seal(now: t0.addingTimeInterval(120), device: device, storage: nil, crashes: [])!
        let slack = r.apps.first { $0.name == "Slack" }!
        XCTAssertEqual(slack.netDownMB, 12)
        XCTAssertEqual(slack.netUpMB, 3)
        XCTAssertEqual(slack.netMB, 15)
        let drive = r.apps.first { $0.name == "OneDrive" }!
        XCTAssertNil(drive.netDownMB)
        XCTAssertEqual(drive.netUpMB, 60)
        XCTAssertEqual(r.apps.first { $0.name == Fleet.ownProgram }?.netDownMB, 24)
        let json = String(decoding: try! JSONEncoder().encode(r), as: UTF8.self)
        XCTAssertFalse(json.contains("secret"))
        XCTAssertFalse(json.contains("\"netMB\""))  // worked out, not sent
    }

    func testProcessStarts() {
        let c = FleetCollector(home: "/Users/sam")
        for i in 0..<12 {
            let at = t0.addingTimeInterval(Double(i) * 10)
            c.observe(FleetCollector.Tick(at: at, cpu: 30))
            c.observe(started: 400, by: ["SwiftUpdater": 3, "build.sh": 1, "zsh -c sleep 1; curl x": 1, "Spotlight, Photos and Siri indexing": 1],
                      detail: ["SwiftUpdater": "/usr/local/bin/SwiftUpdater", "build.sh": "~/code/secret/build.sh"],
                      kernel: i % 2 == 0 ? 10 : 20, at: at)
        }
        let r = c.seal(now: t0.addingTimeInterval(120), device: device, storage: nil, crashes: [])!
        let s = r.starts!
        XCTAssertEqual(s.count, 4800)
        XCTAssertEqual(s.kernelAvg, 15)
        XCTAssertEqual(s.top.first, .init(name: "SwiftUpdater", share: 0.5))
        // A script in the person's own folders is not named, and a shell command line never is.
        XCTAssertEqual(Set(s.top.map(\.name)), ["SwiftUpdater", Fleet.ownProgram, "Shell command", "Spotlight, Photos and Siri indexing"])
        var p = FleetPolicy(); p.apps = false
        XCTAssertEqual(p.apply(r).starts?.top, [])
        XCTAssertEqual(p.apply(r).starts?.count, 4800)
        // No process readings in a window: nothing to say.
        c.observe(FleetCollector.Tick(at: t0.addingTimeInterval(130), cpu: 5))
        XCTAssertNil(c.draft(device: device, storage: nil, crashes: [])?.starts)
    }

    func testSleepDoesNotCountAsAwake() {
        let c = FleetCollector()
        c.observe(.init(at: t0, cpu: 10))
        c.observe(.init(at: t0.addingTimeInterval(100), cpu: 10))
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
            let at = t0.addingTimeInterval(Double(i))
            c.observe(.init(at: at, cpu: Double(i % 50), gpu: 3, processes: (0..<300).map {
                .init(pid: Int32($0), key: "/Applications/App\($0).app", name: "App \($0)", path: "/Applications/App\($0).app/x",
                      version: "1.\($0)", cpu: Double(($0 * 7 + i) % 40), memory: UInt64($0) << 22, pageins: UInt64(i * $0))
            }))
            c.observe(link: .init(at: at, link: "wifi", wifi: WiFiInfo(rssi: -55, noise: -92, txRate: 600, band: 5), down: 3e5, up: 4e4))
        }
        let r = c.draft(device: device, storage: nil, crashes: [])!
        XCTAssertLessThanOrEqual(r.apps.count, 2 * Fleet.appsPerList + 2 * Fleet.appsPerSmallList)
        let data = try FleetReport.encoder.encode(r)
        let gz = try AWSDeviceAuth.gzip(data)
        // Every 2 minutes, so it must stay small even on a Mac running 300 apps.
        XCTAssertLessThan(gz.count, 3_000)
    }

    func testDiscardDropsThePartWindowAndTheGap() {
        let c = FleetCollector()
        c.observe(.init(at: t0, cpu: 90))
        c.observe(.init(at: t0.addingTimeInterval(30), cpu: 90))
        c.discard()
        XCTAssertNil(c.draft(device: device, storage: nil, crashes: []))
        // Back 10 minutes later: the time locked is not counted as in use.
        c.observe(.init(at: t0.addingTimeInterval(600), cpu: 10))
        c.observe(.init(at: t0.addingTimeInterval(610), cpu: 10))
        let r = c.draft(device: device, storage: nil, crashes: [])!
        XCTAssertEqual(r.from, t0.addingTimeInterval(600))
        XCTAssertEqual(r.awakeMinutes, 0.17)
        XCTAssertEqual(r.cpu?.max, 10)
    }

    func testQueueKeepsOrderAndLimit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fleet-queue-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let q = FleetQueue(dir: dir, limit: 3)
        for i in [3, 1, 2, 4] {
            try q.add(FleetReport(device: device, from: t0.addingTimeInterval(Double(i) * 120), to: t0.addingTimeInterval(Double(i + 1) * 120), awakeMinutes: 2))
        }
        XCTAssertEqual(q.count, 3)  // the oldest went
        let b = q.next(max: 2)
        XCTAssertEqual(b.reports.map(\.from), [t0.addingTimeInterval(240), t0.addingTimeInterval(360)])
        q.remove(b.files)
        XCTAssertEqual(q.next(max: 5).reports.map(\.from), [t0.addingTimeInterval(480)])
    }

    func testWhenToSend() {
        let now = t0
        XCTAssertFalse(FleetSend.due(now: now, pending: 0, lastSent: nil, metered: false, failures: 0, lastTry: nil))
        XCTAssertTrue(FleetSend.due(now: now, pending: 1, lastSent: now.addingTimeInterval(-120), metered: false, failures: 0, lastTry: nil))
        // Hotspot: wait for 10 minutes' worth, unless a lot is waiting.
        XCTAssertFalse(FleetSend.due(now: now, pending: 2, lastSent: now.addingTimeInterval(-240), metered: true, failures: 0, lastTry: nil))
        XCTAssertTrue(FleetSend.due(now: now, pending: 5, lastSent: now.addingTimeInterval(-600), metered: true, failures: 0, lastTry: nil))
        XCTAssertTrue(FleetSend.due(now: now, pending: 30, lastSent: now.addingTimeInterval(-60), metered: true, failures: 0, lastTry: nil))
        // Failing: 2, 4, 8 ... minutes apart, at most 30.
        XCTAssertFalse(FleetSend.due(now: now, pending: 1, lastSent: nil, metered: false, failures: 2, lastTry: now.addingTimeInterval(-200)))
        XCTAssertTrue(FleetSend.due(now: now, pending: 1, lastSent: nil, metered: false, failures: 2, lastTry: now.addingTimeInterval(-240)))
        XCTAssertTrue(FleetSend.due(now: now, pending: 1, lastSent: nil, metered: false, failures: 20, lastTry: now.addingTimeInterval(-1800)))
    }

    func testBatchIsOneReportALineAndAwayIsKept() throws {
        var a = FleetReport(device: device, from: t0, to: t0.addingTimeInterval(120), awakeMinutes: 2)
        a.away = .init(since: t0.addingTimeInterval(-3600), reason: "locked")
        let b = FleetReport(device: device, from: t0.addingTimeInterval(120), to: t0.addingTimeInterval(240), awakeMinutes: 2)
        let gz = try FleetSend.body([a, b])
        XCTAssertEqual(Array(gz.prefix(2)), [0x1F, 0x8B])
        let raw = try (gz.dropFirst(10).dropLast(8) as NSData).decompressed(using: .zlib) as Data
        let lines = String(decoding: raw, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        let first = try FleetReport.decoder.decode(FleetReport.self, from: Data(lines[0].utf8))
        XCTAssertEqual(first.away?.reason, "locked")
        XCTAssertEqual(first.schema, 2)
        XCTAssertNil(try FleetReport.decoder.decode(FleetReport.self, from: Data(lines[1].utf8)).away)
    }
}
