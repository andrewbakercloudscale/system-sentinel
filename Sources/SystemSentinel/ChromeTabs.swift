import AppKit
import ApplicationServices
import Foundation
import SentinelCore

/// One open Chrome tab.
struct ChromeTab: Identifiable, Equatable {
    let windowID: String
    let tabID: String
    let title: String
    let url: String
    let active: Bool
    var id: String { "\(windowID)/\(tabID)" }
    var host: String { URL(string: url)?.host ?? url }
}

/// Chrome tab control over AppleScript: list, bring to front, close one tab.
///
/// WHY NOT BY PID: Chrome does not publish which tab a renderer process serves, outside
/// its own Task Manager. So a renderer row offers the tab list (show it, close just that
/// one) and a shortcut to Chrome's Task Manager, which does show the mapping.
/// The first use asks macOS for permission to control Chrome.
@MainActor
enum ChromeTabs {
    static let app = "Google Chrome"

    static var isRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty == false
    }

    static func list() -> Result<[ChromeTab], ChromeError> {
        let script = """
        set out to ""
        tell application "\(app)"
            repeat with w in windows
                set wid to id of w
                set aid to id of active tab of w
                repeat with t in tabs of w
                    set out to out & wid & tab & (id of t) & tab & (id of t is aid) & tab & (title of t) & tab & (URL of t) & linefeed
                end repeat
            end repeat
        end tell
        return out
        """
        switch run(script) {
        case .failure(let e): return .failure(e)
        case .success(let text):
            let tabs = text.split(separator: "\n").compactMap { line -> ChromeTab? in
                let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                // Ids go back into AppleScript source, so only plain numbers are accepted.
                guard f.count >= 5, Int(f[0]) != nil, Int(f[1]) != nil else { return nil }
                return ChromeTab(windowID: f[0], tabID: f[1], title: f[3].isEmpty ? f[4] : f[3], url: f[4], active: f[2] == "true")
            }
            return .success(tabs)
        }
    }

    /// Raises the tab's window and selects the tab, so the owner sees it before closing it.
    static func show(_ t: ChromeTab) -> Result<Void, ChromeError> {
        let script = """
        tell application "\(app)"
            set w to (first window whose id is \(t.windowID))
            set i to 0
            repeat with x in tabs of w
                set i to i + 1
                if id of x is \(t.tabID) then exit repeat
            end repeat
            set active tab index of w to i
            set index of w to 1
            activate
        end tell
        """
        return run(script).map { _ in () }
    }

    /// Closes that one tab. Chrome and every other tab keep running.
    static func close(_ t: ChromeTab) -> Result<Void, ChromeError> {
        let script = """
        tell application "\(app)"
            close (first tab of (first window whose id is \(t.windowID)) whose id is \(t.tabID))
        end tell
        """
        return run(script).map { _ in () }
    }

    /// Opens Chrome's own Task Manager (Window > Task Manager), which maps processes to tabs.
    static func openTaskManager() -> Result<Void, ChromeError> {
        let script = """
        tell application "\(app)" to activate
        tell application "System Events" to tell process "\(app)"
            click menu item "Task Manager" of menu "Window" of menu bar 1
        end tell
        """
        return run(script).map { _ in () }
    }

    /// Opens Chrome's Extensions page in a new tab: at one extension (its Details, with the
    /// on/off switch and Remove) when `id` is given, else the whole list.
    static func manageExtensions(id: String? = nil) -> Result<Void, ChromeError> {
        // Only a well-formed id goes into the script.
        let url = id.map { ChromeExtensions.isID($0) ? "chrome://extensions/?id=\($0)" : "chrome://extensions/" } ?? "chrome://extensions/"
        return open(url)
    }

    /// Opens Chrome's Performance settings: Memory Saver, how hard it works, and the sites it
    /// must always keep active. Chrome gives other apps no way to change these itself.
    static func openPerformanceSettings() -> Result<Void, ChromeError> { open("chrome://settings/performance") }

    /// Opens one of Chrome's own pages in a new tab. Only fixed addresses come here.
    private static func open(_ url: String) -> Result<Void, ChromeError> {
        let script = """
        tell application "\(app)"
            activate
            if (count of windows) = 0 then make new window
            tell front window to make new tab with properties {URL:"\(url)"}
        end tell
        """
        return run(script).map { _ in () }
    }

    /// Reads Chrome's Task Manager through Accessibility: which tab or add-on each process
    /// serves, and its memory. Opens the Task Manager behind other windows (Chrome is not
    /// brought forward) and closes it again, unless it was already open.
    static func readTaskManager() async -> Result<[ChromeTasks.Task], ChromeError> {
        // Your own Chrome, started from the Dock or Finder: not one a tool such as an AI agent's
        // browser (chrome-devtools-mcp, Puppeteer) started for itself, which has the same name.
        let all = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
        guard let chrome = all.first(where: { ProcessDetail.parent($0.processIdentifier) == 1 }) ?? all.first else {
            return .failure(.message("Chrome is not running."))
        }
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(prompt) else {
            return .failure(.message("Allow System Sentinel in System Settings > Privacy & Security > Accessibility, then try again. Chrome only shows which tab uses what in its own Task Manager, and this reads it."))
        }
        let app = AXUIElementCreateApplication(chrome.processIdentifier)
        let wasOpen = taskWindow(app) != nil
        if !wasOpen {
            guard let item = taskManagerMenuItem(app) else { return .failure(.message("Chrome's Window menu has no Task Manager.")) }
            AXUIElementPerformAction(item, kAXPressAction as CFString)
        }
        var rows: [[String]] = []
        // The window comes at once; Chrome fills in the memory figures within a second or two.
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            guard let w = taskWindow(app), let table = find(w, role: "AXTable") else { continue }
            rows = children(table).filter { string($0, kAXRoleAttribute) == "AXRow" }.map { r in children(r).map { string($0, kAXTitleAttribute) ?? "" } }
            let tasks = ChromeTasks.parse(rows: rows)
            if !tasks.isEmpty, tasks.filter({ $0.kind != .other }).allSatisfy({ $0.bytes != nil }) { break }
        }
        if !wasOpen, let w = taskWindow(app), let close = attribute(w, kAXCloseButtonAttribute) {
            AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString)
        }
        let tasks = ChromeTasks.parse(rows: rows)
        return tasks.isEmpty ? .failure(.message("Chrome's Task Manager showed nothing to read.")) : .success(tasks)
    }

    /// Closes the first tab with this title (from the Task Manager, which has titles, not ids).
    static func close(title: String) -> Result<Void, ChromeError> {
        guard case .success(let tabs) = list(), let t = tabs.first(where: { $0.title == title }) else {
            return .failure(.message("That tab is no longer open."))
        }
        return close(t)
    }

    static func show(title: String) -> Result<Void, ChromeError> {
        guard case .success(let tabs) = list(), let t = tabs.first(where: { $0.title == title }) else {
            return .failure(.message("That tab is no longer open."))
        }
        return show(t)
    }

    /// Chrome's Memory Saver setting, read from its files (not changed).
    static func memorySaver() -> ChromeTasks.MemorySaver? {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome")
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("Local State")),
              var saver = ChromeTasks.memorySaver(localState: data) else { return nil }
        // How hard it works is a per-profile setting: the profile used last.
        if saver.level == nil,
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let profile = (root["profile"] as? [String: Any])?["last_used"] as? String,
           let prefs = try? Data(contentsOf: dir.appendingPathComponent(profile).appendingPathComponent("Preferences")),
           let level = ChromeTasks.memorySaverLevel(preferences: prefs) {
            saver.level = level
        }
        return saver
    }

    // MARK: Accessibility helpers

    private static func attribute(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    private static func string(_ e: AXUIElement, _ name: String) -> String? { attribute(e, name) as? String }
    private static func children(_ e: AXUIElement) -> [AXUIElement] { attribute(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

    private static func taskWindow(_ app: AXUIElement) -> AXUIElement? {
        (attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).first { string($0, kAXTitleAttribute)?.lowercased() == "task manager" }
    }

    /// Window > Task Manager ("Task manager" in British English).
    private static func taskManagerMenuItem(_ app: AXUIElement) -> AXUIElement? {
        guard let bar = attribute(app, kAXMenuBarAttribute) else { return nil }
        for menu in children(bar as! AXUIElement) {
            for list in children(menu) {
                if let item = children(list).first(where: { string($0, kAXTitleAttribute)?.lowercased() == "task manager" }) { return item }
            }
        }
        return nil
    }

    private static func find(_ e: AXUIElement, role: String, depth: Int = 0) -> AXUIElement? {
        if string(e, kAXRoleAttribute) == role { return e }
        guard depth < 14 else { return nil }
        for c in children(e) { if let f = find(c, role: role, depth: depth + 1) { return f } }
        return nil
    }

    private static func run(_ source: String) -> Result<String, ChromeError> {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return .failure(.message("could not compile")) }
        let out = script.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int ?? 0
            if code == -1743 {
                return .failure(.message("Allow System Sentinel to control \(app) in System Settings > Privacy & Security > Automation."))
            }
            if code == -1719 || code == -25211 {
                return .failure(.message("Allow System Sentinel in System Settings > Privacy & Security > Accessibility to open Chrome's Task Manager."))
            }
            return .failure(.message(error[NSAppleScript.errorMessage] as? String ?? "AppleScript error \(code)"))
        }
        return .success(out.stringValue ?? "")
    }
}

enum ChromeError: Error, Equatable {
    case message(String)
    var text: String { if case .message(let m) = self { return m }; return "" }
}
