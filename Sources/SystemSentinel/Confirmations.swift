import AppKit
import SentinelCore
import SwiftUI

/// Every action asks first, in the same card: what it is, what happens, how to undo it.
/// The buttons call these; the work itself stays in Model.
extension Model {
    private static let red = Theme.heat(100)

    /// The same figures the insight quotes: the apps' whole footprint, split into RAM and what is
    /// compressed or in swap. RSS alone counts only the RAM part and undersells a quit.
    func memoryText(_ pids: [Int32]) -> String? {
        let wanted = Set(pids)
        let apps = memoryApps.filter { !wanted.isDisjoint(with: $0.pids) }
        let bytes = apps.map(\.bytes).reduce(0, +)
        guard bytes > 0 else {
            let kb = pids.compactMap { sample(pid: $0)?.rssKB }.reduce(0, +)
            return kb > 0 ? "Frees about \(Fmt.memory(kb)) of memory." : nil
        }
        let away = apps.map(\.outOfRAM).reduce(0, +)
        guard away > 0 else { return "Frees about \(ReportDocument.bytes(bytes)) of memory." }
        let inRAM = bytes > away ? bytes - away : 0
        return "Frees about \(ReportDocument.bytes(bytes)) of memory: \(ReportDocument.bytes(inRAM)) of RAM and "
            + "\(ReportDocument.bytes(away)) that is compressed or in swap."
    }

    // MARK: Processes

    /// The processes that install macOS and app updates. Busy usually means an update is
    /// being downloaded or installed, and stopping one part way can leave it to start over.
    static let installers: Set<String> = ["softwareupdated", "softwareupdate", "installd", "system_installd", "storedownloadd", "mobileassetd", "SoftwareUpdateNotificationManager"]

    static func installWarning(_ s: ProcessSample) -> String? {
        guard installers.contains(s.name) else { return nil }
        return "\(s.name) installs updates. If an update is downloading or installing, killing it stops that part way and it starts again later. Check System Settings, General, Software Update first."
    }

    /// Company security and device management software is never stopped or slowed.
    func companyAgentNotice(_ s: ProcessSample) {
        if Safety.processControlOff { return showToast(Toast(ok: false, title: "Not available", detail: "Stopping or slowing processes: " + Managed.off)) }
        showToast(Toast(ok: false, title: "\(s.displayName) is left alone", detail: Killer.companyAgent(s)))
    }

    /// What the process is, before anyone decides to stop it: the guide's note, or what its
    /// location says about it.
    static func whatItIs(_ s: ProcessSample) -> String {
        ProcessGuide.about(name: s.name, path: s.path)
    }

    /// The guide's advice on stopping it, as the first thing the card says it would do.
    static func killAdvice(_ s: ProcessSample) -> String? {
        switch ProcessGuide.note(for: s.name)?.verdict {
        case .avoid: "Do not kill unless you must: macOS depends on it. It usually restarts at once, and things can misbehave until it does."
        case .wait: "This is normal background work that settles on its own. Killing it rarely helps: macOS starts it again and it picks up where it left off."
        case .safe: "Safe to stop: it comes back by itself when it is needed."
        case .yours: "Something you or one of your apps started: stopping it stops that work."
        case nil: nil
        }
    }

    /// The card's message: what it is first, then which one.
    func killMessage(_ s: ProcessSample, _ tail: String) -> String {
        "\(Self.whatItIs(s))\n\n\(tail)"
    }

    func confirmKill(_ s: ProcessSample) {
        guard !Safety.isCompanyAgent(s), !Safety.processControlOff else { return companyAgentNotice(s) }
        var points = ["Asks it to stop the normal way, so it can save and clean up.",
                      "If it is still running after 5 seconds, it is stopped by force."]
        if let a = Self.killAdvice(s) { points.insert(a, at: 0) }
        if let w = Self.installWarning(s) { points.insert(w, at: 0) }
        if s.isRoot { points.append("It runs as root, so macOS asks for your password.") }
        if let m = memoryText([s.pid]) { points.append(m) }
        Confirm.ask(ConfirmRequest(symbol: "xmark.octagon.fill", tint: Self.red, title: "Kill \(s.displayName)?",
                                   message: killMessage(s, "pid \(s.pid)\(uptime(s).map { ", running \($0)" } ?? "")."),
                                   points: points,
                                   undo: "Open it again to undo. Anything it had not saved is lost.",
                                   confirm: .init(title: "Kill", destructive: true) { self.kill(s) }))
    }

