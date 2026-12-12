import XCTest
@testable import SentinelCore

final class ProcessOriginTests: XCTestCase {
    typealias L = ProcessOrigin.Link
    func l(_ pid: Int32, _ name: String, _ path: String = "") -> L { L(pid: pid, name: name, path: path, started: nil) }

    func testChainWalksToLaunchdAndStopsOnLoops() {
        let table: [Int32: (L, Int32)] = [50: (l(50, "node"), 40), 40: (l(40, "zsh"), 30), 30: (l(30, "Ghostty", "/Applications/Ghostty.app/Contents/MacOS/ghostty"), 1), 1: (l(1, "launchd"), 0)]
        XCTAssertEqual(ProcessOrigin.chain(50) { table[$0] }.map(\.pid), [50, 40, 30, 1])
        let loop: [Int32: (L, Int32)] = [5: (l(5, "a"), 6), 6: (l(6, "b"), 5)]
        XCTAssertEqual(ProcessOrigin.chain(5) { loop[$0] }.map(\.pid), [5, 6])
    }

    func testStarters() {
        let launchd = l(1, "launchd", "/sbin/launchd")
        let term = [l(50, "node"), l(40, "zsh", "/bin/zsh"), l(30, "ghostty", "/Applications/Ghostty.app/Contents/MacOS/ghostty"), launchd]
        XCTAssertEqual(ProcessOrigin.starter(chain: term, args: ["node", "x.js"], jobs: [:]), .terminal(app: "Ghostty"))
        let job = [l(60, "sync", "/opt/tool/sync"), launchd]
        XCTAssertEqual(ProcessOrigin.starter(chain: job, args: ["/opt/tool/sync", "--daemon"], jobs: ["com.x.sync": (["/opt/tool/sync", "--daemon"], "/Library/LaunchAgents/com.x.sync.plist")]),
                       .launchJob(label: "com.x.sync", plist: "/Library/LaunchAgents/com.x.sync.plist"))
        let byApp = [l(70, "helper", "/Applications/Slack.app/Contents/Frameworks/h"), l(69, "Slack", "/Applications/Slack.app/Contents/MacOS/Slack"), launchd]
        XCTAssertEqual(ProcessOrigin.starter(chain: byApp, args: [], jobs: [:]), .app(name: "Slack"))
        XCTAssertEqual(ProcessOrigin.starter(chain: [l(80, "mds", "/System/Library/mds"), launchd], args: [], jobs: [:]), .system)
        XCTAssertEqual(ProcessOrigin.starter(chain: [l(90, "rclone", "/opt/homebrew/bin/rclone"), launchd], args: [], jobs: [:]), .orphan)
    }

    func testVMKind() {
        let vz = "/System/Library/Frameworks/Virtualization.framework/Versions/A/XPCServices/com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine"
        XCTAssertEqual(ProcessOrigin.vmKind(name: "com.apple.Virtualization.VirtualMachine", path: vz, args: [], running: ["/opt/homebrew/bin/colima", "/opt/homebrew/bin/limactl"]), "Colima")
        XCTAssertEqual(ProcessOrigin.vmKind(name: "x", path: vz, args: [], running: ["/opt/homebrew/bin/limactl"], colimaHome: true), "Colima")
        XCTAssertEqual(ProcessOrigin.vmKind(name: "x", path: vz, args: [], running: ["/opt/homebrew/bin/limactl"], colimaHome: false), "Lima")
        XCTAssertEqual(ProcessOrigin.vmKind(name: "com.apple.Virtualization.VirtualMachine", path: vz, args: [], running: ["/Applications/OrbStack.app/Contents/MacOS/OrbStack"]), "OrbStack")
        XCTAssertNil(ProcessOrigin.vmKind(name: "node", path: "/opt/homebrew/bin/node", args: [], running: ["/opt/homebrew/bin/colima"]))
    }

    func testContainersBusiestFirst() {
        let ps = "abc123def456\twebdav-1\trclone/rclone\teasyftp-test\t/Users/me/proj\tUp 2 days\nfff111222333\tvalkey\tvalkey:8\tpg-proxy\t\tUp 2 days\n"
        let stats = "abc123def456\t110.52%\t16.4MiB / 2.8GiB\nfff111222333\t0.36%\t9.4MiB / 2.8GiB\n"
        let c = ProcessOrigin.containers(ps: ps, stats: stats, home: "/Users/me")
        XCTAssertEqual(c.map(\.name), ["webdav-1", "valkey"])
        XCTAssertEqual(c[0].cpu, 110.52, accuracy: 0.01)
        XCTAssertEqual(c[0].folder, "~/proj")
        XCTAssertEqual(c[0].memory, "16.4MiB")
    }

    func testNetwork() {
        let n = ProcessOrigin.network(lsof: "p12\nf5\nn*:8080\nf6\nn127.0.0.1:5000->10.0.0.2:443\nf7\nn127.0.0.1:5001->10.0.0.2:443\nf8\nn[::1]:5002->1.1.1.1:53\n")
        XCTAssertEqual(n.listening, ["8080"])
        XCTAssertEqual(n.connections, 3)
        XCTAssertEqual(n.remotes.first, "10.0.0.2")
    }

    func testRedact() {
        XCTAssertEqual(ProcessOrigin.redact(["rclone", "serve", "--pass", "hunter2", "--token=abc", "API_KEY=xyz", "https://u:pw@host/x", "--port", "80"]),
                       ["rclone", "serve", "--pass", "•••", "--token=•••", "API_KEY=•••", "https://•••@host/x", "--port", "80"])
    }
}
