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
    static let hostNames: Set<String> = ["login", "tmux", "screen", "Terminal", "iTerm2", "ghostty", "Ghostty", "WezTerm", "wezterm-gui", "kitty",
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
        return sentinel.latest.filter { s in
            guard Self.groupKillable(s) else { return false }
            if s.displayName.localizedCaseInsensitiveContains(t) || s.path.localizedCaseInsensitiveContains(t) { return true }
            return Self.commandLine(s).localizedCaseInsensitiveContains(t)
        }
    }

    /// Command lines by pid and program, read once: the filter runs on every keystroke and redraw.
    nonisolated(unsafe) private static var commandLines: [Int32: (path: String, line: String)] = [:]
    private static func commandLine(_ s: ProcessSample) -> String {
        if let c = commandLines[s.pid], c.path == s.path { return c.line }
        let line = ProcessDetail.arguments(s.pid).joined(separator: " ")
        if commandLines.count > 4000 { commandLines = [:] }
        commandLines[s.pid] = (s.path, line)
        return line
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
            return "\(s.displayName)\(parent), pid \(s.pid)"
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
                Label(compact ? "Kill" : "Kill…", systemImage: "xmark.octagon.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.heat(100)))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .tip("Kill these \(live.count) process\(live.count == 1 ? "" : "es"), with their parents, or stop the service that starts them. Asks first.")
        }
    }
}
