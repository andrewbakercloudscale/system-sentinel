import AppKit
import SentinelCore
import SwiftUI

/// `--snapshot DIR --live SECONDS`: the real window, live, for a while. It shows each tab in
/// turn while the app samples as usual, then exits 0 if nothing waited on a command from the
/// main thread, 1 if something did, and writes what it found to DIR/live.txt.
/// Snapshots draw each screen once, in one pass, so they cannot see the 1.0.3 blank Processes
/// tab: that needed a sample arriving while the window was up. This can.
@MainActor
enum LiveTest {
    static func run(_ model: Model, seconds: Double, into dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // `--live-tab settings` stays on one tab: for timing a single screen.
        let only = Model.argument("--live-tab").flatMap { n in Tab.allCases.first { "\($0)".lowercased() == n.lowercased() } }
        let tabs = only.map { [$0] } ?? Tab.allCases
        let win = NSWindow(contentRect: NSRect(x: 80, y: 80, width: MenuView.width, height: 820),
                           styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.title = "System Sentinel live test"
        win.isReleasedWhenClosed = false
        var shown = 0
        func show(_ i: Int) {
            // Swapping the content lets the window take each tab's own size and drift; keep it put.
            let frame = win.frame
            win.contentView = NSHostingView(rootView: MenuView(model: model, tab: tabs[i % tabs.count], inWindow: true))
            if shown > 0 { win.setFrame(frame, display: true) }
            shown += 1
        }
        show(0)
        // Centred on the screen in use, not 80 points from the bottom left corner, where it
        // half hid behind the left edge and other windows during every release.
        win.setContentSize(NSSize(width: MenuView.width, height: min(820, (NSScreen.main?.visibleFrame.height ?? 900) - 60)))
        win.center()
        win.orderFrontRegardless()
        // Timing one screen: in front and active, as when someone is using it (animations run).
        if only != nil { NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil) }
        let step = max(1, seconds / Double(tabs.count * 2))
        var i = 0
        if only == nil {
            Timer.scheduledTimer(withTimeInterval: step, repeats: true) { _ in
                MainActor.assumeIsolated { i += 1; show(i) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            let waits = MainThreadWait.violations
            let lines = ["Live test: \(Int(seconds)) s, \(shown) tab views across \(tabs.count) tabs, \(waits.count) wait(s) on the main thread"]
                + Dictionary(waits.map { ($0, 1) }, uniquingKeysWith: +).sorted { $0.value > $1.value }.map { "  \($0.value)x \($0.key)" }
            let text = lines.joined(separator: "\n") + "\n"
            try? text.write(toFile: (dir as NSString).appendingPathComponent("live.txt"), atomically: true, encoding: .utf8)
            FileHandle.standardError.write(Data(text.utf8))
            exit(waits.isEmpty ? 0 : 1)
        }
    }
}