    func confirmForceKill(_ s: ProcessSample) {
        guard !Safety.isCompanyAgent(s), !Safety.processControlOff else { return companyAgentNotice(s) }
        let protected = !Safety.canKillManually(s)
        var points = ["Stops it at once (kill -9). It cannot refuse, and gets no chance to save or clean up."]
        if let a = Self.killAdvice(s) { points.insert(a, at: 0) }
        if let w = Self.installWarning(s) { points.insert(w, at: 0) }
        if protected { points.append(SudoButton.consequence(of: s.name)) }
        if s.uid != getuid() { points.append("It runs as \(s.isRoot ? "root" : "another user"), so macOS asks for your password.") }
        var others: [ConfirmRequest.Choice] = []
        if s.uid != getuid() { others.append(.init(title: "Open sudo shell") { self.openSudoShell(s, force: true) }) }
        Confirm.ask(ConfirmRequest(symbol: "bolt.fill", tint: Self.red, title: "Force kill \(s.displayName)?",
                                   message: killMessage(s, "pid \(s.pid). Use Kill first: it lets the process save."),
                                   points: points, undo: "Cannot be undone. Open the app again to start it fresh.",
                                   command: s.uid != getuid() ? Killer.forceSudoCommand(for: s) : nil,
                                   confirm: .init(title: "Force kill", destructive: true) { self.forceKill(s) }, others: others))
    }

    func confirmSudoKill(_ s: ProcessSample) {
        guard !Safety.isCompanyAgent(s), !Safety.processControlOff else { return companyAgentNotice(s) }
        Confirm.ask(ConfirmRequest(symbol: "lock.fill", tint: Self.red, title: "Kill \(s.name) as admin?",
                                   message: killMessage(s, "pid \(s.pid). A protected macOS process."),
                                   points: [SudoButton.consequence(of: s.name), "macOS asks for your password."],
                                   undo: "macOS restarts most of its own processes by itself.",
                                   command: Killer.sudoCommand(for: s),
                                   confirm: .init(title: "Kill with password", destructive: true) { self.killProtected(s) },
                                   others: [.init(title: "Open sudo shell") { self.openSudoShell(s) }]))
    }

    func confirmQuitGracefully(_ app: NSRunningApplication, name: String) {
        Confirm.ask("Quit \(name)?", "Asks it to quit the normal way, as ⌘Q would.", symbol: "xmark.circle.fill",
                    points: ["It can save first, and may ask you about unsaved work."],
                    undo: "Open it again from the Dock or Launchpad.", button: "Quit") { app.terminate() }
    }

    func confirmForceQuit(pids: [Int32], name: String, vm: Bool = false) {
        var points = ["All \(pids.count) of its processes stop at once, with no chance to save."]
        if vm { points.append("Its virtual machine stops too, like pulling the plug: containers inside it stop.") }
        if let m = memoryText(pids) { points.append(m) }
        Confirm.ask(ConfirmRequest(symbol: "bolt.circle.fill", tint: Self.red, title: "Force quit \(name)?",
                                   message: "Use Quit first: it lets \(name) save.", points: points,
                                   undo: "Cannot be undone. Open \(name) again to start it fresh.",
                                   confirm: .init(title: "Force Quit", destructive: true) { self.forceQuit(pids: pids, name: name) }))
    }

    func confirmDecaffeinate(_ list: [ProcessSample]) {
        let n = list.count
        Confirm.ask(n == 1 ? "Let the Mac sleep?" : "Stop all \(n) caffeinates?",
                    "Stops \(n == 1 ? "this caffeinate" : "these \(n) caffeinates"), which only exist to keep the Mac awake.",
                    symbol: "moon.zzz.fill", tint: Tab.battery.color,
                    points: ["Whatever they were started for (a build, an agent session) keeps running.",
                             "The Mac sleeps again when it is idle, as normal."],
                    undo: "The tool starts a new caffeinate next time it needs one.", button: n == 1 ? "Let it sleep" : "Stop \(n)") {
            self.decaffeinate(list)
        }
    }

    func confirmSlowDown(_ s: ProcessSample, always: Bool) {
        guard !Safety.isCompanyAgent(s), !Safety.processControlOff else { return companyAgentNotice(s) }
        var points = ["It keeps running, on the efficiency cores, with its disk access last in line.",
                      "The apps you are using stay quick; it finishes a little later."]
        if always { points.append("Every new \(s.name) process is lowered as soon as it starts, until you put it back.") }
        if let note = BackgroundCandidates.note(s.name) { points.append(note) }
        Confirm.ask(always ? "Always lower \(s.name)?" : "Lower \(s.displayName)'s priority?", "pid \(s.pid), \(Fmt.cpu(s.cpu)) of the Mac's CPU now.",
                    symbol: "tortoise.fill", tint: Theme.rules, points: points,
                    undo: "The tortoise button puts it back to normal priority at any time.", button: always ? "Always lower" : "Lower priority") {
            self.slowDown(s, always: always)
        }
    }

