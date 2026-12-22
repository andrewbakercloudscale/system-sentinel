import XCTest
@testable import SentinelCore

final class CheckupTests: XCTestCase {
    func testSecurityToolOutput() {
        XCTAssertEqual(CheckParse.fileVaultOn("FileVault is On."), true)
        XCTAssertEqual(CheckParse.fileVaultOn("FileVault is Off."), false)
        XCTAssertEqual(CheckParse.firewallOn("Firewall is disabled. (State = 0)"), false)
        XCTAssertEqual(CheckParse.firewallOn("Firewall is enabled. (State = 1)"), true)
        XCTAssertEqual(CheckParse.stealthOn("Firewall stealth mode is off"), false)
        XCTAssertEqual(CheckParse.gatekeeperOn("assessments enabled"), true)
        XCTAssertEqual(CheckParse.sipOn("System Integrity Protection status: enabled."), true)
        XCTAssertEqual(CheckParse.sipOn("System Integrity Protection status: disabled."), false)
    }

    func testPendingUpdates() {
        let s = """
        Software Update Tool

        Finding available software
        Software Update found the following new or updated software:
        * Label: macOS Tahoe 26.6-25G40
        \tTitle: macOS Tahoe 26.6, Version: 26.6, Size: 2048000KiB, Recommended: YES, Action: restart,
        * Label: Safari26.1
        \tTitle: Safari, Version: 26.1, Size: 200000KiB, Recommended: YES,
        """
        XCTAssertEqual(CheckParse.pendingUpdates(s), ["macOS Tahoe 26.6", "Safari"])
        XCTAssertEqual(CheckParse.pendingUpdates("No new software available."), [])
        XCTAssertEqual(CheckParse.pendingUpdates(answer: "No new software available."), [])
        XCTAssertEqual(CheckParse.pendingUpdates(answer: s), ["macOS Tahoe 26.6", "Safari"])
        // Stopped or offline: no answer, never "up to date".
        XCTAssertNil(CheckParse.pendingUpdates(answer: "Software Update Tool\n\nFinding available software\n"))
        XCTAssertNil(CheckParse.pendingUpdates(answer: ""))
    }

    let netstat = """
    Active Internet connections (including servers)
    Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)          rxbytes      txbytes  rhiwat  shiwat          process:pid    state  options
    tcp4       0      0  127.0.0.1.631          *.*                    LISTEN                 0            0  131072  131072            cupsd:23481  00080 00000006
    tcp46      0      0  *.22                   *.*                    LISTEN                 0            0  131072  131072            launchd:1    00100 00000006
    tcp46      0      0  *.59188                *.*                    LISTEN                 0            0  131072  131072         rapportd:771    00100 00000006
    tcp4       0      0  192.168.1.5.50123      93.184.216.34.80       ESTABLISHED       100          200  131072  131072  com.docker.backend:812    00100 00000006
    tcp4       0      0  192.168.1.5.50124      17.253.1.1.443         ESTABLISHED       100          200  131072  131072           Safari:900    00100 00000006
    """

    func testListenersAndClearText() {
        let l = CheckParse.listeners(netstat)
        XCTAssertEqual(l.count, 3)
        XCTAssertEqual(l.first { $0.port == 631 }?.exposed, false)
        XCTAssertEqual(l.first { $0.port == 22 }?.exposed, true)
        XCTAssertEqual(l.first { $0.port == 22 }?.process, "launchd")
        let c = CheckParse.clearText(netstat)
        XCTAssertEqual(c, [CheckParse.Connection(process: "com.docker.backend", remote: "93.184.216.34", port: 80)])
    }

