import XCTest
@testable import SentinelCore

/// A wait on the main thread is what blanked the Processes tab in 1.0.3.
final class MainThreadWaitTests: XCTestCase {
    func testAWaitOnTheMainThreadIsReported() throws {
        XCTAssertTrue(Thread.isMainThread)
        let before = MainThreadWait.violations.count
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try p.run()
        p.waitOffMain()
        XCTAssertEqual(MainThreadWait.violations.count, before + 1)
        XCTAssertEqual(MainThreadWait.violations.last, "true")
    }

    func testAWaitOffTheMainThreadIsNot() throws {
        let before = MainThreadWait.violations.count
        let done = expectation(description: "ran")
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            try? p.run()
            p.waitOffMain()
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(MainThreadWait.violations.count, before)
    }

    /// Every wait in the app goes through waitOffMain, so a new one cannot slip past the check.
    func testNoBareWaitUntilExitInSources() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        XCTAssertGreaterThan(files.count, 50, "found the sources")
        var bare: [String] = []
        for f in files where f.lastPathComponent != "MainThreadWait.swift" {
            let text = try String(contentsOf: f, encoding: .utf8)
            if text.contains(".waitUntilExit()") { bare.append(f.lastPathComponent) }
        }
        XCTAssertEqual(bare, [], "use waitOffMain() instead of waitUntilExit()")
    }
}
