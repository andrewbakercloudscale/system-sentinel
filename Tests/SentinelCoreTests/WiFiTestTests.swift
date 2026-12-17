import XCTest
@testable import SentinelCore

final class WiFiTestTests: XCTestCase {
    private func run(_ rssi: [Int?], ping: (Int) -> Double? = { _ in 4 }, tx: Double = 600, channel: Int = 36, band: Double = 5) -> WiFiTest {
        var t = WiFiTest(ssid: "Home", router: "10.71.0.1", width: 80)
        t.samples = rssi.enumerated().map { n, r in
            WiFiSample(t: Double(n), rssi: r, noise: r == nil ? nil : -92, txRate: r == nil ? nil : tx, channel: r == nil ? nil : channel,
                       band: r == nil ? nil : band, bssid: r == nil ? nil : "aa", routerMs: r == nil ? nil : ping(n))
        }
        return t
    }

    func testStrongAndSteadyIsNoProblem() {
        let t = run(Array(repeating: -52, count: 60))
        XCTAssertEqual(t.strength, .excellent)
        XCTAssertTrue(t.wobbles.isEmpty)
        let v = t.verdict()
        XCTAssertTrue(v.ok)
        XCTAssertTrue(v.text.hasPrefix("No problem. Strength: Excellent"), v.text)
        XCTAssertTrue(t.tables()[0].rows.allSatisfy { $0.last?.hasPrefix("✓") == true }, t.tables()[0].text)
    }

    func testDropsAndSwingsAreUneven() {
        var r: [Int?] = Array(repeating: -60, count: 30) + Array(repeating: -78, count: 20) + [nil, nil, nil] + Array(repeating: -62, count: 7)
        r[5] = -58
        let t = run(r, ping: { $0 % 10 == 0 ? nil : 5 })
        XCTAssertEqual(t.dropouts, 1)
        XCTAssertEqual(t.secondsOff, 3)
        let v = t.verdict()
        XCTAssertFalse(v.ok)
        XCTAssertTrue(v.text.contains("Wi-Fi dropped 1 time (3 s off)"), v.text)
        XCTAssertTrue(v.text.contains("signal swung by 20 dB"), v.text)
        XCTAssertTrue(v.text.contains("pings to the router lost"), v.text)
    }

    func testCrowdedChannelOn24() {
        var t = run(Array(repeating: -60, count: 30), channel: 6, band: 2.4)
        t.neighbours = [3, 4, 6, 6, 8, 11, 1].map { WiFiNeighbour(ssid: "n\($0)", channel: $0, band: 2.4, rssi: -70) }
        XCTAssertEqual(t.sharing.count, 5) // 3, 4, 6, 6, 8 overlap channel 6; 1 and 11 do not
        let steps = t.verdict().steps.joined(separator: " ")
        XCTAssertTrue(steps.contains("share channel 6"), steps)
        XCTAssertTrue(steps.contains("1, 6 or 11"), steps)
        XCTAssertTrue(steps.contains("5 GHz"), steps)
        XCTAssertEqual(t.tables().count, 2)
    }

    func testJitterSpotted() {
        let t = run(Array(repeating: -55, count: 60), ping: { $0 % 6 == 0 ? 180 : 3 })
        XCTAssertTrue(t.wobbles.contains { $0.contains("jittery") || $0.contains("spikes") }, "\(t.wobbles)")
        XCTAssertTrue(t.verdict().steps.joined().contains("AirDrop"))
    }

    func testNotConnected() {
        let t = run([nil, nil])
        XCTAssertNil(t.strength)
        XCTAssertFalse(t.verdict().ok)
    }
}

final class NetGlossaryTests: XCTestCase {
    func testKnownAndUnknownPrograms() {
        XCTAssertNotNil(NetGlossary.program("nc"))
        XCTAssertTrue(NetGlossary.program("2.1.347")!.contains("Claude Code"))
        XCTAssertNotNil(NetGlossary.program("Google Chrome Helper (Renderer)"))
        XCTAssertNil(NetGlossary.program("Some Unknown App"))
        let list = NetGlossary.programs(in: ["nc", "nc", "Microsoft Teams", "2.1.347"])
        XCTAssertEqual(list.map(\.name), ["nc", "2.1.347"])
    }
}
