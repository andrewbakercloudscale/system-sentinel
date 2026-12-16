import Foundation
import XCTest
@testable import SentinelCore

final class NetWatchTests: XCTestCase {
    static let header = ",state,bytes_in,bytes_out,rx_dupe,rx_ooo,re-tx,rtt_avg,tx_win,\n"

    static func reading(_ rows: String) -> [NetWatch.Row] { NetWatch.parse(header + rows) }

    func testParsesConnectionsUnderTheirApp() {
        let rows = Self.reading("""
        launchd.1,,0,0,0,0,0,,,
        tcp4 127.0.0.1:8021<->*:*,Listen,,,,,,,,
        apsd.390,,3105385,7172561,941,0,9385,,,
        tcp4 10.71.0.180:60169<->17.57.146.183:5223,Established,3105385,7172561,941,0,9385,187.12 ms,1029632,
        Google Chrome He.8224,,0,0,0,0,0,,,
        tcp6 2001:db8::2.50000<->2606:4700::1.443,SynSent,0,0,0,0,0,,,
        tcp4 127.0.0.1:50001<->127.0.0.1:8021,Established,1,1,0,0,0,0.05 ms,1000,
        """)
        XCTAssertTrue(rows.count == 2)
        XCTAssertTrue(rows[0].process == "apsd" && rows[0].pid == 390)
        XCTAssertTrue(rows[0].remoteHost == "17.57.146.183" && rows[0].remotePort == 5223 && rows[0].localPort == 60169)
        XCTAssertTrue(rows[0].resent == 9385 && rows[0].dupeIn == 941 && rows[0].rttMS == 187.12 && rows[0].peerWindow == 1029632)
        XCTAssertTrue(rows[1].process == "Google Chrome He" && rows[1].remoteHost == "2606:4700::1" && rows[1].remotePort == 443)
        XCTAssertTrue(rows[1].state == "SynSent")
    }

    func testFindsEachKindOfTrouble() {
        var w = NetWatch.Watch()
        let t0 = Date(timeIntervalSince1970: 1_000)
        // Second 0: a stuck connect, a connection that will be cut, one that will close politely,
        // one losing data, one whose server stops reading.
        w.add(Self.reading("""
        Teams.812,,0,0,0,0,0,,,
        tcp4 10.0.0.2:5001<->52.1.1.1:443,SynSent,0,0,0,0,0,,,
        tcp4 10.0.0.2:5002<->52.1.1.2:443,Established,100,100,0,0,0,20.0 ms,65000,
        tcp4 10.0.0.2:5003<->52.1.1.3:443,Established,100,100,0,0,0,20.0 ms,65000,
        Zoom.900,,0,0,0,0,0,,,
        tcp4 10.0.0.2:6001<->170.1.1.1:443,Established,0,100000,0,0,0,30.0 ms,65000,
        tcp4 10.0.0.2:6002<->170.1.1.2:8801,Established,0,0,0,0,0,30.0 ms,65000,
        """), at: t0)
        for i in 1...3 {
            w.add(Self.reading("""
            Teams.812,,0,0,0,0,0,,,
            tcp4 10.0.0.2:5001<->52.1.1.1:443,SynSent,0,0,0,0,0,,,
            \(i < 2 ? "tcp4 10.0.0.2:5002<->52.1.1.2:443,Established,200,200,0,0,0,20.0 ms,65000," : "")
            tcp4 10.0.0.2:5003<->52.1.1.3:443,\(i < 2 ? "Established" : "TimeWait"),100,100,0,0,0,20.0 ms,65000,
            Zoom.900,,0,0,0,0,0,,,
            tcp4 10.0.0.2:6001<->170.1.1.1:443,Established,0,\(100000 + i * 100000),0,0,\(i * 8000),450.0 ms,65000,
            tcp4 10.0.0.2:6002<->170.1.1.2:8801,Established,0,0,0,0,0,30.0 ms,0,
            """), at: t0.addingTimeInterval(Double(i)))
        }
        let t = w.troubles
        func kinds(_ host: String) -> Set<NetWatch.Kind> { Set(t.first { $0.host == host }?.counts.keys.map { $0 } ?? []) }
        XCTAssertTrue(kinds("52.1.1.1") == [.noAnswer])
        XCTAssertTrue(kinds("52.1.1.2") == [.reset])
        XCTAssertTrue(kinds("52.1.1.3").isEmpty)
        XCTAssertTrue(kinds("170.1.1.1") == [.resent, .slow])
        XCTAssertTrue(kinds("170.1.1.2") == [.zeroWindow])
        XCTAssertTrue(t.first?.worst == .noAnswer)
        XCTAssertTrue(w.portOwner[6002]?.process == "Zoom")
        let z = t.first { $0.host == "170.1.1.1" }!
        XCTAssertTrue(z.resent == 24000 && z.sent == 300000)
    }

