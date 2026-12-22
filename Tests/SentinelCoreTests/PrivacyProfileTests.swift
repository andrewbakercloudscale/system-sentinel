import XCTest
@testable import SentinelCore

final class PrivacyProfileTests: XCTestCase {
    let req = #"identifier "consulting.cloudscale.systemsentinel" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = "6FFVAKTKNB""#
    let rx = [PrivacyProfile.Receiver(id: "com.apple.finder", requirement: #"identifier "com.apple.finder" and anchor apple"#)]

    private func services(_ d: Data) throws -> [String: Any] {
        let p = try XCTUnwrap(PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any])
        let c = try XCTUnwrap((p["PayloadContent"] as? [[String: Any]])?.first)
        XCTAssertEqual(c["PayloadType"] as? String, "com.apple.TCC.configuration-profile-policy")
        return try XCTUnwrap(c["Services"] as? [String: Any])
    }

    func testFullDiskAndEventsNamedWithOwnRequirement() throws {
        let s = try services(PrivacyProfile.make(requirement: req, fullDisk: true, accessibility: false, receivers: rx))
        let fda = try XCTUnwrap((s["SystemPolicyAllFiles"] as? [[String: Any]])?.first)
        XCTAssertEqual(fda["CodeRequirement"] as? String, req)
        XCTAssertEqual(fda["Authorization"] as? String, "Allow")
        XCTAssertEqual(fda["Identifier"] as? String, "consulting.cloudscale.systemsentinel")
        let ae = try XCTUnwrap(s["AppleEvents"] as? [[String: Any]])
        XCTAssertEqual(ae.first?["AEReceiverIdentifier"] as? String, "com.apple.finder")
        XCTAssertNil(s["Accessibility"])
    }

    func testOptionalServices() throws {
        let s = try services(PrivacyProfile.make(requirement: req, fullDisk: false, accessibility: true, receivers: rx))
        XCTAssertNil(s["SystemPolicyAllFiles"])
        XCTAssertNotNil(s["Accessibility"])
    }

    func testProblemsAndTeam() {
        XCTAssertNil(PrivacyProfile.problem(with: req))
        XCTAssertNotNil(PrivacyProfile.problem(with: nil))
        XCTAssertNotNil(PrivacyProfile.problem(with: #"cdhash H"abcd""#))
        XCTAssertNotNil(PrivacyProfile.problem(with: #"identifier "consulting.cloudscale.systemsentinel" and cdhash H"ab""#))
        XCTAssertEqual(PrivacyProfile.teamID(in: req), "6FFVAKTKNB")
        XCTAssertEqual(PrivacyProfile.teamID(in: #"certificate leaf[subject.OU] = Y2C37V2XY4"#), "Y2C37V2XY4")
    }

    func testReceiversAlwaysThree() {
        XCTAssertEqual(PrivacyProfile.receivers().map(\.id), ["com.apple.finder", "com.google.Chrome", "com.apple.systemevents"])
    }
}
