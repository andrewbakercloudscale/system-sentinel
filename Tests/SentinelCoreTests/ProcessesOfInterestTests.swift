import XCTest
@testable import SentinelCore

final class ProcessesOfInterestTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func conn(_ host: String, _ port: Int, _ state: String, local: String = "192.168.1.10:51000", pid: Int32 = 42, process: String = "nmap") -> NetConn {
        NetConn(proto: .tcp, local: local, remoteHost: host, remotePort: port, state: state, rx: 0, tx: 0, pid: pid, process: process)
    }

    func testLocalSweepIsFlagged() {
        let a = ProcessActivity()
        a.update([], at: t0)
        a.update((1...30).map { conn("192.168.1.\($0)", 22, "SYN_SENT", local: "192.168.1.10:\(51000 + $0)") }, at: t0.addingTimeInterval(3))
        a.update([], at: t0.addingTimeInterval(6))
        let f = ProcessOfInterest.find(a.attempts, since: t0)
        XCTAssertEqual(f.first?.kind, .localScan)
        XCTAssertEqual(f.first?.attempts, 30)
        XCTAssertEqual(f.first?.failed, 30)
        XCTAssertTrue(f.first?.target.contains("192.168.1.0/24") ?? false)
        XCTAssertFalse(f.contains { $0.kind == .repeatedFailure })
    }

    func testPortScan() {
        let a = ProcessActivity()
        a.update([], at: t0)
        a.update((1...12).map { conn("10.0.0.5", 20 + $0, "SYN_SENT", local: "10.0.0.2:\(52000 + $0)") }, at: t0.addingTimeInterval(3))
        a.update([], at: t0.addingTimeInterval(6))
        let f = ProcessOfInterest.find(a.attempts, since: t0)
        XCTAssertEqual(f.map(\.kind), [.portScan])
        XCTAssertTrue(f[0].target.hasPrefix("10.0.0.5: 12 ports"))
    }

    func testRepeatedSSHFailure() {
        let a = ProcessActivity()
        a.update([], at: t0)
        for i in 0..<6 {
            a.update([conn("203.0.113.9", 22, "SYN_SENT", local: "10.0.0.2:\(53000 + i)", process: "ssh")], at: t0.addingTimeInterval(Double(i * 6)))
            a.update([], at: t0.addingTimeInterval(Double(i * 6 + 3)))
        }
        let f = ProcessOfInterest.find(a.attempts, since: t0)
        XCTAssertEqual(f.map(\.kind), [.repeatedFailure])
        XCTAssertEqual(f[0].failed, 6)
        XCTAssertEqual(f[0].target, "203.0.113.9 port 22 (SSH)")
        XCTAssertFalse(f[0].serious)
    }

    func testHungAttemptCountsOnceAsFailed() {
        let a = ProcessActivity()
        a.update([], at: t0)
        let c = conn("203.0.113.9", 22, "SYN_SENT", local: "10.0.0.2:53000")
        a.update([c], at: t0.addingTimeInterval(1))
        a.update([c], at: t0.addingTimeInterval(12))
        a.update([], at: t0.addingTimeInterval(15))
        XCTAssertEqual(a.attempts.count, 1)
        XCTAssertEqual(a.attempts[0].ok, false)
    }

    func testNormalTrafficIsQuiet() {
        let a = ProcessActivity()
        a.update([], at: t0)
        // A browser reaching 40 sites that all answer, and probes that connect and close.
        a.update((1...40).map { conn("93.184.\($0).1", 443, "ESTABLISHED", local: "10.0.0.2:\(54000 + $0)", process: "Safari") }
                 + (1...8).map { conn("1.1.1.1", 443, "TIME_WAIT", local: "10.0.0.2:\(55000 + $0)", process: "claude-burst") },
                 at: t0.addingTimeInterval(3))
        a.update([], at: t0.addingTimeInterval(6))
        XCTAssertEqual(ProcessOfInterest.find(a.attempts, since: t0), [])
    }

    func testInboundRepeatedToSSH() {
        let a = ProcessActivity()
        a.update([], at: t0)
        for i in 0..<20 {
            a.update([conn("192.168.1.77", 50000 + i, "ESTABLISHED", local: "192.168.1.10:22", pid: 900 + Int32(i), process: "sshd-session")],
                     at: t0.addingTimeInterval(Double(i * 6)))
        }
        a.update([], at: t0.addingTimeInterval(200))
        let f = ProcessOfInterest.find(a.attempts, since: t0)
        XCTAssertEqual(f.map(\.kind), [.inboundRepeated])
        XCTAssertEqual(f[0].target, "from 192.168.1.77 to this Mac's port 22 (SSH)")
        XCTAssertTrue(f[0].serious)
    }

    func testConnectionsOpenAtLaunchAreIgnored() {
        let a = ProcessActivity()
        a.update((1...30).map { conn("192.168.1.\($0)", 445, "ESTABLISHED", local: "192.168.1.10:\(51000 + $0)") }, at: t0)
        a.update([], at: t0.addingTimeInterval(3))
        XCTAssertEqual(a.attempts.count, 0)
    }

    func testPortOfEndpoint() {
        XCTAssertEqual(ProcessActivity.port("10.0.0.2:51234"), 51234)
        XCTAssertEqual(ProcessActivity.port("fe80::1%en0.22"), 22)
    }
}
