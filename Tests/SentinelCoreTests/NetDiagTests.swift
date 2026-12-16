import Foundation
import XCTest
@testable import SentinelCore

final class NetDiagTests: XCTestCase {
    func testKeyAndStampAreTheBucketLayout() {
        let d = Date(timeIntervalSince1970: 1_749_634_212)   // 2025-06-11 09:30:12 UTC
        XCTAssertEqual(NetDiag.stamp(d), "20250611T093012Z")
        XCTAssertEqual(NetDiag.key(device: "C02ABC", stamp: NetDiag.stamp(d), file: NetDiag.summaryFile), "netdiag/C02ABC/20250611T093012Z/summary.json")
        XCTAssertEqual(NetDiag.contentType("report.txt"), "text/plain; charset=utf-8")
        XCTAssertEqual(NetDiag.contentType("capture.pcapng"), "application/octet-stream")
    }

    func testSummaryCarriesTheTroubleAndHeadline() throws {
        var w = NetWatch.Watch()
        let t0 = Date(timeIntervalSince1970: 1_000)
        for i in 0..<4 {
            w.add(NetWatchTests.reading("""
            Teams.812,,0,0,0,0,0,,,
            tcp4 10.0.0.2:5001<->52.1.1.1:443,SynSent,0,0,0,0,0,,,
            """), at: t0.addingTimeInterval(Double(i)))
        }
        let link = NetworkLink(interface: "en0", gateway: "10.0.0.1", address: "10.0.0.2", dns: ["1.1.1.1"], vpn: "Zscaler")
        let o = NetDiag.summary(watch: w, link: link, device: "C02ABC", macName: "Mac", osVersion: "15", appVersion: "1",
                                source: "assistant", full: false, names: ["52.1.1.1": "teams.example"],
                                owners: ["52.1.1.1": NetOwner(asn: 8075, prefix: "52.0.0.0/8", country: "US", name: "Microsoft")],
                                capture: nil, captureNote: "light", hasCapture: false)
        let back = try XCTUnwrap(JSONSerialization.jsonObject(with: NetDiag.json(o)) as? [String: Any])
        XCTAssertEqual(back["source"] as? String, "assistant")
        XCTAssertEqual(back["flavour"] as? String, "light")
        XCTAssertEqual(back["seconds"] as? Int, 3)
        XCTAssertTrue((back["headline"] as? String)?.contains("Teams to 52.1.1.1:443") == true)
        let t = try XCTUnwrap((back["troubles"] as? [[String: Any]])?.first)
        XCTAssertEqual(t["worst"] as? String, "noAnswer")
        XCTAssertEqual(t["name"] as? String, "teams.example")
        XCTAssertEqual(t["owner"] as? String, "AS8075 Microsoft")
        XCTAssertTrue(back["capture"] is NSNull)
        XCTAssertEqual((back["link"] as? [String: Any])?["vpn"] as? String, "Zscaler")
    }

    func testUnsentSkipsSentIncompleteAndOld() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("netdiag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func make(_ name: String, summary: Bool, sent: Bool) throws {
            let d = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try Data("r".utf8).write(to: d.appendingPathComponent(NetDiag.reportFile))
            if summary { try Data("{}".utf8).write(to: d.appendingPathComponent(NetDiag.summaryFile)) }
            if sent { try Data().write(to: d.appendingPathComponent(NetDiag.sentMarker)) }
        }
        try make("b", summary: true, sent: false)
        try make("a", summary: true, sent: false)
        try make("c", summary: false, sent: false)
        try make("d", summary: true, sent: true)
        XCTAssertEqual(NetDiag.unsent(in: root).map(\.lastPathComponent), ["a", "b"])
        XCTAssertEqual(NetDiag.files(in: root.appendingPathComponent("a")).map(\.lastPathComponent), ["report.txt", "summary.json"])
        XCTAssertTrue(NetDiag.unsent(in: root, now: Date().addingTimeInterval(8 * 86_400)).isEmpty)
    }
}
