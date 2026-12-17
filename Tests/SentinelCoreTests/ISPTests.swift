import XCTest
@testable import SentinelCore

final class ISPTests: XCTestCase {
    func testTidy() {
        XCTAssertEqual(ISP.tidy("AFRIHOST SP (PTY) LTD"), "Afrihost")
        XCTAssertEqual(ISP.tidy("Telkom SA Ltd."), "Telkom SA")
        XCTAssertEqual(ISP.tidy("Cool Ideas Service Provider (Pty) Ltd"), "Cool Ideas")
        XCTAssertEqual(ISP.tidy("MTN SA"), "MTN SA")
        XCTAssertEqual(ISP.tidy("Vodacom"), "Vodacom")
        XCTAssertEqual(ISP.tidy("Liquid Telecommunications Ltd"), "Liquid Telecommunications")
    }

    func testZscalerGatewayIsTheLine() {
        let through = "You are accessing this host via a Zscaler proxy hostname: jnb1.sme.zscaler.net. Your request is arriving at this server from the IP address 165.225.1.2 Your Gateway IP Address is most likely 41.13.5.6"
        let z = NetParse.zscalerPage(through)!
        XCTAssertTrue(z.throughProxy)
        XCTAssertEqual(ISP.publicIP(z), "41.13.5.6")
        let direct = "The request received from you didn't come from a Zscaler IP therefore you are not going through the Zscaler proxy service. Your request is arriving at this server from the IP address 102.132.218.46 Your Gateway IP Address is most likely 102.132.218.46"
        XCTAssertEqual(ISP.publicIP(NetParse.zscalerPage(direct)!), "102.132.218.46")
        // Through Zscaler without a gateway line: Zscaler's own address is not the line's.
        XCTAssertNil(ISP.publicIP(ZscalerPath(throughProxy: true, publicIP: "165.225.1.2")))
    }

    func testTraceIP() {
        XCTAssertEqual(ISP.traceIP("fl=1\nh=1.1.1.1\nip=41.1.2.3\nts=1\n"), "41.1.2.3")
    }

    func testMinuteCarriesISP() throws {
        let m = FleetReport.NetMinute(m: 0, link: "wifi", isp: "Vodacom", asn: 29975, ip: "41.1.2.3")
        let d = try FleetReport.encoder.encode(m)
        let s = String(decoding: d, as: UTF8.self)
        XCTAssertTrue(s.contains("\"isp\":\"Vodacom\"") && s.contains("\"asn\":29975"))
        let old = try FleetReport.decoder.decode(FleetReport.NetMinute.self, from: Data(#"{"m":1,"link":"wifi"}"#.utf8))
        XCTAssertNil(old.isp)
    }
}