    func confirmRestore(_ s: ProcessSample) {
        let ruled = slowRules.contains(s.name)
        Confirm.ask("Put \(s.displayName) back to normal priority?",
                    ruled ? "Also stops lowering new \(s.name) processes." : "It competes with your apps for the performance cores again.",
                    symbol: "hare.fill", tint: Theme.rules, button: "Back to normal") { self.restore(s) }
    }

    func confirmInstallUpdate() {
        Confirm.ask("Install v\(update?.version ?? "")?", "Downloads it from \(Managed.updateSource.name) and replaces this copy.",
                    symbol: "arrow.down.circle.fill", tint: Color(hex: "#16a34a"),
                    points: ["Checks the download's signature before installing.", "Quits and reopens in a few seconds.",
                             "Settings and history are kept."], button: "Install and relaunch") { self.installUpdate() }
    }

    /// Rules that kill on their own ask first; the rest are easy to change back.
    func confirmPolicy(_ p: Policy, for s: ProcessSample) {
        guard !Safety.isCompanyAgent(s), !Safety.processControlOff else { return companyAgentNotice(s) }
        switch p {
        case .autoKill, .autoKillOnBattery, .autoKillBelow:
            Confirm.ask("\(p.label) \(s.displayName)?", "From now on System Sentinel stops it by itself when it runs hot\(p == .autoKill ? "" : " under this condition"), without asking.",
                        symbol: "bolt.fill", tint: Theme.heat(100),
                        points: ["It is asked to stop politely first, then forced after 5 seconds.", "Anything unsaved in it is lost each time.",
                                 "Auto-kill stops after 3 kills of the same app in an hour."],
                        undo: "Right-click it and pick Alert me (default), or remove the rule on Settings, then Rules.", button: p.label, destructive: true) {
                self.setPolicy(p, for: s)
            }
        default:
            setPolicy(p, for: s)
        }
    }

    /// A lasting ignore rule: no alerts for it, every day, until removed.
    func confirmIgnore(_ p: Policy, for s: ProcessSample) {
        let when: String
        switch p {
        case .ignoreDuring(let from, let to): when = String(format: "every day from %02d:00 to %02d:00", from, to)
        default: when = "from now on"
        }
        Confirm.ask("\(p.label) \(s.displayName)?", "No alerts about it \(when), however hard it runs.",
                    symbol: "moon.fill", tint: Theme.rules,
                    points: ["It still shows in the lists; only the alerts stop.", "Auto-kill and other rules for it are replaced."],
                    undo: "Right-click it and pick Alert me (default), or remove the rule on Settings, then Rules.", button: "Ignore") {
            self.setPolicy(p, for: s)
        }
    }

    func confirmMemoryRule(_ limit: UInt64, for a: MemoryApp) {
        let t = ruleTarget(a)
        Confirm.ask("Quit \(t.name) over \(limit >> 30) GB?",
                    "From now on System Sentinel quits \(t.name) by itself when it holds more than \(limit >> 30) GB (now \(ReportDocument.bytes(ruleBytes(t)))), without asking.",
                    symbol: "bolt.fill", tint: Theme.heat(100),
                    points: ["Only after 5 minutes over the limit, and never while it is the app in front.",
                             "It is asked to quit politely, as with Cmd-Q, so it can save first and shut its virtual machine down cleanly.",
                             "At most once every 30 minutes, and you get a notification each time."],
                    undo: "Pick No rule from its Rule menu on the Memory tab, or remove it on Settings, then Rules.",
                    button: "Set rule", destructive: true) {
            self.setMemoryRule(limit, for: a)
        }
    }

    func confirmRemove(_ item: BackgroundItem) {
        // Company security, VPN and device management items are never removed from here.
        if let org = item.managedBy {
            showToast(Toast(ok: false, title: "\(item.name) is left alone",
                            detail: "\(org) is installed and managed by your organisation's IT. Removing it can cut off the company network or mark this Mac out of compliance, so System Sentinel does not. Ask IT."))
            return
        }
        var points: [String] = []
        points += ["Stops it now, and it no longer starts at login.",
                   "Its file (\((item.plist as NSString).lastPathComponent)) goes to the Trash."]
        if item.scope != .user { points.append("It is installed for every user, so macOS asks for your password.") }
        points.append("If the app that installed it is still here, it may put it back next time it runs. Remove the app to stop that.")
        Confirm.ask("Remove \(item.name)?", "\(item.vendor), \(item.label).", symbol: "trash.fill", tint: Self.red,
                    points: points, undo: "Put Back from the Trash, then log out and in.", button: "Remove", destructive: true) {
            self.removeBackgroundItem(item)
        }
    }

    // MARK: Fixes from insights