    func testRiskHeuristics() {
        XCTAssertEqual(CheckParse.remoteTool("/Applications/AnyDesk.app/Contents/MacOS/AnyDesk"), "AnyDesk")
        XCTAssertNil(CheckParse.remoteTool("/Applications/Safari.app/Contents/MacOS/Safari"))
        XCTAssertNil(CheckParse.remoteTool("/System/Library/PrivateFrameworks/CoreParsec.framework/parsecd"), "Apple's Siri suggestions daemon")
        XCTAssertNil(CheckParse.remoteTool("/System/Library/PrivateFrameworks/CoreParsec.framework/parsec-fbf"))
        XCTAssertEqual(CheckParse.remoteTool("/Applications/Parsec.app/Contents/MacOS/parsecd"), "Parsec")
        XCTAssertEqual(CheckParse.remoteTool("/usr/local/bin/cloudflared"), "Cloudflare tunnel")
        let home = "/Users/a"
        XCTAssertTrue(CheckParse.oddLocation("/tmp/x", home: home))
        XCTAssertTrue(CheckParse.oddLocation("/Users/a/Downloads/run", home: home))
        XCTAssertTrue(CheckParse.oddLocation("/Users/a/.hidden/agent", home: home))
        XCTAssertFalse(CheckParse.oddLocation("/Users/a/.cargo/bin/rg", home: home))
        XCTAssertFalse(CheckParse.oddLocation("/Applications/X.app/Contents/MacOS/X", home: home))
        XCTAssertEqual(CheckParse.weakTransport(["NSAppTransportSecurity": ["NSAllowsArbitraryLoads": true]]), "allows unencrypted HTTP to any site")
        XCTAssertEqual(CheckParse.weakTransport(["NSAppTransportSecurity": ["NSExceptionDomains": ["old.example.com": ["NSExceptionMinimumTLSVersion": "TLSv1.0"]]]]),
                       "accepts TLS 1.0/1.1 for old.example.com")
        XCTAssertNil(CheckParse.weakTransport([:]))
        XCTAssertEqual(CheckParse.launchItem(["Label": "x", "ProgramArguments": ["/bin/a", "-b"]]).program, "/bin/a")
    }

