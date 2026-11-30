import XCTest
@testable import SentinelCore

final class SelfHostedUpdateTests: XCTestCase {
    let base = Updates.serverURL("https://acme-sw.s3.eu-west-1.amazonaws.com/system-sentinel")!
    let sum = String(repeating: "ab", count: 32)

    func testServerURLIsAnHTTPSFolder() {
        XCTAssertEqual(base.absoluteString, "https://acme-sw.s3.eu-west-1.amazonaws.com/system-sentinel/")
        XCTAssertEqual(Updates.serverURL(" https://updates.acme.com/ ")?.absoluteString, "https://updates.acme.com/")
        XCTAssertNil(Updates.serverURL("http://acme-sw.s3.amazonaws.com/x"))
        XCTAssertNil(Updates.serverURL("https://user:pw@acme.com/x"))
        XCTAssertNil(Updates.serverURL("https://acme.com/x?token=1"))
        XCTAssertNil(Updates.serverURL("file:///tmp/x"))
        XCTAssertNil(Updates.serverURL("not a url"))
    }

    func testManifestResolvesTheZipInsideTheFolder() throws {
        let json = ###"{"version":"1.0.1","zip":"System-Sentinel-1.0.1.zip","sha256":"\###(sum.uppercased())","notes":"## What's new\n- **A**: b","published":"2026-11-30T09:00:00Z"}"###
        let r = try XCTUnwrap(Updates.parseManifest(Data(json.utf8), base: base))
        XCTAssertEqual(r.version, "1.0.1")
        XCTAssertEqual(r.tag, "v1.0.1")
        XCTAssertEqual(r.zip?.absoluteString, "https://acme-sw.s3.eu-west-1.amazonaws.com/system-sentinel/System-Sentinel-1.0.1.zip")
        XCTAssertEqual(r.sha256, sum)
        XCTAssertNotNil(r.published)
        XCTAssertEqual(Updates.highlights(r.notes), ["A: b"])
    }

    func testManifestRefusesAnythingLoose() {
        func parse(_ extra: String) -> Updates.Release? {
            Updates.parseManifest(Data(("{" + extra + "}").utf8), base: base)
        }
        let ok = #""version":"1.0.1","sha256":"\#(sum)""#
        XCTAssertNotNil(parse(ok + #","zip":"a.zip""#))
        XCTAssertNil(parse(ok + #","zip":"https://evil.example.com/a.zip""#), "another host")
        XCTAssertNil(parse(ok + #","zip":"http://acme-sw.s3.eu-west-1.amazonaws.com/a.zip""#), "not https")
        XCTAssertNil(parse(ok + #","zip":"a.pkg""#), "not a zip")
        XCTAssertNil(parse(#""version":"1.0.1","zip":"a.zip""#), "no hash")
        XCTAssertNil(parse(#""version":"1.0.1","zip":"a.zip","sha256":"abc""#), "short hash")
        XCTAssertNil(parse(#""version":"1.0; rm -rf ~","zip":"a.zip","sha256":"\#(sum)""#), "not a version")
        XCTAssertNil(Updates.parseManifest(Data("not json".utf8), base: base))
    }

    func testSHA256OfAFile() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("sha-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: f)
        defer { try? FileManager.default.removeItem(at: f) }
        XCTAssertEqual(Updates.sha256(of: f), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testSourceIsNamedForTheMessages() {
        XCTAssertEqual(Updates.Source.gitHub.name, "GitHub")
        XCTAssertEqual(Updates.Source.server(base).name, "acme-sw.s3.eu-west-1.amazonaws.com")
    }
}
