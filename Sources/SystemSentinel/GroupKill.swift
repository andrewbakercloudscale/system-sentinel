import AppKit
import SentinelCore
import SwiftUI

/// Killing many processes at once: every match of a filter, a whole family from "Why is it
/// slow?", optionally with the parents that keep starting them, or the launchd service that
/// would start them straight back.
extension Model {
    /// Shells and the terminals and editors that host them: a parent that is one of these is
    /// the person's own window, not a runaway, so it is never taken along.
    static let shells: Set<String> = ["zsh", "-zsh", "bash", "-bash", "sh", "fish", "dash", "tcsh", "csh"]
    /// Ghostty Dock's program is "Ghostty Dock" from 1.0.321 ("ghostty" before), and each of
    /// its tabs runs under a "ghostty-dock-hold" that keeps the tab alive across app restarts.
    static let hostNames: Set<String> = ["login", "tmux", "screen", "Terminal", "iTerm2", "ghostty", "Ghostty",
                                         "Ghostty Dock", "ghostty-dock-hold", "WezTerm", "wezterm-gui", "kitty",
                                         "Alacritty", "Warp", "stable", "Code", "Code Helper", "Cursor", "Cursor Helper", "Xcode"]

    /// What a group kill may take: not protected or company software, and only the person's own
    /// processes. A root one needs the admin password, and a dozen prompts at once is no help:
    /// its own row's Kill asks for it.
    static func groupKillable(_ s: ProcessSample) -> Bool { Safety.canKillManually(s) && s.uid == getuid() }

    /// Processes whose name, script or command line contains `text` (case ignored).
    /// Protected, company and root processes are left out, as is this app.
    func matching(_ text: String) -> [ProcessSample] {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard t.count >= 2 else { return [] }
        return sentinel.latest.filter { Self.groupKillable($0) && matches($0, t) }
    }

    /// Command lines by pid and program, read once: the filter runs on every keystroke and redraw.
    nonisolated(unsafe) private static var commandLines: [Int32: (path: String, args: [String])] = [:]
    static func args(_ s: ProcessSample) -> [String] {
        if let c = commandLines[s.pid], c.path == s.path { return c.args }
        let a = ProcessDetail.arguments(s.pid)
        if commandLines.count > 4000 { commandLines = [:] }
        commandLines[s.pid] = (s.path, a)
        return a
    }
    private static func commandLine(_ s: ProcessSample) -> String { args(s).joined(separator: " ") }

    /// Interpreters whose rows all look alike ("Python" twenty times) until the script is named.
    static func isInterpreter(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.hasPrefix("python") || n.hasPrefix("ruby") || n.hasPrefix("perl") || n.hasPrefix("php")
            || ["node", "deno", "bun", "bash", "sh", "zsh", "osascript"].contains(n)
    }

    /// The script an interpreter runs ("linkedin_relay.mcp_server", "exitrisk serve"), or nil
    /// for anything else, or when the command line cannot be read (other users' processes).
    func script(_ s: ProcessSample) -> String? {
        guard Self.isInterpreter(s.name) else { return nil }
        let a = Self.args(s)
        guard a.count > 1 else { return nil }
        let what = ProcessDetail.describe(a)
        return what == "unknown" || what == (a[0] as NSString).lastPathComponent ? nil : what
    }

    /// The row's name: the script for an interpreter, else the process's own name.
    func title(_ s: ProcessSample) -> String { script(s) ?? s.displayName }

    /// The folder a script was started in, "~/…" for the home folder; nil for "/" or unknown.
    nonisolated(unsafe) private static var folders: [Int32: (path: String, folder: String)] = [:]
    func folder(_ s: ProcessSample) -> String? {
        let f: String
        if let c = Self.folders[s.pid], c.path == s.path { f = c.folder } else {
            f = ProcessDetail.folder(s.pid)
            if Self.folders.count > 4000 { Self.folders = [:] }
            Self.folders[s.pid] = (s.path, f)
        }
        guard !f.isEmpty, f != "/" else { return nil }
        let home = NSHomeDirectory()
        return f.hasPrefix(home) ? "~" + f.dropFirst(home.count) : f
    }

    /// What started `s`, named by its script: "claude (pid 2304)", "bash: run.sh (pid 10)".
    /// nil for launchd.
    func parentName(_ s: ProcessSample) -> String? {
        guard s.ppid > 1, let p = sample(pid: s.ppid) else { return nil }
        let t = title(p)
        return "\(t == p.displayName ? t : "\(p.displayName): \(t)") (pid \(p.pid))"
    }