    func testBrewOutdatedAndCaskTargets() {
        let o = CheckParse.brewOutdated(#"{"formulae":[{"name":"abseil","installed_versions":["1","2"],"current_version":"3"}],"casks":[{"name":"alt-tab"}]}"#)!
        XCTAssertEqual(o.formulae.map(\.name), ["abseil"])
        XCTAssertEqual(o.formulae.first?.installed, "2")
        XCTAssertEqual(o.casks, ["alt-tab"])
        XCTAssertNil(CheckParse.brewOutdated("Error: no network"))
        let info = #"{"casks":[{"artifacts":[{"uninstall":[{"quit":"x"}]},{"app":["AltTab.app"],"target":"/Applications/AltTab.app"},{"zap":[{"trash":["~/x"]}]}]},{"artifacts":[{"app":["Foo.app"]},{"font":["a.ttf"],"target":"/Users/a/Library/Fonts/a.ttf"}]}]}"#
        XCTAssertEqual(CheckParse.caskTargets(info), ["/Applications/AltTab.app", "/Applications/Foo.app", "/Users/a/Library/Fonts/a.ttf"])
    }

    func testRemoveSystemItems() {
        let items = CheckParse.removeSystemItems(plists: ["/Library/LaunchDaemons/com.microsoft.OneDriveStandaloneUpdater.plist",
                                                          "/Library/LaunchAgents/com.microsoft.SyncReporter.plist"], uid: 501)
        XCTAssertEqual(items, [
            RootStaging.Item(stop: "/bin/launchctl bootout system '/Library/LaunchDaemons/com.microsoft.OneDriveStandaloneUpdater.plist'",
                             plist: "/Library/LaunchDaemons/com.microsoft.OneDriveStandaloneUpdater.plist"),
            RootStaging.Item(stop: "/bin/launchctl bootout gui/501 '/Library/LaunchAgents/com.microsoft.SyncReporter.plist'",
                             plist: "/Library/LaunchAgents/com.microsoft.SyncReporter.plist"),
        ])
        // Anything that could break out of the quoting, or reach outside the two folders, refuses the lot.
        let ok = "/Library/LaunchAgents/a.plist"
        for bad in ["/Library/LaunchAgents/a'b.plist", "/Library/LaunchAgents/a\"b.plist", "/Library/LaunchAgents/a b.plist",
                    "/Library/LaunchAgents/a.plist\n", "/Library/LaunchAgents/../LaunchDaemons/a.plist", "/Library/LaunchAgents/sub/a.plist",
                    "/System/Library/LaunchDaemons/a.plist", "/Library/LaunchAgents/a.txt", "/Library/LaunchAgents/.plist", "/Library/LaunchAgents/$(x).plist"] {
            XCTAssertNil(CheckParse.removeSystemItems(plists: [ok, bad], uid: 501), bad)
        }
        XCTAssertNil(CheckParse.removeSystemItems(plists: [], uid: 501))
    }

    /// Root never writes into a folder the user owns: it moves into a folder mktemp makes for it.
    func testRootStagingCommand() {
        let cmd = RootStaging.command([RootStaging.Item(stop: "/bin/launchctl bootout 'system/it'\\''s'", plist: "/Library/LaunchDaemons/it's.plist")], uid: 501)
        XCTAssertEqual(cmd, "f=0; d=$(/usr/bin/mktemp -d /private/tmp/systemsentinel-items.XXXXXXXX) || exit 1; "
            + "/bin/launchctl bootout 'system/it'\\''s' 2>/dev/null; /bin/mkdir \"$d/0\" && /bin/mv -f '/Library/LaunchDaemons/it'\\''s.plist' \"$d/0/\"'it'\\''s.plist' || f=1; "
            + "/usr/sbin/chown -R -h 501 \"$d\"; echo \"$d $f\"")
        XCTAssertFalse(cmd.contains("/var/folders"))
        XCTAssertFalse(cmd.contains(".Trash"))
        // The AppleScript string escapes backslash before quote.
        XCTAssertEqual(RootStaging.appleScript(#"a "b" \c"#), #"do shell script "a \"b\" \\c" with administrator privileges"#)
    }

    func testRootStagingParse() {
        XCTAssertEqual(RootStaging.parse("/private/tmp/systemsentinel-items.Ab12Cd34 0\n")?.folder, "/private/tmp/systemsentinel-items.Ab12Cd34")
        XCTAssertEqual(RootStaging.parse("/private/tmp/systemsentinel-items.Ab12Cd34 1")?.anyFailed, true)
        for bad in ["", "/tmp/x 0", "/private/tmp/systemsentinel-items.Ab12Cd34", "/private/tmp/systemsentinel-items.../../etc 0",
                    "/Users/me/systemsentinel-items.Ab12Cd34 0", "/private/tmp/systemsentinel-items.Ab12Cd34 0\nmore"] {
            XCTAssertNil(RootStaging.parse(bad), bad)
        }
    }

    /// The user-side half refuses a link, so a swapped folder cannot point the Trash elsewhere.
    func testTrashAllRefusesLinks() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("rs-\(UUID().uuidString)")
        try fm.createDirectory(at: base.appendingPathComponent("real/0"), withIntermediateDirectories: true)
        try "x".write(to: base.appendingPathComponent("real/0/a.plist"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("link").path, withDestinationPath: base.appendingPathComponent("real").path)
        let r = RootStaging.trashAll(base.appendingPathComponent("link").path)
        XCTAssertEqual(r.moved + r.stuck, 0)
        XCTAssertTrue(fm.fileExists(atPath: base.appendingPathComponent("real/0/a.plist").path))
        try fm.removeItem(at: base)
    }

    func testNetworkAndSystemParsers() {
        let ping = """
        5 packets transmitted, 4 packets received, 20.0% packet loss
        round-trip min/avg/max/stddev = 10.1/12.5/20.3/3.2 ms
        """
        XCTAssertEqual(CheckParse.ping(ping)?.loss, 20)
        XCTAssertEqual(CheckParse.ping(ping)?.avg, 12.5)
        XCTAssertEqual(CheckParse.ping("2 packets transmitted, 0 packets received, 100.0% packet loss")?.loss, 100)
        let route = "   route to: default\ndestination: default\n    gateway: 192.168.1.1\n  interface: en0\n"
        XCTAssertEqual(CheckParse.defaultRoute(route).gateway, "192.168.1.1")
        XCTAssertEqual(CheckParse.defaultRoute(route).interface, "en0")
        XCTAssertEqual(CheckParse.mtu("en0: flags=8863<UP,BROADCAST> mtu 1500\n\tether 00:00"), 1500)
        XCTAssertEqual(CheckParse.clockOffset("+0.012345 +/- 0.010 time.apple.com 17.253.1.1"), 0.012345)
        XCTAssertEqual(CheckParse.spotlightOn("/:\n\tIndexing enabled. "), true)
        let d = CheckParse.backupDate("/Volumes/Backup/Backups.backupdb/Mac/2026-10-17-093012")
        XCTAssertNotNil(d)
        let now = Date()
        let c = CheckParse.crashCounts([("Slack-2026-10-18-110706.ips", now), ("Slack-2026-10-17-110706.ips", now),
                                        ("panic-full-2026-10-17-110706.ips", now), ("Old-2025-01-01-000000.ips", now.addingTimeInterval(-90 * 86_400))],
                                       since: now.addingTimeInterval(-7 * 86_400))
        XCTAssertEqual(c.first?.process, "Slack")
        XCTAssertEqual(c.first?.count, 2)
        XCTAssertEqual(c.count, 1)
    }

    func testCrashesInOneOldBurstAreHistoryNotAWarning() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let burst = (0..<8).map { now.addingTimeInterval(-86_400 - Double($0) * 15) }
        let c = CheckParse.crashCheck([.init(process: "swift-frontend", dates: burst, bundleID: nil)], reports: "/r", now: now)
        XCTAssertEqual(c?.status, .info)
        XCTAssertTrue(c?.detail.contains("none since") ?? false, c?.detail ?? "")
        XCTAssertEqual(c?.steps.count, 1)
        XCTAssertEqual(c?.subject, "swift-frontend")
    }

    func testACommandLineProgramStillCrashingIsNotToldToReinstall() {
        let now = Date()
        let recent = [now.addingTimeInterval(-600), now.addingTimeInterval(-3 * 86_400), now.addingTimeInterval(-5 * 86_400)]
        let tool = CheckParse.crashCheck([.init(process: "zsp", dates: recent, bundleID: nil)], reports: "/r", now: now)
        XCTAssertEqual(tool?.status, .warning)
        XCTAssertTrue(tool?.steps.first?.contains("command-line program") ?? false)
        let app = CheckParse.crashCheck([.init(process: "Slack", dates: recent, bundleID: "com.tinyspeck.slackmacgap")], reports: "/r", now: now)
        XCTAssertEqual(app?.steps.first, "Update the app.")
        XCTAssertNil(CheckParse.crashCheck([.init(process: "x", dates: [now, now], bundleID: nil)], reports: "/r", now: now), "two is not a pattern")
    }

    func testKillsAndBlockedLaunchesAreNotCrashes() {
        let head = #"{"app_name":"SystemSentinel"}"# + "\n{\n  \"procName\" : \"SystemSentinel\",\n"
        XCTAssertTrue(CheckParse.notACrash(head + #"  "termination" : {"flags":0,"code":11,"namespace":"SIGNAL","indicator":"Segmentation fault: 11","byProc":"zsh","byPid":25385},"#))
        XCTAssertTrue(CheckParse.notACrash(head + #"  "termination" : {"flags":66,"code":4,"namespace":"CODESIGNING","indicator":"Launch Constraint Violation"},"#))
        XCTAssertFalse(CheckParse.notACrash(head + #"  "termination" : {"flags":0,"code":6,"namespace":"SIGNAL","indicator":"Abort trap: 6","byProc":"SystemSentinel","byPid":28305},"#))
        XCTAssertFalse(CheckParse.notACrash(head + #"  "termination" : {"flags":0,"code":11,"namespace":"SIGNAL","indicator":"Segmentation fault: 11"},"#))
        XCTAssertFalse(CheckParse.notACrash("Process: Old\nException Type: EXC_BAD_ACCESS"))
        let now = Date()
        XCTAssertTrue(CheckParse.crashCounts([("ExcUserFault_secinitd-2026-11-14-102016.ips", now)], since: now.addingTimeInterval(-60)).isEmpty)
    }

    func testReadsTheBundleIDFromACrashReportHeader() {
        XCTAssertNil(CheckParse.crashBundleID(#"{"app_name":"swift-frontend","bundleID":"","name":"swift-frontend"}"# + "\n{"))
        XCTAssertEqual(CheckParse.crashBundleID(#"{"app_name":"Slack","bundleID":"com.tinyspeck.slackmacgap"}"# + "\n{"), "com.tinyspeck.slackmacgap")
    }
}
