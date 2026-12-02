import XCTest
@testable import SentinelCore

/// Command lines are read before the main thread gets the sample, once per pid and program.
final class RecentLoadPrefetchTests: XCTestCase {
    func testReadsBusyRuntimesAndTheirParentsOnce() {
        let py = "/usr/bin/python3"
        let samples = [
            ProcessSample(pid: 91001, uid: 501, cpu: 50, path: py, ppid: 91000),
            ProcessSample(pid: 91000, uid: 501, cpu: 0, path: py, ppid: 1),
            ProcessSample(pid: 91002, uid: 501, cpu: 0, path: py, ppid: 1),            // idle: not read
            ProcessSample(pid: 91003, uid: 501, cpu: 30, path: "/Applications/Foo.app/Contents/MacOS/Foo"),
        ]
        var reads: [Int32] = []
        let first = RecentLoad.prefetchArguments(samples) { reads.append($0); return ["python3", "job.py"] }
        XCTAssertEqual(Set(first.keys), [91001, 91000])
        XCTAssertEqual(first[91001], ["python3", "job.py"])
        _ = RecentLoad.prefetchArguments(samples) { reads.append($0); return [] }
        XCTAssertEqual(reads.sorted(), [91000, 91001], "a second sample reads nothing again")
    }
}
