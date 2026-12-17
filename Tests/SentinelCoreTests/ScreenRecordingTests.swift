import XCTest
@testable import SentinelCore

final class ScreenRecordingTests: XCTestCase {
    let on = "2026-12-17 09:00:00.000 Df ControlCenter[917:20b11ba] [com.apple.controlcenter:sensor-indicators] Sorted active attributions from SystemStatus update: [[scr] AltTab (com.lwouis.alt-tab-macos)]"
    let two = "2026-12-17 09:10:00.000 Df ControlCenter[917:20b11ba] [com.apple.controlcenter:sensor-indicators] Sorted active attributions from SystemStatus update: [[scr] Codex (com.openai.codex), [mic] Microsoft Teams (com.microsoft.teams2)]"
    let off = "2026-12-17 09:20:00.000 Df ControlCenter[917:20b11ba] [com.apple.controlcenter:sensor-indicators] Sorted active attributions from SystemStatus update: []"

    func testParsesEachApp() {
        XCTAssertEqual(ScreenRecording.parse(on), [SensorUse(kind: .screen, name: "AltTab", bundleID: "com.lwouis.alt-tab-macos")])
        XCTAssertEqual(ScreenRecording.parse(two)?.map(\.kind), [.screen, .microphone])
        XCTAssertEqual(ScreenRecording.parse(two)?.last?.name, "Microsoft Teams")
        XCTAssertEqual(ScreenRecording.parse(off), [])
        XCTAssertNil(ScreenRecording.parse("something else"))
    }

    func testHistoryJoinsSpellsAndSkipsScreenshots() {
        let shot = "2026-12-17 09:15:00.000 Df ControlCenter[917:1] [x] Sorted active attributions from SystemStatus update: [[scr] Screenshot (com.apple.systemuiserver)]"
        let h = ScreenRecording.history([on, two, shot, off].joined(separator: "\n"))
        XCTAssertEqual(Set(h.map(\.name)), ["AltTab", "Codex"])
        let codex = h.first { $0.name == "Codex" }!
        XCTAssertEqual(codex.to, ScreenRecording.time(shot))   // went off when the screenshot replaced it
    }

    func testRecordingNowIsAWarningWithTheReason() {
        var v = Vitals()
        v.sensorUse = ScreenRecording.parse(on)
        let c = Diagnose.checks(.blackVideo, v)
        XCTAssertEqual(c.first?.status, .warning)
        XCTAssertTrue(c.first?.title.contains("AltTab") ?? false)
        XCTAssertTrue(c.first?.why?.contains("DStv") ?? false)
        v.sensorUse = []
        XCTAssertEqual(Diagnose.checks(.blackVideo, v).first?.status, .ok)
        v.sensorUse = nil
        XCTAssertEqual(Diagnose.checks(.blackVideo, v).first?.status, .info)
    }
}
