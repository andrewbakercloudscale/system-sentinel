import Foundation
import XCTest

/// Buttons that change something ask first. A red button, or one named like an action that
/// removes, quits, kills or resets, must reach a confirmation in its action.
final class ConfirmGuardTests: XCTestCase {
    static let risky = try! NSRegularExpression(pattern: #"(?<![A-Za-z])(RowButton|FooterButton|Button|pill)\((title: )?"(Remove|Delete|Uninstall|Quit|Force Quit|Kill|Reset|Empty|Erase|Turn off|Disable|Clear|Revert|Restart|Set up)[^"]*""#)

    func testRiskyButtonsAskFirst() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/SystemSentinel")
        let files = try FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 30, "found the sources")
        var unasked: [String] = []
        for f in files {
            let text = try String(contentsOf: f, encoding: .utf8)
            let ns = text as NSString
            for m in Self.risky.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let action = Self.action(in: ns, from: m.range.location)
                let asks = ["Confirm.ask", "confirm", "ask(", "askApply", "askUndo"].contains { action.contains($0) }
                // Opening a page or a window changes nothing.
                let opens = action.contains("manageExtensions") || action.contains("Window.show") || action.contains(".open(")
                if !asks && !opens {
                    let line = ns.substring(to: m.range.location).components(separatedBy: "\n").count
                    unasked.append("\(f.lastPathComponent):\(line) \(ns.substring(with: m.range))")
                }
            }
        }
        XCTAssertEqual(unasked, [], "these buttons act without asking first")
    }

    /// The button's action: its trailing closure, or the `action:` argument.
    static func action(in s: NSString, from start: Int) -> String {
        let chars = Array(s.substring(from: start).prefix(4000))
        var depth = 0, i = 0
        // Past the argument list.
        while i < chars.count {
            if chars[i] == "(" { depth += 1 } else if chars[i] == ")" { depth -= 1; if depth == 0 { break } }
            i += 1
        }
        let args = String(chars[0...min(i, chars.count - 1)])
        if let r = args.range(of: "action: ") { return String(args[r.upperBound...].prefix(60)) }
        var j = i + 1
        while j < chars.count, chars[j] == " " { j += 1 }
        guard j < chars.count, chars[j] == "{" else { return args }
        depth = 0
        var k = j
        while k < chars.count {
            if chars[k] == "{" { depth += 1 } else if chars[k] == "}" { depth -= 1; if depth == 0 { break } }
            k += 1
        }
        return String(chars[j...min(k, chars.count - 1)])
    }
}
