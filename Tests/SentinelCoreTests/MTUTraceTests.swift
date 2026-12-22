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

    func testSlowDNSNamesDomainsServersAndRoutes() {
        let scutil = """
        DNS configuration

        resolver #1
          search domain[0] : corp.example
          nameserver[0] : 10.71.0.1
          flags    : Request A records

        resolver #2
          domain   : corp.example
          nameserver[0] : 10.9.9.9
          flags    : Supplemental, Request A records

        resolver #3
          domain   : local
          options  : mdns
        """
        let routes = DNSProbe.routes(NetParse.resolvers(scutil))
        XCTAssertEqual(routes, [.init(domain: nil, servers: ["10.71.0.1"]), .init(domain: "corp.example", servers: ["10.9.9.9"])])
        XCTAssertEqual(DNSProbe.servers(for: "wiki.corp.example", routes: routes), ["10.9.9.9"])
        XCTAssertEqual(DNSProbe.servers(for: "github.com", routes: routes), ["10.71.0.1"])
        XCTAssertTrue(DNSProbe.sampleNames(routes: routes).contains("corp.example"))

        var p = DNSProbe(name: "www.apple.com", macMs: 1320, resolved: true, againMs: 289,
                         servers: [.init(address: "10.71.0.1", ms: 9, status: "NOERROR")], routes: routes,
                         names: [.init(name: "www.apple.com", macMs: 1320, servers: [.init(address: "10.71.0.1", ms: 9, status: "NOERROR")]),
                                 .init(name: "github.com", macMs: 40, servers: [.init(address: "10.71.0.1", ms: 8, status: "NOERROR")]),
                                 .init(name: "corp.example", macMs: 2100, servers: [.init(address: "10.9.9.9", ms: 1900, status: "NOERROR")]),
                                 .init(name: "teams.microsoft.com", macMs: nil, servers: [.init(address: "10.71.0.1", ms: nil, status: nil)])])
        p.recentSlow = [.init(t: 1_700_000_000, ok: true, ms: 800)]
        let e = p.explain(gateway: "10.71.0.1", vpn: "Zscaler", at: Date())
        XCTAssertTrue(e.detail.contains("Slow just now: teams.microsoft.com failed, corp.example 2.1 s"), e.detail)
        XCTAssertTrue(e.detail.contains("Slow DNS server: 10.9.9.9"), e.detail)
        XCTAssertFalse(e.detail.contains("Slow DNS server: 10.71.0.1 "), e.detail)
        let t = p.tables(gateway: "10.71.0.1", vpn: "Zscaler")
        XCTAssertEqual(t.map(\.title).first, "Where name lookups go")
        XCTAssertEqual(t[0].rows[1][0], "ending in corp.example")
        XCTAssertEqual(t[1].rows[2], ["corp.example", "! 2.1 s", "! 10.9.9.9 1.9 s"])
        XCTAssertEqual(t[1].rows[3][1], "✗ not found")
        XCTAssertEqual(t[2].rows.first?[1], "800 ms")
    }
}
