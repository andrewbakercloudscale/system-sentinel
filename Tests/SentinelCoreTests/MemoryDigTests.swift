import Foundation
import XCTest
@testable import SentinelCore

final class MemoryDigTests: XCTestCase {
    let GB: UInt64 = 1 << 30
    let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/159.0.8154.59/Helpers/Google Chrome Helper (Aperitif Renderer).app/Contents/MacOS/Google Chrome Helper (Aperitif Renderer)"

    func testChromeRendererNamesOldAndNew() {
        XCTAssertTrue(ProcessSample.isChromeRenderer(path: helper))
        XCTAssertTrue(ProcessSample.isChromeRenderer(path: "/x/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"))
        XCTAssertFalse(ProcessSample.isChromeRenderer(path: "/x/Google Chrome Helper (GPU).app/Contents/MacOS/Google Chrome Helper (GPU)"))
    }

    func testRoles() {
        XCTAssertEqual(MemoryDig.role(path: helper, args: [helper, "--type=renderer"]), .chromeTab)
        XCTAssertEqual(MemoryDig.role(path: helper, args: ["--type=renderer", "--extension-process"]), .chromeExtension)
        XCTAssertEqual(MemoryDig.role(path: helper, args: ["--type=renderer", "--top-chrome-webui"]), .chromeUI)
        XCTAssertEqual(MemoryDig.role(path: "/A/Google Chrome Helper (GPU)", args: ["--type=gpu-process"]), .chromeGraphics)
        XCTAssertEqual(MemoryDig.role(path: "/A/Google Chrome Helper", args: ["--type=utility", "--utility-sub-type=network.mojom.NetworkService"]), .chromeService("network"))
        XCTAssertEqual(MemoryDig.role(path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", args: []), .chrome)
        XCTAssertEqual(MemoryDig.role(path: helper, args: []), .chromeTab, "no arguments readable: the name still says renderer")
        if case .script(let i, _) = MemoryDig.role(path: "/opt/homebrew/bin/node", args: ["node", "test/flood.test.js"]) { XCTAssertEqual(i, "node") } else { XCTFail() }
        XCTAssertEqual(MemoryDig.role(path: "/Applications/Slack.app/Contents/MacOS/Slack", args: []), .app("Slack"))
    }

    func testParseNamesChromeJavaScript() throws {
        let json = """
        {"processes":[{"pid":4447,"footprint":2576980377,"auxiliary":{"phys_footprint_peak":3000000000},
         "categories":{"App-Specific Tag 16":{"dirty":2360000000,"swapped":2272000000},
                       "App-Specific Tag 14":{"dirty":197000000,"swapped":10000000},
                       "MALLOC_SMALL":{"dirty":20000000,"swapped":0},
                       "Stack":{"dirty":0,"swapped":0}}}]}
        """
        let f = try XCTUnwrap(MemoryDig.parse(Data(json.utf8), pid: 4447, role: .chromeTab))
        XCTAssertEqual(f.total, 2576980377)
        XCTAssertEqual(f.peak, 3000000000)
        XCTAssertEqual(f.parts.first?.name, "JavaScript")
        XCTAssertEqual(f.parts.first?.away, 2272000000)
        XCTAssertEqual(f.parts.map(\.name).contains("Page content"), true)

        let r = MemoryDig.report(name: "Google Chrome", pid: 4447, role: .chromeTab, footprint: f, rssBytes: 0, cpu: 0,
                                 started: Date(timeIntervalSinceNow: -3 * 86_400), folder: "")
        XCTAssertTrue(r.headline.contains("JavaScript"), r.headline)
        XCTAssertTrue(r.likely.contains("not a certainty"))
        XCTAssertTrue(r.likely.contains("idle"))
        XCTAssertTrue(r.steps.contains { $0.contains("4447") })
        XCTAssertNil(MemoryDig.parse(Data("{}".utf8), pid: 1, role: .chromeTab))
    }

    func testTopKeepsFiveAndAddsUpTheRest() {
        let parts = (1...8).map { MemoryDig.Part(name: "p\($0)", what: "", bytes: UInt64($0) * 10, away: 0) }
        let t = MemoryDig.top(parts)
        XCTAssertEqual(t.count, 5)
        XCTAssertEqual(t.map(\.name), ["p8", "p7", "p6", "p5", "Other"])
        XCTAssertEqual(t.last?.bytes, 10 + 20 + 30 + 40)
    }

    func testSpikeFindsAScriptThatShotUpAndEnded() {
        let now = Date(timeIntervalSince1970: 100_000)
        func p(_ min: Int, _ flood: UInt64?) -> MemoryHistory.Point {
            var apps = [MemoryHistory.App(key: "chrome", name: "Chrome", bytes: 3 * GB, outOfRAM: 0)]
            if let flood { apps.append(.init(key: "job:flood.test.js", name: "flood.test.js", bytes: flood, outOfRAM: flood / 2)) }
            return MemoryHistory.Point(t: 90_000 + min * 60, used: 0, compressed: 0, swap: 0, pressure: 1, apps: apps)
        }
        let points = [p(0, nil), p(1, 91 * GB), p(2, 206 * GB), p(3, 315 * GB), p(4, nil), p(5, nil)]
        let s = MemoryAnalysis.spikes(points, ram: 32 * GB, at: now)
        XCTAssertEqual(s.map(\.key), ["job:flood.test.js"])
        XCTAssertEqual(s.first?.peak, 315 * GB)
        XCTAssertEqual(s.first?.from, 91 * GB)
        XCTAssertEqual(s.first?.running, false)

        let m = MemoryStatus(pressure: .normal, total: 32 * GB, used: 20 * GB, compressed: 0, swapUsed: 0, swapTotal: 0)
        let i = MemoryAnalysis.insights(points: points, current: m, uptime: nil, at: now).first { $0.id == "mem-spike-job:flood.test.js" }
        XCTAssertNotNil(i)
        XCTAssertTrue(i?.title.contains("315") ?? false, i?.title ?? "")
        XCTAssertTrue(i?.why?.contains("run out of application memory") ?? false)
        XCTAssertEqual(i?.tone, .warning, "it ended: not critical")

        // Steady apps are not spikes.
        XCTAssertTrue(MemoryAnalysis.spikes([p(0, 20 * GB), p(5, 21 * GB)], ram: 32 * GB, at: now).isEmpty)
        // Outside the day: not reported.
        XCTAssertTrue(MemoryAnalysis.spikes(points, ram: 32 * GB, at: now.addingTimeInterval(86_400)).isEmpty)
    }

    func testRunawayUsesFootprintWhenGiven() {
        var w = MemoryRunaway()
        let t0 = Date(timeIntervalSince1970: 1000)
        let gb = 1 << 20
        let s = ProcessSample(pid: 9, uid: 501, cpu: 90, path: "/opt/homebrew/bin/node", rssKB: gb)
        var held = 2 * gb
        XCTAssertTrue(w.check([s], at: t0, growKB: 2 * gb) { _ in held }.isEmpty)
        held = 90 * gb
        let a = w.check([s], at: t0 + 60, growKB: 2 * gb) { _ in held }
        XCTAssertEqual(a.count, 1, "resident stayed at 1 GB; the footprint grew 88 GB")
        XCTAssertEqual(a.first?.nowKB, 90 * gb)
    }

    func testExtensionsParse() throws {
        let id1 = String(repeating: "a", count: 32), id2 = String(repeating: "b", count: 32), id3 = String(repeating: "c", count: 32)
        let json = """
        {"extensions":{"settings":{
          "\(id1)":{"location":1,"manifest":{"name":"Ad Blocker","version":"4.1","content_scripts":[{"matches":["<all_urls>"]}],"background":{"service_worker":"bg.js"}}},
          "\(id2)":{"location":7,"disable_reasons":[],"manifest":{"name":"Company DLP","version":"1","host_permissions":["https://*/*"]}}, 
          "\(id3)":{"location":1,"disable_reasons":[1],"manifest":{"name":"Scripts","version":"5"}},
          "\(String(repeating: "d", count: 32))":{"location":5,"manifest":{"name":"Built in"}},
          "not-an-id":{"location":1,"manifest":{"name":"Bad"}}}}}
        """
        let e = ChromeExtensions.parse(Data(json.utf8))
        XCTAssertEqual(Set(e.map(\.name)), ["Ad Blocker", "Company DLP", "Scripts"])
        let ad = try XCTUnwrap(e.first { $0.id == id1 })
        XCTAssertTrue(ad.enabled && ad.everySite && ad.background)
        XCTAssertEqual(ad.source, .you)
        XCTAssertEqual(e.first { $0.id == id2 }?.source, .company)
        XCTAssertEqual(e.first { $0.id == id2 }?.everySite, true)
        XCTAssertEqual(e.first { $0.id == id3 }?.enabled, false)
        XCTAssertTrue(ChromeExtensions.isID(id1))
        XCTAssertFalse(ChromeExtensions.isID("\"; do shell script \"x"))
    }
}
