import AppKit
import CoreLocation
import CoreWLAN
import SentinelCore
import SwiftUI
import UserNotifications

/// The permissions System Sentinel uses, asked for together on first launch so they do not
/// pop up one at a time later. Full Disk Access covers every folder prompt (Desktop,
/// Documents, Downloads, other apps' data), so it is the one that stops the prompts.
@MainActor
final class Permissions: ObservableObject {
    enum State: Equatable { case granted, denied, notAsked, unknown }

    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        let why: String
        let symbol: String
        var state: State
        /// Shown with an OPTIONAL badge; not asked for by Grant All and not nagged about.
        var optional = false
    }

    /// Folders macOS asks about one at a time unless Full Disk Access is on.
    static let folders: [(id: String, title: String, why: String, symbol: String, dir: FileManager.SearchPathDirectory)] = [
        ("desktop", "Desktop folder", "Measure what is on your Desktop in Storage.", "menubar.dock.rectangle", .desktopDirectory),
        ("documents", "Documents folder", "Measure Documents in Storage and find its biggest files.", "doc.on.doc", .documentDirectory),
        ("downloads", "Downloads folder", "List old and large downloads, and move the ones you pick to the Trash.", "arrow.down.circle", .downloadsDirectory),
    ]

    private static func asked(_ id: String) -> Bool { UserDefaults.standard.bool(forKey: "perm.asked.\(id)") }
    private static func canList(_ dir: FileManager.SearchPathDirectory) -> Bool {
        guard let u = FileManager.default.urls(for: dir, in: .userDomainMask).first else { return false }
        return (try? FileManager.default.contentsOfDirectory(atPath: u.path)) != nil
    }

    /// Location, only for the Wi-Fi network's name: macOS hides it from apps without it.
    private let location = CLLocationManager()
    private var locationState: State {
        switch location.authorizationStatus {
        case .authorizedAlways, .authorized: .granted
        case .denied, .restricted: .denied
        default: .notAsked
        }
    }

    @Published var items: [Item] = []
    @AppStorage("permissionsDismissed") var dismissed = false
    private var timer: Timer?

    /// Apps System Sentinel scripts: Finder empties the Trash, Terminal opens a sudo shell,
    /// Chrome lists tabs.
    static let automated: [(id: String, name: String, why: String)] = [
        ("com.apple.finder", "Finder", "Empty the Trash from the Storage tab. Without it, empty the Trash in Finder yourself."),
        ("com.apple.Terminal", "Terminal", "Open a Terminal with the sudo command for protected processes. Without it, use Copy command and paste it yourself."),
        ("com.google.Chrome", "Google Chrome", "List Chrome's tabs by memory and close the ones you pick. Without it, Chrome shows as one app with no tab list."),
    ]

    init() {
        refresh()
        // Only a window shows these, so with none open the check (two folder listings, Launch
        // Services lookups and an Apple Event permission query to Finder, Terminal and Chrome)
        // runs every 10 minutes instead of every 20 s, and again as soon as a window shows.
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, Self.windowShowing || Date().timeIntervalSince(self.lastRefresh) >= 600 else { return }
                self.refresh()
            }
        }
        timer?.tolerance = 2
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                MainActor.assumeIsolated {
                    guard let self, let w = n.object as? NSWindow, Self.shows(w),
                          Date().timeIntervalSince(self.lastRefresh) >= 5 else { return }
                    self.refresh()
                }
            })
        }
    }

    private var lastRefresh = Date.distantPast
    private var windowObservers: [NSObjectProtocol] = []

    /// A window of ours on screen: the menu's panel or a window, not the menu bar icon itself.
    private static func shows(_ w: NSWindow) -> Bool {
        w.isVisible && w.occlusionState.contains(.visible) && !String(describing: type(of: w)).contains("StatusBar")
    }

    private static var windowShowing: Bool { NSApp.windows.contains(where: shows) }

    /// Not granted yet. Unknown (an app that is not running) and optional ones do not nag.
    var missing: [Item] { items.filter { !$0.optional && ($0.state == .notAsked || $0.state == .denied) } }

    /// The permissions window: every permission on one screen, as Easy FTP has it.
    func showWindow() { PermissionsWindow.show(self) }

    func refresh() {
        lastRefresh = Date()
        let fda = Self.hasFullDiskAccess()
        PermissionLog.note("check: Full Disk Access " + (fda ? "granted" : "not granted"))
        if fda, fdaOpened || fdaStale {
            for k in ["perm.fdaOpened", "perm.fdaReopened"] { UserDefaults.standard.removeObject(forKey: k) }
            fdaOpened = false
        }
        var list: [Item] = [
            Item(id: "fda", title: "Full Disk Access",
                 why: "Measures the Trash, Mail, Messages and other apps' data, and stops macOS asking about Desktop, Documents and Downloads one folder at a time. Without it, Storage leaves those folders out.",
                 symbol: "lock.open.fill", state: fda ? .granted : .notAsked),
        ]
        for f in Self.folders {
            // Reading a folder is what makes macOS ask, so only after Allow was pressed once.
            let s: State = fda ? .granted : Self.asked(f.id) ? (Self.canList(f.dir) ? .granted : .denied) : .notAsked
            list.append(Item(id: f.id, title: f.title, why: f.why, symbol: f.symbol, state: s, optional: true))
        }
        list.append(Item(id: "location", title: "Wi-Fi name", why: "macOS shows an app the Wi-Fi network's name only with Location access. System Sentinel uses it to name the network in Network and in its problem log, nothing else.",
                         symbol: "location.fill", state: locationState, optional: true))
        for a in Self.automated where a.id == "com.apple.finder" || NSWorkspace.shared.urlForApplication(withBundleIdentifier: a.id) != nil {
            let s = automationStates[a.id] ?? .unknown
            list.append(Item(id: a.id, title: "Control \(a.name)", why: a.why, symbol: "applescript.fill", state: s, optional: true))
        }
        checkAutomation(Self.automated.map(\.id).filter { $0 == "com.apple.finder" || NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil })
        let current = items.first { $0.id == "notifications" }?.state ?? .unknown
        list.insert(Item(id: "notifications", title: "Notifications", why: "Alarms, runaway processes, updates and the weekly report. Without it, you only see them when you open System Sentinel.",
                         symbol: "bell.badge.fill", state: current), at: 0)
        // A test result from before a permission changed would contradict its new tick.
        for i in list where items.first(where: { $0.id == i.id })?.state != i.state { tested[i.id] = nil }
        if list != items { items = list }
        // Outside an app bundle (the bare binary from a dev build) the notification center
        // aborts the process on first use.
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let style = settings.alertStyle
            Task { @MainActor in if self.alertStyle != style { self.alertStyle = style } }
            let s: State
            switch settings.authorizationStatus {
            case .authorized, .provisional: s = .granted
            case .denied: s = .denied
            case .notDetermined: s = .notAsked
            default: s = .unknown
            }
            Task { @MainActor in
                if let i = self.items.firstIndex(where: { $0.id == "notifications" }), self.items[i].state != s { self.items[i].state = s }
            }
        }
    }

    /// Asks for everything that can be asked for in place, then opens Full Disk Access.
    func requestAll() {
        // Once turned down, macOS never asks again: only System Settings can turn it back on.
        switch items.first(where: { $0.id == "notifications" })?.state {
        case .denied: Permissions.showNotificationSettings()
        case .granted: break
        default: askNotifications()
        }
        let ids = items.filter { $0.id.contains(".") && !$0.optional && $0.state != .granted }.map(\.id)
        Task.detached {
            for id in ids { await Permissions.askAutomation(id) }
            await MainActor.run {
                self.refresh()
                if !Permissions.hasFullDiskAccess() { self.openFullDiskAccess() }
            }
        }
    }

    func request(_ item: Item) {
        switch item.id {
        case "fda": openFullDiskAccess()
        case "location":
            if item.state == .denied { Permissions.showSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") }
            else {
                location.requestWhenInUseAuthorization()
                for d in [2.0, 6.0, 15.0] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { self.refresh() } }
            }
        case let id where Self.folders.contains { $0.id == id }:
            guard let f = Self.folders.first(where: { $0.id == id }) else { return }
            let had = Self.asked(id)
            UserDefaults.standard.set(true, forKey: "perm.asked.\(id)")
            // macOS asks only once; after a no, only System Settings can change it.
            if !Self.canList(f.dir), had { Permissions.showSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") }
            refresh()
        case "notifications":
            if item.state == .denied { Permissions.showNotificationSettings() } else { askNotifications() }
        default:
            if item.state == .denied {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
            } else {
                let id = item.id
                let name = Self.automated.first { $0.id == id }?.name ?? id
                tested[id] = (true, "Asking macOS… answer its \"System Sentinel wants to control \(name)\" question.")
                Task.detached {
                    await Permissions.askAutomation(id)
                    let status = Permissions.remembered(id)
                    await MainActor.run {
                        switch status {
                        case noErr: self.tested[id] = (true, "Allowed: System Sentinel can control \(name).")
                        case OSStatus(errAEEventNotPermitted):
                            self.tested[id] = (false, "Turned off. Turn on \(name) under System Sentinel in Privacy & Security, Automation (opening it now).")
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                        default:
                            self.tested[id] = (false, "macOS did not ask. Open Privacy & Security, Automation in System Settings; if \(name) is not listed, your organisation may manage this.")
                        }
                        self.automationStates[id] = status.map { $0 == noErr ? .granted : $0 == OSStatus(errAEEventNotPermitted) ? .denied : .notAsked } ?? .unknown
                        self.refresh()
                    }
                }
            }
        }
    }

    func openFullDiskAccess() {
        UserDefaults.standard.set(true, forKey: "perm.fdaOpened")
        fdaOpened = true
        PermissionLog.note("opened Full Disk Access settings", force: true)
        Permissions.showFullDiskAccess()
    }

    /// Full Disk Access was opened from here once. macOS applies the switch only when the app
    /// next starts, so until then the banner offers Reopen instead of sending you back.
    @Published var fdaOpened = UserDefaults.standard.bool(forKey: "perm.fdaOpened")

    /// Reopened for Full Disk Access and still blocked: the switch in System Settings belongs
    /// to an older copy (one signed differently, or before it was notarised). macOS keeps that
    /// entry, shows it as on, and greys the app out under +, but does not apply it to this copy.
    /// Removing the entry with - and adding the app again with + makes a new one that matches.
    var fdaStale: Bool { UserDefaults.standard.bool(forKey: "perm.fdaReopened") }

    static let staleAdvice = "Still blocked after reopening, so the switch belongs to an older copy of System Sentinel. Fix: in Full Disk Access select System Sentinel, click − to remove it, click + and add System Sentinel from Applications, switch it on, then click Reopen."

    /// Quits and opens System Sentinel again, so a Full Disk Access switch takes effect. A
    /// detached shell waits for this process to end, then opens the app; quitting removes the
    /// crash marker, so the watchdog does not open a second copy.
    static func reopen() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.3; done; /usr/bin/open \"$0\"",
                       Bundle.main.bundlePath]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { PermissionLog.note("reopen failed: \(error.localizedDescription)", force: true); return }
        UserDefaults.standard.set(true, forKey: "perm.fdaReopened")
        PermissionLog.note("reopen: quitting to start again", force: true)
        NSApplication.shared.terminate(nil)
    }

    static func confirmReopen() {
        Confirm.ask("Reopen System Sentinel?", "macOS turns on Full Disk Access for an app only when it starts again.",
                    symbol: "arrow.clockwise.circle.fill",
                    points: ["Switch System Sentinel on in Full Disk Access first.", "It quits, saves its history and opens again in a few seconds."],
                    undo: "Nothing to undo: it opens again by itself.", button: "Reopen") { reopen() }
    }

    /// How notifications appear: banners, alerts, or only in Notification Centre.
    @Published var alertStyle: UNAlertStyle?

    /// Focus settings, where an app can be let through Do Not Disturb and the rest.
    static func showFocusSettings() { showSettings("x-apple.systempreferences:com.apple.Focus-Settings.extension") }

    /// What the last Test said for each permission: passed, and what happened.
    @Published var tested: [String: (ok: Bool, text: String)] = [:]

    /// Uses the permission for real, harmlessly: a test notification, reading a folder only
    /// Full Disk Access opens, asking an app for its name.
    func test(_ item: Item) {
        switch item.id {
        case "notifications":
            let content = UNMutableNotificationContent()
            content.title = "System Sentinel test"
            content.body = "Notifications work. Alarms, runaway processes and updates arrive like this."
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "test-\(Date().timeIntervalSince1970)", content: content, trigger: nil)) { error in
                Task { @MainActor in
                    self.tested[item.id] = error == nil ? (true, "Sent. If it went straight to Notification Centre without popping up, a Focus is on (the moon in the menu bar): let System Sentinel through it below.")
                                                        : (false, "Not sent: \(error!.localizedDescription)")
                }
            }
        case "fda":
            let ok = Permissions.hasFullDiskAccess()
            tested[item.id] = ok ? (true, "Read the Trash and Safari's folder: access works.")
                                 : (false, fdaStale ? Self.staleAdvice : "Still blocked. Turn System Sentinel on in Full Disk Access, then click Reopen: macOS applies it only when the app starts again.")
        case "location":
            // Location only matters for reading the Wi-Fi name, so test exactly that.
            let state = locationState
            let ssid = CWWiFiClient.shared().interface()?.ssid()
            tested[item.id] = ssid != nil ? (true, "Read the Wi-Fi name, \"\(ssid!)\": access works.")
                : state == .granted ? (true, "Allowed. No Wi-Fi name to read right now (on Ethernet or Wi-Fi off).")
                : state == .denied ? (false, "Refused. Turn System Sentinel on in Privacy & Security, Location Services. Optional: without it, networks show without their name.")
                : (false, "Not allowed yet. Optional: without it, networks show without their name.")
        case let id where Permissions.folders.contains { $0.id == id }:
            let f = Permissions.folders.first { $0.id == id }!
            tested[id] = Self.canList(f.dir) ? (true, "Read the folder: access works.")
                : (false, "Blocked. Turn it on in Privacy & Security, Files and Folders, or give Full Disk Access.")
        default:
            let id = item.id
            let name = Permissions.automated.first { $0.id == id }?.name ?? id
            Task.detached {
                // Asking an app that is not running would open it; macOS cannot say then anyway.
                let running = !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
                let status = running ? Permissions.byScript(id, timeout: 15) ?? 1 : 1
                let result: (Bool, String)
                switch status {
                case noErr: result = (true, "\(name) answered: control works.")
                case OSStatus(errAEEventNotPermitted): result = (false, "Refused. Turn it on in Privacy & Security, Automation.")
                case OSStatus(errAEEventWouldRequireUserConsent): result = (false, "Not asked yet: click Allow.")
                default: result = (false, running ? "No answer from \(name) within 15 s. Click Allow, or check Privacy & Security, Automation." : "\(name) is not running, so macOS cannot say. Open it and test again.")
                }
                await MainActor.run { self.tested[id] = result }
            }
        }
    }

    /// Opens System Settings at the Full Disk Access list, in front. System Sentinel is already
    /// in that list (it looked for its access at launch), so turning on its switch is all it takes.
    static func showFullDiskAccess() {
        let url = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        showSettings(url)
        // Seen on a work Mac: System Settings opened at Privacy & Security, not the list.
        // Asked again once it is up, it goes to the list; already there, nothing changes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { NSWorkspace.shared.open(URL(string: url)!) }
    }

    /// System Sentinel's own page in Notifications settings.
    static func showNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? "consulting.cloudscale.systemsentinel"
        showSettings("x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
    }

    /// Asks macOS; if it will not show its prompt (turned down before), opens the settings.
    func askNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            Task { @MainActor in
                self.refresh()
                if !ok { Permissions.showNotificationSettings() }
            }
        }
    }

    static func showSettings(_ url: String) {
        NSWorkspace.shared.open(URL(string: url)!)
        // Opening a URL leaves System Settings behind this app's window; bring it forward.
        for delay in [0.5, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.activate()
            }
        }
    }

    /// macOS only asks about an app that is running, so it is opened hidden first if needed.
    nonisolated static func askAutomation(_ id: String) async {
        if NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            cfg.hides = true
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
        await MainActor.run { NSApp.activate(ignoringOtherApps: true) }
        _ = byScript(id, timeout: 120)
    }

    /// Asks the app for its name with a real Apple Event, which is what makes macOS show its
    /// "wants to control" question. AEDeterminePermissionToAutomateTarget waits for good on some
    /// Macs (seen with Terminal), so this is the one that is trusted. nil: no answer in time.
    nonisolated static func byScript(_ id: String, timeout: TimeInterval) -> OSStatus? {
        let out = sh("/usr/bin/osascript", ["-e", "tell application id \"\(id)\" to get name"], timeout: timeout)
        let status: OSStatus?
        if out.contains("-1743") { status = OSStatus(errAEEventNotPermitted) }
        else if out.contains("-1744") { status = OSStatus(errAEEventWouldRequireUserConsent) }
        else if out.isEmpty || out.contains("execution error") { status = nil }
        else { status = noErr }
        if let status { UserDefaults.standard.set(Int(status), forKey: "perm.ae.\(id)") }
        return status
    }

    /// The last answer a real Apple Event got, for when the quick check does not come back.
    nonisolated static func remembered(_ id: String) -> OSStatus? {
        (UserDefaults.standard.object(forKey: "perm.ae.\(id)") as? Int).map { OSStatus($0) }
    }

    /// Places only Full Disk Access opens. Reading them never shows a prompt.
    nonisolated static let fdaProbes = ["Library/Application Support/com.apple.TCC/TCC.db", "Library/Safari", "Library/Mail",
                                        "Library/Messages", ".Trash", "Library/Containers/com.apple.stocks"]

    /// What each probe gave: "read", "blocked" or "missing", for Diagnostics.
    nonisolated static func fdaProbe() -> [(path: String, result: String)] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return fdaProbes.map { p in
            let path = home.appendingPathComponent(p).path
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &dir) else { return (p, "missing") }
            if dir.boolValue { return (p, (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil ? "read" : "blocked") }
            let fd = open(path, O_RDONLY)
            if fd >= 0 { close(fd); return (p, "read") }
            return (p, "blocked")
        }
    }

    /// Granted when any of the places opens. Until 1.0.47 only the first one found was asked,
    /// and Storage asked the Trash alone, so one odd folder could keep the banner up for good.
    nonisolated static func hasFullDiskAccess() -> Bool {
        fdaProbe().contains { $0.result == "read" }
    }

    /// Whether this app may send Apple Events to `bundleID`; with `ask`, macOS shows its prompt.
    /// What macOS said about controlling each app. Asked off the main thread with a time limit:
    /// macOS waits for the app itself to answer, and one that does not (seen with Terminal)
    /// froze System Sentinel at launch.
    private var automationStates: [String: State] = [:]
    private var automationChecking = false

    private func checkAutomation(_ ids: [String]) {
        guard !automationChecking else { return }
        automationChecking = true
        Task.detached(priority: .utility) {
            var out: [String: State] = [:]
            for id in ids {
                switch Self.automationWithin(id, seconds: 3) {
                case noErr: out[id] = .granted
                case OSStatus(errAEEventNotPermitted): out[id] = .denied
                case OSStatus(errAEEventWouldRequireUserConsent): out[id] = .notAsked
                default:
                    // Not running, or the check did not come back: the last real answer, if any.
                    switch Self.remembered(id) {
                    case noErr: out[id] = .granted
                    case OSStatus(errAEEventNotPermitted): out[id] = .denied
                    default: out[id] = .unknown
                    }
                }
            }
            let found = out
            await MainActor.run {
                self.automationChecking = false
                if found != self.automationStates { self.automationStates = found; self.refresh() }
            }
        }
    }

    /// Apps whose check has not come back yet. They are not asked again until it does, so a
    /// stuck app costs one waiting thread, not one more every 20 seconds.
    nonisolated(unsafe) private static var waiting = Set<String>()
    nonisolated private static let waitingLock = NSLock()

    /// nil when the app has not answered within the time limit.
    nonisolated static func automationWithin(_ bundleID: String, seconds: Double, ask: Bool = false) -> OSStatus? {
        waitingLock.lock()
        if waiting.contains(bundleID) { waitingLock.unlock(); return nil }
        waiting.insert(bundleID)
        waitingLock.unlock()
        let done = DispatchSemaphore(value: 0)
        let box = StatusBox()
        DispatchQueue.global(qos: .utility).async {
            box.value = automation(bundleID, ask: ask)
            waitingLock.lock(); waiting.remove(bundleID); waitingLock.unlock()
            done.signal()
        }
        return done.wait(timeout: .now() + seconds) == .timedOut ? nil : box.value
    }

    private final class StatusBox: @unchecked Sendable { var value: OSStatus = noErr }

    nonisolated static func automation(_ bundleID: String, ask: Bool) -> OSStatus {
        var addr = AEAddressDesc()
        let bytes = Array(bundleID.utf8)
        let made = bytes.withUnsafeBufferPointer { AECreateDesc(typeApplicationBundleID, $0.baseAddress, $0.count, &addr) }
        guard made == noErr else { return OSStatus(made) }
        defer { AEDisposeDesc(&addr) }
        return AEDeterminePermissionToAutomateTarget(&addr, typeWildCard, typeWildCard, ask)
    }
}