    /// Whether the filter text is in the process's name, script, path or command line.
    func matches(_ s: ProcessSample, _ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return true }
        return title(s).localizedCaseInsensitiveContains(t) || s.displayName.localizedCaseInsensitiveContains(t)
            || s.path.localizedCaseInsensitiveContains(t) || Self.commandLine(s).localizedCaseInsensitiveContains(t)
    }

    /// The parents worth stopping with these: not launchd, not protected, not one of the
    /// targets already, not a shell or terminal the person is typing in, and not an app with a window
    /// (Python's own Python.app counts as a script, not an app).
    func killableParents(of targets: [ProcessSample]) -> [ProcessSample] {
        let ids = Set(targets.map(\.pid))
        var out: [Int32: ProcessSample] = [:]
        for t in targets where t.ppid > 1 && !ids.contains(t.ppid) {
            guard let p = sample(pid: t.ppid), Self.groupKillable(p), !Self.hostNames.contains(p.name),
                  NSRunningApplication(processIdentifier: p.pid)?.activationPolicy != .regular,
                  !Self.isInteractiveShell(p) else { continue }
            out[p.pid] = p
        }
        return out.values.sorted { $0.pid < $1.pid }
    }

    /// A shell someone types in (no script, no -c), as opposed to a shell running a script.
    static func isInteractiveShell(_ p: ProcessSample) -> Bool {
        let name = (p.path as NSString).lastPathComponent
        guard shells.contains(name) || shells.contains(p.name) else { return false }
        let args = ProcessDetail.arguments(p.pid).dropFirst()
        return !args.contains { $0 == "-c" || !$0.hasPrefix("-") }
    }

    /// Asks first, listing what goes, then kills them all off the main thread.
    func confirmKillAll(_ targets: [ProcessSample], label: String, withParents: Bool) {
        let parents = withParents ? killableParents(of: targets) : []
        let all = targets + parents
        guard !all.isEmpty else {
            return showToast(Toast(ok: false, title: "Nothing to kill", detail: "No process here can be killed: protected, company, root or already gone."))
        }
        var points = all.prefix(8).map { s -> String in
            let parent = parents.contains { $0.pid == s.pid } ? " (parent)" : ""
            let place = folder(s).map { " in \($0)" } ?? ""
            return "\(title(s))\(parent), pid \(s.pid)\(place)"
        }
        if all.count > 8 { points.append("and \(all.count - 8) more") }
        if let l = launchLabel(targets.map(\.pid)) {
            points.append("A background service (\(l)) starts these: launchd may start them again. Use Stop service for good.")
        }
        Confirm.ask(ConfirmRequest(symbol: "xmark.octagon.fill", tint: Theme.heat(100),
                                   title: "Kill \(all.count) process\(all.count == 1 ? "" : "es")?",
                                   message: "\(label). Each is asked to quit, then forced after 5 seconds. Unsaved work in them is lost.",
                                   points: points,
                                   confirm: .init(title: "Kill \(all.count)", destructive: true) { self.killAll(all, label: label) }))
    }

    func killAll(_ list: [ProcessSample], label: String) {
        let todo = list.filter { !killing.contains($0.pid) }
        guard !todo.isEmpty else { return }
        for s in todo { killing.insert(s.pid) }
        Task.detached {
            // Parents first, so they cannot start new children while the children go; each
            // wave in parallel, since a kill can wait 5 seconds for its process.
            let isParent = { (p: ProcessSample) in todo.contains { $0.ppid == p.pid } }
            var outcomes: [(ProcessSample, KillOutcome)] = []
            for wave in [todo.filter(isParent), todo.filter { !isParent($0) }] where !wave.isEmpty {
                await withTaskGroup(of: (ProcessSample, KillOutcome).self) { g in
                    for s in wave { g.addTask { (s, Killer.kill(s)) } }
                    for await r in g { outcomes.append(r) }
                }
            }
            let results = outcomes
            await MainActor.run {
                var ok = 0
                for (s, o) in results {
                    let done = o == .terminated || o == .forceKilled || o == .alreadyGone
                    if done { ok += 1 }
                    self.killing.remove(s.pid)
                    self.flagged.remove(s.pid)
                    self.sentinel.history.record(done ? .killed : .killFailed, s, detail: "\(o) (\(label))")
                }
                let failed = results.count - ok
                self.showToast(Toast(ok: failed == 0, title: "Killed \(ok) of \(results.count): \(label)",
                                     detail: failed == 0 ? nil : "\(failed) did not stop. Use Force kill on their rows."))
                self.tick()
            }
        }
    }

    /// Stops a launchd service until the next login, so it is not started again at once.
    func confirmStopService(_ label: String, name: String) {
        Confirm.ask("Stop \(name)?", "launchd stops the background service \(label) and does not start it again until you log in next.",
                    symbol: "stop.circle.fill", points: ["Work it is doing is lost.",
                                                         "To stop it for good, remove its plist from ~/Library/LaunchAgents."],
                    undo: "launchctl bootstrap gui/\(getuid()) ~/Library/LaunchAgents/\(label).plist",
                    button: "Stop service", destructive: true) {
            Task.detached {
                let out = sh("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"], timeout: 20)
                await MainActor.run {
                    self.launchLabels = [:]
                    let failed = out.lowercased().contains("error") || out.contains("No such process")
                    self.showToast(Toast(ok: !failed, title: failed ? "\(name) was not stopped" : "Stopped \(name)",
                                         detail: failed ? out : "It stays stopped until your next login."))
                    self.tick()
                }
            }
        }
    }
}

/// "Kill" menu for a group of processes: all of them, with their parents, or the service.
struct GroupKillMenu: View {
    @ObservedObject var model: Model
    let pids: [Int32]
    let label: String
    var compact = true
    var title: String? = nil

    var body: some View {
        let live = pids.compactMap(model.sample(pid:)).filter(Model.groupKillable)
        if !live.isEmpty, !Safety.processControlOff {
            Menu {
                Button("Kill \(live.count == 1 ? "it" : "all \(live.count)")") { model.confirmKillAll(live, label: label, withParents: false) }
                let parents = model.killableParents(of: live)
                if !parents.isEmpty {
                    Button("Kill \(live.count == 1 ? "it" : "all \(live.count)") and \(parents.count == 1 ? "its parent" : "their \(parents.count) parents")") {
                        model.confirmKillAll(live, label: label, withParents: true)
                    }
                }
                if let l = model.launchLabel(live.map(\.pid)) {
                    Divider()
                    Button("Stop service (\(l))") { model.confirmStopService(l, name: label) }
                }
            } label: {
                Label(title ?? (compact ? "Kill" : "Kill…"), systemImage: "xmark.octagon.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.heat(100)))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .tip("Kill these \(live.count) process\(live.count == 1 ? "" : "es"), with their parents, or stop the service that starts them. Asks first.")
        }
    }
}