    func testParsesCaptureLines() {
        let syn = NetCapture.parse("1797413247.797276 (en0, proc Microsoft Teams:812, svc BE, out) IP 10.71.0.180.61054 > 40.104.15.2.443: Flags [S], seq 235340020, win 16384, options [mss 1460,eol], length 0")
        XCTAssertTrue(syn?.kind == .syn && syn?.process == "Microsoft Teams" && syn?.pid == 812 && syn?.outbound == true)
        XCTAssertTrue(syn?.src == "10.71.0.180" && syn?.srcPort == 61054 && syn?.dst == "40.104.15.2" && syn?.dstPort == 443)
        let rst = NetCapture.parse("1.5 (en0, svc BE, in) IP 40.104.15.2.443 > 10.71.0.180.61054: Flags [R.], seq 1, ack 2, win 0, length 0")
        XCTAssertTrue(rst?.kind == .reset && rst?.outbound == false && rst?.process == nil)
        let zw = NetCapture.parse("2.0 (en0, in) IP 40.104.15.2.443 > 10.71.0.180.61054: Flags [.], ack 5, win 0, length 0")
        XCTAssertTrue(zw?.kind == .zeroWindow)
        let six = NetCapture.parse("3.0 (en0, proc curl:77, out) IP6 2001:db8::2.50000 > 2606:4700::1.443: Flags [S], seq 1, win 65535, length 0")
        XCTAssertTrue(six?.src == "2001:db8::2" && six?.dstPort == 443 && six?.process == "curl")
        let q = NetCapture.parse("4.0 (en0, out) IP 10.71.0.180.55471 > 10.71.0.1.53: 51875+ A? nosuch.example.com. (34)")
        XCTAssertTrue(q?.kind == .dnsQuery && q?.detail == "nosuch.example.com")
        let nx = NetCapture.parse("4.1 (en0, in) IP 10.71.0.1.53 > 10.71.0.180.55471: 51875 NXDomain 0/1/0 (98)")
        XCTAssertTrue(nx?.kind == .dnsFailure && nx?.detail == "NXDomain")
        let a = NetCapture.parse("5.0 (en0, in) IP 10.71.0.1.53 > 10.71.0.180.55472: 25599 4/13/0 CNAME af.akadns.net., A 17.57.146.182, A 17.57.146.183, [|domain]")
        XCTAssertTrue(a?.kind == .dnsAnswer && a?.addresses == ["17.57.146.182", "17.57.146.183"])
        let icmp = NetCapture.parse("6.0 (en0, in) IP 10.71.0.1 > 10.71.0.180: ICMP 52.9.9.9 unreachable - need to frag (mtu 1400), length 36")
        XCTAssertTrue(icmp?.kind == .icmp && icmp?.detail.contains("need to frag") == true)
    }

