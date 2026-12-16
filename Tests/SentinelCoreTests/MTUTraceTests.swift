import XCTest
@testable import SentinelCore

final class MTUTraceTests: XCTestCase {
    func testTraceRecordsEverySizeTried() {
        let r = PathMTU.trace(interfaceMTU: 1500) { $0 <= 1464 }
        XCTAssertEqual(r.mtu, 1492)
        XCTAssertEqual(r.trials.first?.payload, 1336)
        XCTAssertTrue(r.trials.contains(MTUTrace.Trial(payload: 1464, ok: true)))
        XCTAssertTrue(r.trials.contains { $0.payload == 1465 && !$0.ok } || r.trials.contains { $0.payload > 1464 && !$0.ok })
    }

    func testClampSeenFromAgreedSegment() {
        let host = MTUTrace.Host(host: "1.1.1.1", pathMTU: 1492, trials: [])
        let clamped = MTUTrace(interfaceMTU: 1500, hosts: [host], mss: [.init(host: "www.apple.com", address: "2.22.196.251", maxseg: 1440, timestamps: true)])
        XCTAssertEqual(clamped.clamp, .clamped(mss: 1452, fits: 1452))
        let open = MTUTrace(interfaceMTU: 1500, hosts: [host], mss: [.init(host: "www.apple.com", address: "2.22.196.251", maxseg: 1448, timestamps: true)])
        XCTAssertEqual(open.clamp, .notClamped(mss: 1460, fits: 1452))
        XCTAssertTrue(open.lines().contains { $0.hasPrefix("MSS clamping is off") })
        let full = MTUTrace(interfaceMTU: 1500, hosts: [MTUTrace.Host(host: "1.1.1.1", pathMTU: 1500, trials: [])])
        XCTAssertEqual(full.clamp, .notNeeded)
    }

    func testPacketCardFlagsMissingClamp() {
        var h = LinkHealth(internetMs: 20, internetLoss: 0, pathMTU: 1492, interfaceMTU: 1500, at: Date())
        h.mtuTrace = MTUTrace(interfaceMTU: 1500, hosts: [MTUTrace.Host(host: "1.1.1.1", pathMTU: 1492, trials: [])], splitGetsThrough: true,
                              mss: [.init(host: "www.apple.com", address: "a", maxseg: 1448, timestamps: true)])
        let x = NetworkAnalysis.packetInsight(link: NetworkLink(interface: "en0"), health: h, packets: PacketHealth())
        XCTAssertTrue(x.title.contains("MSS not clamped"), x.title)
        h.mtuTrace?.mss = [.init(host: "www.apple.com", address: "a", maxseg: 1440, timestamps: true)]
        let ok = NetworkAnalysis.packetInsight(link: NetworkLink(interface: "en0"), health: h, packets: PacketHealth())
        XCTAssertTrue(ok.title.hasPrefix("Packets healthy"), ok.title)
        XCTAssertEqual(ok.verdict?.ok, true)
        XCTAssertTrue(ok.verdict?.text.contains("clamps MSS to 1452") == true, ok.verdict?.text ?? "")
        XCTAssertTrue(ok.tables.first?.rows.contains { $0.last == "✓ Clamped to fit" } == true)
        XCTAssertEqual(x.verdict?.ok, false)
        XCTAssertTrue(x.tables.first?.rows.contains { $0.last?.hasPrefix("✗") == true } == true)
        XCTAssertTrue(x.tables.first?.text.contains("Packet size checks") == true)
    }

    func testTooBigParsed() {
        let out = "PING 1.1.1.1 (1.1.1.1): 1472 data bytes\n556 bytes from router.lan (10.71.0.1): frag needed and DF set (MTU 1492)\n"
        let t = MTUTrace.tooBig(out)
        XCTAssertEqual(t?.from, "router.lan (10.71.0.1)")
        XCTAssertEqual(t?.mtu, 1492)
        XCTAssertNil(MTUTrace.tooBig("Request timeout for icmp_seq 0"))
    }

    func testSlowDNSNamesTheServer() {
        let slowRouter = DNSProbe(name: "www.apple.com", macMs: 1562, resolved: true, againMs: 1400,
                                  servers: [.init(address: "192.168.1.1", ms: 1500, status: "NOERROR"), .init(address: "1.1.1.1", ms: 12, status: "NOERROR")])
        let e = slowRouter.explain(gateway: "192.168.1.1", vpn: nil, at: Date())
        XCTAssertTrue(e.detail.contains("192.168.1.1 (your router)"), e.detail)
        XCTAssertTrue(e.why.contains("1. 192.168.1.1 (your router): answered in 1500 ms"), e.why)
        let mac = DNSProbe(name: "www.apple.com", macMs: 1562, resolved: true, againMs: 900,
                           servers: [.init(address: "100.64.0.1", ms: 9, status: "NOERROR")])
        XCTAssertTrue(mac.explain(gateway: "192.168.1.1", vpn: "Zscaler", at: Date()).detail.contains("most likely Zscaler"))
        let once = DNSProbe(name: "www.apple.com", macMs: 1562, resolved: true, againMs: 8,
                            servers: [.init(address: "192.168.1.1", ms: 9, status: "NOERROR")])
        XCTAssertTrue(once.explain(gateway: "192.168.1.1", vpn: nil, at: Date()).detail.contains("only that first time"))
        let all = DNSProbe(name: "www.apple.com", macMs: 1562, resolved: true, servers: [.init(address: "41.1.1.1", ms: 900, status: "NOERROR")])
        XCTAssertTrue(all.explain(gateway: nil, vpn: nil, at: Date()).detail.contains("Every DNS server is slow"))
    }
}
