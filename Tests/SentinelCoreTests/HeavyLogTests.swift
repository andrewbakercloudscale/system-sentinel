import XCTest
@testable import SentinelCore

/// A heavy process is named while it runs and still named after it ends.
final class HeavyLogTests: XCTestCase {
    private let py = "/opt/homebrew/bin/python3"

    private func observe(_ log: HeavyLog, _ samples: [ProcessSample], at t: TimeInterval, reads: inout Int) {
        var n = 0
        log.observe(samples, at: Date(timeIntervalSince1970: t),
                    arguments: { _ in n += 1; return ["python3", "rogue.py", "--loop"] },
                    folder: { _ in NSHomeDirectory() + "/work" },
                    parent: { _ in "bash: run.sh (pid 10)" })
        reads += n
    }

    func testRecordsAHeavyProcessOnceAndKeepsItAfterItEnds() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("heavy-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let log = HeavyLog(fileURL: url)
        var reads = 0
        let light = ProcessSample(pid: 20, uid: 501, cpu: 5, path: py, rssKB: 1000, ppid: 10)
        observe(log, [light], at: 1000, reads: &reads)
        XCTAssertTrue(log.records.isEmpty, "light processes are not kept")

        let heavy = ProcessSample(pid: 20, uid: 501, cpu: 80, path: py, rssKB: 3 << 20, ppid: 10)
        observe(log, [heavy], at: 1005, reads: &reads)
        observe(log, [ProcessSample(pid: 20, uid: 501, cpu: 200, path: py, rssKB: 4 << 20, ppid: 10)], at: 1010, reads: &reads)
        XCTAssertEqual(reads, 1, "identity is read once")
        var r = try XCTUnwrap(log.records.first)
        XCTAssertEqual(r.command, "python3 rogue.py --loop")
        XCTAssertEqual(r.folder, "~/work")
        XCTAssertEqual(r.parent, "bash: run.sh (pid 10)")
        XCTAssertEqual(r.peakCPU, 200)
        XCTAssertEqual(r.peakKB, 4 << 20)
        XCTAssertNil(r.ended)

        observe(log, [], at: 1015, reads: &reads)
        r = try XCTUnwrap(log.records.first)
        XCTAssertEqual(r.ended, Date(timeIntervalSince1970: 1010))
        log.save()
        XCTAssertEqual(HeavyLog(fileURL: url).records, log.records, "kept across restarts")
    }

    func testAPidReusedByAnotherProgramIsANewRecord() {
        let log = HeavyLog(fileURL: nil)
        var reads = 0
        observe(log, [ProcessSample(pid: 30, uid: 501, cpu: 90, path: py)], at: 0, reads: &reads)
        observe(log, [ProcessSample(pid: 30, uid: 501, cpu: 90, path: "/usr/bin/other")], at: 5, reads: &reads)
        XCTAssertEqual(log.records.count, 2)
        XCTAssertNotNil(log.records[0].ended)
        XCTAssertNil(log.records[1].ended)
    }

    func testOneRunningAtQuitCarriesOnOrEndsAtTheFirstSample() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("heavy-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let log = HeavyLog(fileURL: url)
        var reads = 0
        observe(log, [ProcessSample(pid: 40, uid: 501, cpu: 90, path: py)], at: 0, reads: &reads)
        log.save()
        let still = HeavyLog(fileURL: url)
        observe(still, [ProcessSample(pid: 40, uid: 501, cpu: 10, path: py)], at: 100, reads: &reads)
        XCTAssertEqual(still.records.count, 1)
        XCTAssertNil(still.records[0].ended)
        let gone = HeavyLog(fileURL: url)
        observe(gone, [], at: 100, reads: &reads)
        XCTAssertEqual(gone.records[0].ended, Date(timeIntervalSince1970: 0))
    }
}