    func testSummarizesCapture() {
        let text = """
        1.0 (en0, proc Teams:812, svc BE, out) IP 10.0.0.2.5001 > 52.1.1.1.443: Flags [S], seq 1, win 65535, length 0
        2.0 (en0, proc Teams:812, svc BE, out) IP 10.0.0.2.5001 > 52.1.1.1.443: Flags [S], seq 1, win 65535, length 0
        3.0 (en0, out) IP 10.0.0.2.5002 > 52.1.1.2.443: Flags [S], seq 1, win 65535, length 0
        3.1 (en0, in) IP 52.1.1.2.443 > 10.0.0.2.5002: Flags [S.], seq 9, ack 2, win 65535, length 0
        9.0 (en0, in) IP 52.1.1.2.443 > 10.0.0.2.5002: Flags [R.], seq 10, ack 2, win 0, length 0
        9.5 (en0, out) IP 10.0.0.2.5333 > 10.0.0.1.53: 1+ A? gone.example.com. (34)
        9.6 (en0, in) IP 10.0.0.1.53 > 10.0.0.2.5333: 1 NXDomain 0/1/0 (98)
        9.7 (en0, out) IP 10.0.0.2.5334 > 10.0.0.1.53: 2+ A? teams.example.com. (34)
        9.8 (en0, in) IP 10.0.0.1.53 > 10.0.0.2.5334: 2 1/0/0 A 52.1.1.1 (50)
        """
        let s = NetCapture.summarize(text, localAddresses: ["10.0.0.2"], owners: [5002: (900, "Zoom"), 5333: (900, "Zoom")])
        XCTAssertTrue(s.packets == 9)
        let teams = s.flows.first { $0.host == "52.1.1.1" }
        XCTAssertTrue(teams?.process == "Teams" && teams?.synsUnanswered == 1 && teams?.synRetries == 1)
        let zoom = s.flows.first { $0.host == "52.1.1.2" }
        XCTAssertTrue(zoom?.process == "Zoom" && zoom?.pid == 900 && zoom?.resetsIn == 1 && zoom?.synsUnanswered == 0)
        XCTAssertTrue(s.dnsFailures.first?.name == "gone.example.com" && s.dnsFailures.first?.process == "Zoom")
        XCTAssertTrue(s.names["52.1.1.1"] == "teams.example.com")
        XCTAssertTrue(s.flows.first?.host == "52.1.1.1")
    }

    func testReportNamesAppHostAndPort() {
        var w = NetWatch.Watch()
        let t0 = Date(timeIntervalSince1970: 1_000)
        for i in 0..<4 {
            w.add(Self.reading("Teams.812,,0,0,0,0,0,,,\ntcp4 10.0.0.2:5001<->52.1.1.1:443,SynSent,0,0,0,0,0,,,\n"), at: t0.addingTimeInterval(Double(i)))
        }
        let r = NetFaultReport.text(watch: w, link: NetworkLink(interface: "en0", gateway: "10.0.0.1", address: "10.0.0.2", dns: ["10.0.0.1"]),
                                    macName: "Test Mac", osVersion: "26.2", names: ["52.1.1.1": "teams.example.com"], owners: [:],
                                    routes: [], capture: nil, captureFile: nil, captureNote: "Not run: the capture helper is not installed.")
        XCTAssertTrue(r.contains("Teams (pid 812) -> teams.example.com (52.1.1.1) port 443"))
        XCTAssertTrue(r.contains("Connection attempts got no answer"))
        XCTAssertTrue(r.contains("DNS servers: 10.0.0.1"))
        XCTAssertTrue(r.contains("Not run: the capture helper"))
    }

    func testDurationsAreHeldToTheListAndLongWatchesCountTime() {
        XCTAssertEqual(NetCapture.allowed(0), 60)
        XCTAssertEqual(NetCapture.allowed(130), 120)
        XCTAssertEqual(NetCapture.allowed(86_400), 1800)
        XCTAssertEqual(NetCapture.interval(for: 300), 1)
        XCTAssertEqual(NetCapture.interval(for: 1800), 2)
        var w = NetWatch.Watch()
        let t0 = Date(timeIntervalSince1970: 1_000)
        for i in 0..<3 {
            w.add(Self.reading("Zoom.900,,0,0,0,0,0,,,\ntcp4 10.0.0.2:6002<->170.1.1.2:8801,Established,0,0,0,0,0,30.0 ms,0,\n"),
                  at: t0.addingTimeInterval(Double(i * 2)), interval: 2)
        }
        let t = w.troubles.first
        XCTAssertEqual(t?.zeroWindowSeconds, 6)
        XCTAssertEqual(t?.from, t0)
        XCTAssertEqual(t?.to, t0.addingTimeInterval(4))
    }