/// On every tab until everything is granted or the user says not now.
struct PermissionsBanner: View {
    @ObservedObject var permissions: Permissions
    private let tint = Color(hex: "#7c3aed")

    var body: some View {
        let missing = permissions.missing
        // Only Full Disk Access left, and its settings were opened: the switch is probably on
        // already, waiting for the app to start again. Sending you back there again is the loop.
        let waiting = permissions.fdaOpened && missing.map(\.id) == ["fda"]
        HStack(spacing: 12) {
            Image(systemName: "checkmark.shield.fill").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text("Finish setting up: \(missing.count) permission\(missing.count == 1 ? "" : "s") to go").font(.headline).foregroundStyle(.white)
                Text(waiting ? (permissions.fdaStale ? Permissions.staleAdvice
                                                     : "Switched System Sentinel on in Full Disk Access? macOS applies it only when System Sentinel opens again: click Reopen.")
                             : "Grant them once now so macOS does not interrupt you later: \(missing.map(\.title).joined(separator: ", ")).")
                    .font(.callout).foregroundStyle(.white).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                if missing.contains(where: { $0.id == "fda" }) {
                    Button { PermissionDiagnoseWindow.show() } label: {
                        Label("Diagnose Permission Issue", systemImage: "stethoscope")
                            .font(.callout.weight(.medium)).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().strokeBorder(.white.opacity(0.8), lineWidth: 1))
                    }
                    .buttonStyle(.plain).padding(.top, 4)
                    .tip("Shows why Full Disk Access is not taking effect: which copy is running, how it is signed, other copies, what macOS logged, and every launch and reopen")
                }
            }
            Spacer(minLength: 6)
            Button { permissions.dismissed = true } label: {
                Text("Not now").font(.callout.weight(.medium)).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().strokeBorder(.white.opacity(0.8), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .tip("Hide this banner. Settings, Permissions has the same buttons")
            Button { permissions.showWindow() } label: {
                Label("Review", systemImage: "list.bullet.rectangle")
                    .font(.callout.weight(.medium)).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().strokeBorder(.white.opacity(0.8), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .tip("Every permission on one screen: what each is for, and which are allowed")
            if waiting {
                Button { permissions.openFullDiskAccess() } label: {
                    Label("Open settings", systemImage: "gearshape")
                        .font(.callout.weight(.medium)).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Capsule().strokeBorder(.white.opacity(0.8), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .tip("Open Full Disk Access in System Settings, to check System Sentinel's switch is on")
                Button { Permissions.confirmReopen() } label: {
                    Label("Reopen", systemImage: "arrow.clockwise")
                        .font(.callout.weight(.semibold)).foregroundStyle(tint)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(.white))
                }
                .buttonStyle(.plain)
                .tip("Quit and open System Sentinel again, so macOS applies Full Disk Access. Asks first")
            } else {
                Button { permissions.requestAll() } label: {
                    Label("Grant all", systemImage: "hand.raised.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(tint)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(.white))
                }
                .buttonStyle(.plain)
                .tip("Ask macOS for each missing permission in turn, then open Full Disk Access in System Settings")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint))
    }
}

/// Settings: each permission, whether it is granted, and a button to fix it.
struct PermissionsCard: View {
    @ObservedObject var permissions: Permissions

    var body: some View {
        Card(title: "Permissions", symbol: "checkmark.shield.fill", tint: Color(hex: "#7c3aed"),
             trailing: AnyView(HStack(spacing: 10) {
                 Button("Check again") { permissions.refresh() }.buttonStyle(.link).font(.caption)
                 Button("Show all") { permissions.showWindow() }.buttonStyle(.link).font(.caption)
                     .tip("Every permission on one screen, with Grant All")
             })) {
            ForEach(permissions.items) { p in
                HStack(spacing: 10) {
                    Image(systemName: p.state == .granted ? "checkmark.circle.fill" : (p.state == .denied ? "xmark.circle.fill" : "circle.dashed"))
                        .font(.title3).foregroundStyle(p.state == .granted ? Tab.battery.color : (p.state == .denied ? Theme.heat(100) : .secondary))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.title).font(.callout.weight(.semibold))
                        Text(p.why).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if p.state != .granted {
                        Button(p.state == .denied || p.id == "fda" ? "Open settings" : "Allow") { permissions.request(p) }
                        if p.id == "fda", permissions.fdaOpened {
                            Button("Reopen") { Permissions.confirmReopen() }
                                .tip("Switched on already? macOS applies Full Disk Access when System Sentinel opens again. Asks first")
                        }
                    }
                    Button("Test") { permissions.test(p) }
                        .tip(p.id == "notifications" ? "Sends a test notification." : "Checks that the permission works now.")
                }
                if p.id == "notifications", p.state == .granted { NotificationStyleRow(permissions: permissions) }
                if let t = permissions.tested[p.id] {
                    Label(t.text, systemImage: t.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(t.ok ? Tab.battery.color : Theme.heat(100))
                        .padding(.leading, 34).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text("Admin password prompts (purge memory, Low Power Mode, killing root processes) cannot be granted in advance: macOS asks each time, by design. Permissions stay granted across updates as long as the app is signed with the same certificate.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// How notifications show up, and the two settings that stop them popping up: the alert
/// style and Focus (Do Not Disturb keeps them silent in Notification Centre).
private struct NotificationStyleRow: View {
    @ObservedObject var permissions: Permissions
    var body: some View {
        let style: String = switch permissions.alertStyle {
        case .alert: "Alerts (stay until dismissed)"
        case .banner: "Banners (pop up for a few seconds)"
        case .some(.none): "Off: only listed in Notification Centre"
        default: "checking…"
        }
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Pops up as: \(style)").font(.caption).foregroundStyle(permissions.alertStyle == UNAlertStyle.none ? Theme.heat(100) : .secondary)
                Spacer()
                Button("Change") { Permissions.showNotificationSettings() }.buttonStyle(.link).font(.caption)
                    .tip("Open System Sentinel's page in Notifications settings")
            }
            HStack(spacing: 6) {
                Text("A Focus such as Do Not Disturb holds them silently in Notification Centre unless System Sentinel is an allowed app.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Allow through Focus") { Permissions.showFocusSettings() }.buttonStyle(.link).font(.caption)
                    .tip("Open Focus settings: add System Sentinel to a Focus's allowed apps")
            }
        }
        .padding(.leading, 34)
    }
}

/// The banner, only while something is missing and it has not been put off.
struct PermissionsGate: View {
    @ObservedObject var permissions: Permissions
    var body: some View {
        if !permissions.dismissed, !permissions.missing.isEmpty { PermissionsBanner(permissions: permissions) }
    }
}

/// Every permission on one screen with Grant All, in its own window (copied from Easy FTP's).
struct PermissionsSheet: View {
    @ObservedObject var permissions: Permissions
    var close: () -> Void = {}
    private let poll = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield.fill").font(.system(size: 30)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Permissions").font(.title2.weight(.bold))
                    Text("macOS asks for each one; System Sentinel never gets more than you allow.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(permissions.items) { p in row(p) }
                }
                .padding(20)
            }
            Divider()
            HStack {
                Button("Open Privacy Settings") { Permissions.showSettings("x-apple.systempreferences:com.apple.preference.security?Privacy") }
                Spacer()
                Button("Done") { close() }.keyboardShortcut(.cancelAction)
                Button("Grant All") { permissions.requestAll() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(permissions.missing.isEmpty)
            }
            .controlSize(.large)
            .padding(16)
        }
        .frame(width: 600)
        .onReceive(poll) { _ in permissions.refresh() }
    }

    private func row(_ p: Permissions.Item) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: p.symbol).font(.system(size: 18)).foregroundStyle(Color.accentColor).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(p.title).font(.headline)
                    if p.optional {
                        Text("OPTIONAL").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.6)))
                    }
                }
                Text(p.why).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            switch p.state {
            case .granted:
                Label("Allowed", systemImage: "checkmark.circle.fill").font(.callout.weight(.semibold)).foregroundStyle(.green)
            case .denied:
                Button(p.id == "fda" ? "Open Settings" : "Fix in Settings") { permissions.request(p) }
            case .notAsked:
                HStack(spacing: 6) {
                    Button(p.id == "fda" ? "Open Settings" : "Allow") { permissions.request(p) }
                    if p.id == "fda", permissions.fdaOpened {
                        Button("Reopen") { Permissions.confirmReopen() }
                            .tip("Switched on already? macOS applies Full Disk Access when System Sentinel opens again. Asks first")
                    }
                }
            case .unknown:
                Button("Allow") { permissions.request(p) }
                    .tip("macOS can only say once the app is running; Allow opens it in the background and asks")
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.2)))
    }
}

@MainActor
enum PermissionsWindow {
    private static var window: NSWindow?

    static func show(_ permissions: Permissions) {
        permissions.refresh()
        if window == nil {
            let host = NSHostingController(rootView: PermissionsSheet(permissions: permissions) { PermissionsWindow.window?.close() })
            let w = NSWindow(contentViewController: host)
            w.title = "System Sentinel Permissions"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 600, height: 720))
            w.center()
            w.dropContentOnClose { window = nil }
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
