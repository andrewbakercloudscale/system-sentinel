import XCTest
@testable import SentinelCore

final class AWSDeviceAuthTests: XCTestCase {
    // The worked examples in the Amazon S3 documentation (Signature Version 4, header auth).
    private let example = AWSDeviceAuth.Credentials(accessKey: "AKIAIOSFODNN7EXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", token: "", expires: .distantFuture) // Amazon's published example, not a real key. pragma:allow-secret
    private let day = Date(timeIntervalSince1970: 1_369_353_600) // 2013-05-24T00:00:00Z

    private func signature(_ r: URLRequest) -> String? { r.value(forHTTPHeaderField: "authorization")?.components(separatedBy: "Signature=").last }

    func testAmazonsPutExample() {
        let r = AWSDeviceAuth.s3Request(method: "PUT", url: URL(string: "https://examplebucket.s3.amazonaws.com/test$file.text")!, region: "us-east-1",
                                        body: Data("Welcome to Amazon S3.".utf8),
                                        headers: ["date": "Fri, 24 May 2013 00:00:00 GMT", "x-amz-storage-class": "REDUCED_REDUNDANCY"], credentials: example, now: day)
        XCTAssertEqual(signature(r), "98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd")
    }

    func testAmazonsListExample() {
        let r = AWSDeviceAuth.s3Request(method: "GET", url: URL(string: "https://examplebucket.s3.amazonaws.com/?max-keys=2&prefix=J")!, region: "us-east-1", credentials: example, now: day)
        XCTAssertEqual(signature(r), "34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7")
    }

    func testTrailingSlashIsSigned() {
        let c = AWSDeviceAuth.canonical(method: "GET", url: URL(string: "https://h/bucket/?list-type=2")!, headers: ["host": "h"], bodyHash: "x")
        XCTAssertEqual(c.text, "GET\n/bucket/\nlist-type=2\nhost:h\n\nhost\nx")
    }

    func testSerialInDecimal() {
        XCTAssertEqual(AWSDeviceAuth.decimal(Data([0])), "0")
        XCTAssertEqual(AWSDeviceAuth.decimal(Data([0x01, 0x00])), "256")
        XCTAssertEqual(AWSDeviceAuth.decimal(Data([0x00] + [UInt8](repeating: 0xFF, count: 16))), "340282366920938463463374607431768211455")
    }

    func testFileNameIsTheTenMinuteWindow() {
        XCTAssertEqual(AWSDeviceAuth.objectKey(device: "ABC", at: day.addingTimeInterval(19 * 3600 + 19 * 60 + 59)), "raw/2013-05-24/1919/ABC.json.gz")
    }

    func testGzipOpensWithGunzip() throws {
        let text = Data(String(repeating: "metrics ", count: 500).utf8)
        let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gz")
        defer { try? FileManager.default.removeItem(at: f) }
        try AWSDeviceAuth.gzip(text).write(to: f)
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip"); p.arguments = ["-c", f.path]; p.standardOutput = out
        try p.run()
        XCTAssertEqual(out.fileHandleForReading.readDataToEndOfFile(), text)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }
}
