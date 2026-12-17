import Foundation
@testable import SentinelCore
import XCTest

final class ThreatIntelTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testIPNumber() {
        XCTAssertEqual(IPNumber("1.2.3.4"), .v4(0x01020304))
        XCTAssertEqual(IPNumber("::ffff:1.2.3.4"), .v4(0x01020304))
        XCTAssertEqual(IPNumber("[2a02:810c::1]"), .v6(hi: 0x2a02_810c_0000_0000, lo: 1))
        XCTAssertEqual(IPNumber("fe80::1%en0"), .v6(hi: 0xfe80_0000_0000_0000, lo: 1))
        XCTAssertNil(IPNumber("not.an.ip"))
    }

    func testBuiltInGeoDatabase() throws {
        let geo = try XCTUnwrap(GeoIP.load(Self.root.appendingPathComponent("Resources/geo.bin")))
        XCTAssertEqual(geo.month.count, 7)
        let cf = try XCTUnwrap(geo.lookup("1.1.1.1"))
        XCTAssertEqual(cf.asn, 13335)
        XCTAssertTrue(cf.network?.contains("Cloudflare") ?? false)
        let google = try XCTUnwrap(geo.lookup("8.8.8.8"))
        XCTAssertEqual(google.asn, 15169)
        XCTAssertEqual(google.country, "US")
        XCTAssertEqual(geo.lookup("2001:4860:4860::8888")?.asn, 15169)
        XCTAssertEqual(GeoIP.countryName("ZA"), "South Africa")
        XCTAssertEqual(GeoIP.countryName(nil), "Unknown")
    }

    func testWorldMap() throws {
        let w = try XCTUnwrap(WorldMap.load(Self.root.appendingPathComponent("Resources/world.json")))
        XCTAssertGreaterThan(w.land.count, 50)
        for c in ["ZA", "US", "GB", "SG", "HK", "IE", "NL", "DE", "RU", "CN", "JP", "AU", "BR", "IN"] { XCTAssertNotNil(w.places[c], c) }
        let p = WorldMap.point(lon: 0, lat: 0, width: 360, height: WorldMap.height(for: 360))
        XCTAssertEqual(p.x, 180, accuracy: 0.001)
        XCTAssertEqual(p.y, 84, accuracy: 0.001)
    }

    func testThreatListFormats() {
        let plain = ThreatList(kind: .botnet, text: "# comment\n162.243.103.246\n10.0.0.0/8 ; note\n\n2001:db8::/32\n2001:db8:ffff::5\n")
        XCTAssertTrue(plain.contains("162.243.103.246"))
        XCTAssertFalse(plain.contains("162.243.103.247"))
        XCTAssertTrue(plain.contains("10.200.1.1"))
        XCTAssertTrue(plain.contains("2001:db8:1::9"))
        XCTAssertFalse(plain.contains("2001:db9::1"))

        let spamhaus = ThreatList(kind: .drop, text: "{\"cidr\":\"1.10.16.0/20\",\"sblid\":\"SBL1\"}\n{\"type\":\"metadata\",\"timestamp\":1}\n")
        XCTAssertTrue(spamhaus.contains("1.10.31.255"))
        XCTAssertFalse(spamhaus.contains("1.10.32.0"))
        XCTAssertEqual(spamhaus.count, 1)

        let onionoo = ThreatList(kind: .tor, text: #"{"version":"8.0","relays":[{"n":"a","a":["91.66.247.27","[2a02:810c:82:aa00:be24:11ff:fe7f:e9a3]"]}]}"#)
        XCTAssertTrue(onionoo.contains("91.66.247.27"))
        XCTAssertTrue(onionoo.contains("2a02:810c:82:aa00:be24:11ff:fe7f:e9a3"))
        XCTAssertFalse(onionoo.contains("2a02:810c:82:aa00::1"), "a single relay address matches only itself")

        let tooWide = ThreatList(kind: .organisation, text: "0.0.0.0/0\n")
        XCTAssertFalse(tooWide.contains("8.8.8.8"), "an entry wider than /8 is ignored")
    }

    func testBuiltInListsParse() throws {
        let tor = try String(contentsOf: Self.root.appendingPathComponent("Resources/threat-lists/tor.txt"), encoding: .utf8)
        XCTAssertGreaterThan(ThreatList(kind: .tor, text: tor).count, 1000)
    }

    func testSummarizeFlagsAndGroups() {
        let now = Date()
        let traffic = [
            Contacts.Traffic(ip: "203.0.113.5", process: "Safari", pid: 1, port: 443, bytesIn: 9000, bytesOut: 1000, first: now, last: now),
            Contacts.Traffic(ip: "203.0.113.5", process: "curl", pid: 2, port: 443, bytesIn: 0, bytesOut: 0, failed: 1, first: now, last: now),
            Contacts.Traffic(ip: "198.51.100.7", process: "tor", pid: 3, port: 9001, bytesIn: 500, bytesOut: 500, first: now, last: now),
            Contacts.Traffic(ip: "192.168.1.10", process: "Finder", pid: 4, port: 445, bytesIn: 100, bytesOut: 100, first: now, last: now),
        ]
        let lists = [ThreatList(kind: .tor, text: "198.51.100.7\n")]
        let s = Contacts.summarize(traffic, geo: nil, lists: lists, watchCountries: [])
        XCTAssertEqual(s.destinations.count, 2)
        XCTAssertEqual(s.privateAddresses, 1)
        let first = s.destinations[0]
        XCTAssertEqual(first.ip, "203.0.113.5")
        XCTAssertEqual(first.bytes, 10000)
        XCTAssertEqual(first.failed, 1)
        XCTAssertEqual(Set(first.processes), ["Safari", "curl"])
        XCTAssertEqual(s.concerns.map(\.ip), ["198.51.100.7"])
        XCTAssertEqual(s.concerns.first?.threats, [.tor])
        XCTAssertEqual(Contacts.MapKind(s.concerns[0]), .tor)
        XCTAssertFalse(s.concerns[0].serious)
        XCTAssertEqual(s.countries.count, 1, "no database: one unknown country")
        XCTAssertEqual(s.countries[0].byKind[.tor]?.addresses, 1)
        let text = Contacts.text(s, lists: lists, geoMonth: nil, watchCountries: ["RU"])
        XCTAssertTrue(text.contains(Contacts.heading))
        XCTAssertTrue(text.contains("Tor relay"))
        let json = Contacts.json(s)
        XCTAssertEqual(json["addresses"] as? Int, 2)
        XCTAssertNotNil(try? JSONSerialization.data(withJSONObject: json))
    }

    func testWatchedCountryWithDatabase() throws {
        let geo = try XCTUnwrap(GeoIP.load(Self.root.appendingPathComponent("Resources/geo.bin")))
        let now = Date()
        let s = Contacts.summarize([Contacts.Traffic(ip: "8.8.8.8", process: "x", pid: 1, port: 53, bytesIn: 1, bytesOut: 1, first: now, last: now)],
                                   geo: geo, lists: [], watchCountries: ["US"])
        XCTAssertEqual(s.concerns.first?.watchedCountry, true)
        XCTAssertEqual(Contacts.MapKind(s.concerns[0]), .watchedCountry)
        XCTAssertEqual(s.networks.first?.asn, 15169)
    }
}