    func testCaptureFilterCompiles() throws {
        // Compiled against an empty Ethernet capture file: no capture, no root, no BPF device.
        var header = Data([0xd4, 0xc3, 0xb2, 0xa1, 2, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 0, 0, 1, 0, 0, 0])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("empty-\(UUID().uuidString).pcap")
        try header.write(to: file)
        header.removeAll()
        defer { try? FileManager.default.removeItem(at: file) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/tcpdump")
        p.arguments = ["-d", "-r", file.path, NetCapture.filter]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        XCTAssertTrue(NetCapture.tcpdumpArgs(to: "/x").contains("pktap,all"))
    }

    func testSamplesCountWhatHappenedEachReading() {
        var w = NetWatch.Watch()
        let t0 = Date(timeIntervalSince1970: 1_000)
        w.add(Self.reading("""
        Teams.812,,0,0,0,0,0,,,
        tcp4 10.0.0.2:5002<->52.1.1.2:443,Established,100,100,0,0,0,20.0 ms,65000,
        """), at: t0)
        w.add(Self.reading("""
        Teams.812,,0,0,0,0,0,,,
        tcp4 10.0.0.2:5002<->52.1.1.2:443,Established,600,300,0,0,50,30.0 ms,0,
        tcp4 10.0.0.2:5003<->52.1.1.3:443,Established,10,10,0,0,0,40.0 ms,65000,
        tcp4 10.0.0.2:5004<->52.1.1.4:443,SynSent,0,0,0,0,0,,,
        """), at: t0.addingTimeInterval(1))
        w.add(Self.reading("""
        Teams.812,,0,0,0,0,0,,,
        tcp4 10.0.0.2:5002<->52.1.1.2:443,Established,600,300,0,0,50,30.0 ms,65000,
        """), at: t0.addingTimeInterval(2))
        XCTAssertEqual(w.samples.count, 3)
        let s1 = w.samples[1]
        XCTAssertEqual(s1.new, 2)
        XCTAssertEqual(s1.bytesIn, 510)
        XCTAssertEqual(s1.bytesOut, 210)
        XCTAssertEqual(s1.resent, 50)
        XCTAssertEqual(s1.zeroWindow, 1)
        XCTAssertEqual(s1.connecting, 1)
        let s2 = w.samples[2]
        XCTAssertEqual(s2.cutOff, 1, "5003 vanished while open")
        XCTAssertEqual(s2.noAnswer, 1, "5004 gave up connecting")
        XCTAssertEqual(s2.shortLived, 2)
        let t = w.totals
        XCTAssertEqual(t.new, 2)
        XCTAssertEqual(t.cutOff, 1)
        XCTAssertEqual(t.bytesIn, 510)
        XCTAssertEqual(t.zeroWindow, 1)
        XCTAssertEqual(w.details(.cutOff).map(\.first.remotePort), [443])
        XCTAssertEqual(w.details(.cutOff).first?.first.remoteHost, "52.1.1.3")
        XCTAssertEqual(w.details(.noAnswer).first?.first.remoteHost, "52.1.1.4")
        XCTAssertEqual(w.details(.shortLived).count, 2)
        XCTAssertEqual(w.details(.resent).first?.first.remoteHost, "52.1.1.2")
        XCTAssertEqual(w.details(.zeroWindow).count, 1)
        XCTAssertEqual(w.details(.open).map(\.first.remoteHost), ["52.1.1.2"])
        XCTAssertEqual(w.details(.bytesIn).first?.first.remoteHost, "52.1.1.2")
    }
}