    /// Asks first for the fixes that change something; the ones that only open a window go at once.
    /// Storage fixes ask inside `perform`, where their sizes are known.
    func confirmAndPerform(_ f: FixAction) {
        switch f {
        case .quit(let pids, let name) where name == LoadFamily.simulators:
            var points = ["Every booted iPhone and iPad simulator shuts down, as Device, Shut Down in the Simulator app does.",
                          "Apps running in them stop; anything they had not saved is lost. Xcode boots one again when it next runs an app."]
            if let m = memoryText(pids) { points.append(m) }
            Confirm.ask("Shut down the iOS simulators?", "A developer tool (Xcode, or an AI coding session) started them to run or test an app.",
                        symbol: "iphone.slash", points: points,
                        undo: "Open the Simulator app, or run the app from Xcode, to start one again.", button: "Shut Down") { self.perform(f) }
        case .quit(let pids, let name):
            var points = ["\(name) is asked to quit the normal way, as ⌘Q would, so it can save first."]
            if let m = memoryText(pids) { points.append(m) }
            Confirm.ask("Quit \(name)?", "A minute later you see what it changed.", symbol: "xmark.circle.fill", points: points,
                        undo: "Open \(name) again to undo.", button: "Quit") { self.perform(f) }
        case .restart(let pids, let name) where launchLabel(pids) != nil:
            var points = ["\(name) is a background service started by launchd. It is stopped and started again at once.",
                          "Whatever job it is in the middle of is lost."]
            if let m = memoryText(pids) { points.append(m) }
            Confirm.ask("Restart \(name)?", "Frees the memory it holds, including its swap.", symbol: "arrow.clockwise.circle.fill",
                        points: points, undo: nil, button: "Restart") { self.perform(f) }
        case .restart(let pids, let name):
            var points = ["\(name) is asked to quit the normal way, as ⌘Q would, so it can save first, then opened again.",
                          "Its windows and chats come back as the app restores them; anything it would ask to save, it asks."]
            if let m = memoryText(pids) { points.append(m) }
            Confirm.ask("Restart \(name)?", "The only way to free an app's swap without restarting the Mac.", symbol: "arrow.clockwise.circle.fill",
                        points: points, undo: nil, button: "Restart") { self.perform(f) }
        case .kill(let pids, let label):
            let names = Set(pids.compactMap { sample(pid: $0)?.displayName }).sorted()
            var points = ["Stops \(names.isEmpty ? "\(pids.count) processes" : names.joined(separator: ", ")): politely first, by force after 5 seconds.",
                          "Anything unsaved in them is lost."]
            if !label.contains("caffeinate") { points.append("If they belong to a terminal or agent session you are using, that session ends too.") }
            // Stopping renderers crashes every tab they draw, not just the heavy one.
            let tabs = pids.filter { sample(pid: $0)?.path.contains("Helper (Renderer)") == true || sample(pid: $0)?.path.contains("Aperitif Renderer") == true }.count
            if tabs > 0 {
                points.insert("Each of these \(tabs) is a browser renderer: every tab it draws crashes and shows \"Aw, Snap!\", in every Chrome window. To close just the heavy tab, use Which tabs? on the Chrome card instead.", at: 0)
            }
            if let m = memoryText(pids) { points.append(m) }
            Confirm.ask("\(label)?", pids.count == 1 ? "1 process." : "\(pids.count) processes.", symbol: "xmark.octagon.fill",
                        points: points, undo: "Open them again to undo.", button: label, destructive: true) { self.perform(f) }
        case .lowPowerMode:
            Confirm.ask("Turn on Low Power Mode?", "macOS slows the chip a little and cuts background work to save power.",
                        symbol: "leaf.fill", tint: Tab.battery.color,
                        points: ["Asks for your admin password.", "Everything keeps working; heavy work takes a little longer."],
                        undo: "Turn it off in System Settings, Battery, or Control Centre.", button: "Turn on") { self.perform(f) }
        case .leaveHotspot:
            Confirm.ask("Leave the hotspot?", "Turns Wi-Fi off and on, so the Mac rejoins your usual network instead of the phone.",
                        symbol: "wifi.exclamationmark", tint: Tab.network.color,
                        points: ["Connections drop for a few seconds.", "If no usual network is in range, it may rejoin the phone."],
                        undo: "Pick the hotspot again in the Wi-Fi menu.", button: "Leave") { self.perform(f) }
        default:
            perform(f)
        }
    }
}

extension StorageStore {
    /// Asks first, over the page, then runs `action`.
    static func confirm(_ title: String, _ text: String, button: String, destructive: Bool = true, then action: @escaping () -> Void) {
        let trash = button.localizedCaseInsensitiveContains("trash")
        Confirm.ask(title, text, symbol: trash ? "trash.fill" : "sparkles", tint: Tab.storage.color,
                    undo: button.contains("Move to Trash") ? "Put it back from the Trash until the Trash is emptied."
                        : (button == "Empty Trash" ? "Cannot be undone." : nil),
                    button: button, destructive: destructive, then: action)
    }
}
