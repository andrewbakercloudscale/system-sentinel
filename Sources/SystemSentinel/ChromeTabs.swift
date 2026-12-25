import AppKit
import ApplicationServices
import Foundation
import SentinelCore

/// One Chrome running, by its main process.
struct ChromeInstance: Identifiable, Equatable {
    let pid: Int32
    let label: String
    /// Started by you (from the Dock or Finder), not by another app.
    let own: Bool
    var id: Int32 { pid }
}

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

    // MARK: Every Chrome running

    /// Each Chrome running: yours, and any a tool started for itself (an AI agent's browser,
    /// a test runner), which have their own tabs and their own Task Manager.
    static func instances() -> [ChromeInstance] {
        let all = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
            .map(\.processIdentifier).sorted()
        let own = all.filter { ProcessDetail.parent($0) == 1 }
        return all.map { pid in
            let args = ProcessDetail.arguments(pid)
            let dir = args.first { $0.hasPrefix("--user-data-dir=") }.map { URL(fileURLWithPath: String($0.dropFirst("--user-data-dir=".count))).lastPathComponent }
            if own.contains(pid) {
                let mine = own.count == 1 || dir == nil
                return ChromeInstance(pid: pid, label: mine ? "Your Chrome" : "Chrome (\(dir!))", own: mine)
            }
            let parent = ProcessDetail.parent(pid).flatMap { pp in
                NSRunningApplication(processIdentifier: pp)?.localizedName ?? procName(pp)
            }
            return ChromeInstance(pid: pid, label: "Chrome started by \(parent ?? "another app")", own: false)
        }
        .sorted { $0.own && !$1.own }
    }

    private static func procName(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &buf, 256) > 0 ? String(cString: buf) : nil
    }

    static var trusted: Bool { AXIsProcessTrusted() }

    /// Asks macOS once (it shows its own prompt) and says whether Accessibility is allowed.
    static func askTrust() -> Bool {
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(prompt)
    }

    /// Every tab in every window of one Chrome, from its tab strip. Read only: nothing opens.
    static func stripTabs(_ browser: Int32) -> [ChromeTasks.StripTab] {
        tabButtons(browser).map { ChromeTasks.stripTab(string($0.tab, kAXTitleAttribute) ?? "") }
    }

    private static func tabButtons(_ browser: Int32) -> [(window: AXUIElement, tab: AXUIElement)] {
        let app = AXUIElementCreateApplication(browser)
        var out: [(AXUIElement, AXUIElement)] = []
        for w in attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
            guard let strip = findStrip(w) else { continue }
            for t in children(strip) where string(t, kAXRoleAttribute) == "AXRadioButton" { out.append((w, t)) }
        }
        return out
    }

    /// The tab strip: an AXTabGroup outside the page itself.
    private static func findStrip(_ e: AXUIElement, depth: Int = 0) -> AXUIElement? {
        let role = string(e, kAXRoleAttribute)
        if role == "AXTabGroup" { return e }
        if role == "AXWebArea" || depth > 12 { return nil }
        for c in children(e) { if let f = findStrip(c, depth: depth + 1) { return f } }
        return nil
    }

    private static func tabButton(_ browser: Int32, title: String) -> (window: AXUIElement, tab: AXUIElement)? {
        tabButtons(browser).first { ChromeTasks.stripTab(string($0.tab, kAXTitleAttribute) ?? "").title == title }
    }

    /// Brings that tab to the front, in whichever Chrome has it.
    static func show(browser: Int32, title: String) -> Result<Void, ChromeError> {
        guard trusted else { return byScript(title) { show($0) } }
        guard let (w, t) = tabButton(browser, title: title) else { return .failure(.message("That tab is no longer open.")) }
        AXUIElementPerformAction(t, kAXPressAction as CFString)
        AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        NSRunningApplication(processIdentifier: browser)?.activate()
        return .success(())
    }

    /// Closes that one tab with its own close button. Chrome and the other tabs keep running.
    static func close(browser: Int32, title: String) -> Result<Void, ChromeError> {
        guard trusted else { return byScript(title) { close($0) } }
        guard let (w, t) = tabButton(browser, title: title) else { return .failure(.message("That tab is no longer open.")) }
        let before = count(browser, title: title)
        if pressClose(t), closed(browser, title: title, from: before) { return .success(()) }
        // With many tabs open Chrome hides the close button on all but the selected tab, and
        // pressing a hidden one does nothing. Select the tab, press its close button, then
        // go back to the tab that was selected.
        let selected = children(parent(t) ?? w).first { string($0, kAXRoleAttribute) == "AXRadioButton" && (attribute($0, kAXValueAttribute) as? NSNumber)?.boolValue == true }
        let back = selected.flatMap { string($0, kAXTitleAttribute) }
        AXUIElementPerformAction(t, kAXPressAction as CFString)
        Thread.sleep(forTimeInterval: 0.15)
        guard let (_, t2) = tabButton(browser, title: title), pressClose(t2), closed(browser, title: title, from: before) else {
            // Last try: ask Chrome itself to close it (your own Chrome only).
            if case .success = byScript(title, { close($0) }), closed(browser, title: title, from: before) { return .success(()) }
            return .failure(.message("Chrome did not close that tab. Close it in Chrome: it is selected now."))
        }
        if let back, back != string(t, kAXTitleAttribute),
           let again = tabButtons(browser).first(where: { string($0.tab, kAXTitleAttribute) == back }) {
            AXUIElementPerformAction(again.tab, kAXPressAction as CFString)
        }
        return .success(())
    }

    private static func pressClose(_ tab: AXUIElement) -> Bool {
        guard let x = children(tab).first(where: { string($0, kAXRoleAttribute) == "AXButton" }) else { return false }
        return AXUIElementPerformAction(x, kAXPressAction as CFString) == .success
    }

    private static func count(_ browser: Int32, title: String) -> Int {
        tabButtons(browser).filter { ChromeTasks.stripTab(string($0.tab, kAXTitleAttribute) ?? "").title == title }.count
    }

    /// Waits up to a second for one tab with that title to go.
    private static func closed(_ browser: Int32, title: String, from before: Int) -> Bool {
        for _ in 0..<10 {
            if count(browser, title: title) < before { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    private static func parent(_ e: AXUIElement) -> AXUIElement? {
        guard let p = attribute(e, kAXParentAttribute) else { return nil }
        return (p as! AXUIElement)
    }

    /// Without Accessibility: the same, over AppleScript, which reaches your own Chrome only.
    private static func byScript(_ title: String, _ act: (ChromeTab) -> Result<Void, ChromeError>) -> Result<Void, ChromeError> {
        switch list() {
        case .failure(let e): return .failure(e)
        case .success(let tabs):
            guard let t = tabs.first(where: { $0.title == title }) else { return .failure(.message("That tab is no longer open.")) }
            return act(t)
        }
    }

    static let axHelp = "Allow System Sentinel in System Settings > Privacy & Security > Accessibility, then try again. Chrome only says which tab uses what in its own Task Manager and tab strip, and this reads them."

    /// The address of an open tab, by title, where Chrome says (your Chrome, over AppleScript).
    static func url(title: String) -> String? {
        guard case .success(let tabs) = list() else { return nil }
        return tabs.first { $0.title == title }?.url
    }

    /// Opens an address in Chrome. Only web addresses.
    static func reopen(_ address: String) -> Bool {
        guard let u = URL(string: address), ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
              let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else { return false }
        NSWorkspace.shared.open([u], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    /// Chrome's page of tabs it can put to sleep ("Urgent discard"), in your Chrome.
    static func openDiscards() -> Result<Void, ChromeError> { open("chrome://discards") }

    /// Reads one Chrome's Task Manager through Accessibility: which tab or add-on each process
    /// serves, and its memory. The window is minimised the moment it appears (so it does not
    /// cover your work) and closed again, unless it was already open.
    static func readTaskManager(_ browser: Int32) async -> Result<[ChromeTasks.Task], ChromeError> {
        guard trusted else { return .failure(.message(axHelp)) }
        let app = AXUIElementCreateApplication(browser)
        // Opening the Task Manager brings that Chrome forward: put back whatever was in front.
        let front = NSWorkspace.shared.frontmostApplication
        defer { if let front, front.processIdentifier != browser, front.processIdentifier != getpid() {
            front.activate()
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(front.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        } }
        let wasOpen = taskWindow(app) != nil
        if !wasOpen {
            guard let item = taskManagerMenuItem(app) else { return .failure(.message("Chrome's Window menu has no Task Manager.")) }
            AXUIElementPerformAction(item, kAXPressAction as CFString)
            for _ in 0..<100 {
                if let w = taskWindow(app) {
                    // Tall, so its list (which only holds the rows it can show) holds them all.
                    if let screen = NSScreen.main?.visibleFrame {
                        var size = CGSize(width: 900, height: screen.height)
                        if let v = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) }
                    }
                    AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
                    break
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        // Tabs and add-ons, not Chrome's own processes.
        if let w = taskWindow(app), let view = find(w, role: "AXRadioButton", title: "Tabs and extensions") {
            AXUIElementPerformAction(view, kAXPressAction as CFString)
        }
        var rows: [[String]] = []
        var steady = 0
        // Chrome fills in the rows, then their memory, over a second or two.
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(100))
            guard let w = taskWindow(app), let table = find(w, role: "AXTable") else { continue }
            let now = children(table).filter { string($0, kAXRoleAttribute) == "AXRow" }.map { r in children(r).map { string($0, kAXTitleAttribute) ?? "" } }
            let tasks = ChromeTasks.parse(rows: now)
            let filled = !tasks.isEmpty && tasks.filter { $0.kind != .other && $0.bytes == nil }.allSatisfy { t in tasks.contains { $0.pid == t.pid && $0.bytes != nil } }
            steady = (now.count == rows.count && filled) ? steady + 1 : 0
            rows = now
            if steady >= 3 { break }
        }
        if !wasOpen, let w = taskWindow(app), let close = attribute(w, kAXCloseButtonAttribute) {
            AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString)
        }
        return .success(ChromeTasks.parse(rows: rows))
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

    private static func find(_ e: AXUIElement, role: String, title: String? = nil, depth: Int = 0) -> AXUIElement? {
        if string(e, kAXRoleAttribute) == role, title == nil || string(e, kAXTitleAttribute) == title { return e }
        guard depth < 16 else { return nil }
        for c in children(e) { if let f = find(c, role: role, title: title, depth: depth + 1) { return f } }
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
