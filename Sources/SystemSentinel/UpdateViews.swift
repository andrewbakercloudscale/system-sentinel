import AppKit
import os
import SentinelCore
import SwiftUI
import UserNotifications

enum UpdateState: Equatable {
    case idle, checking, upToDate, installing
    case failed(String)
}

extension Model {
    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    func scheduleUpdateChecks() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            if self?.autoUpdateCheck == true { self?.checkForUpdates(manual: false) }
        }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                if self?.autoUpdateCheck == true { self?.checkForUpdates(manual: false) }
            }
        }
        updateTimer?.tolerance = 600
    }

    /// `manual` reports the outcome on screen, in the window named by `surface`; the automatic
    /// check stays quiet unless it finds one.
    func checkForUpdates(manual: Bool, surface: String = "main") {
        if Managed.noSelfUpdate {
            if manual { showToast(Toast(ok: false, title: "Updates come from IT", detail: Managed.off)) }
            return
        }
        if Managed.updateURLInvalid {
            updateState = .failed("Your organisation's UpdateURL is not an https address, so no update was checked.")
            return
        }
        guard updateState != .checking, updateState != .installing else { return }
        updateState = .checking
        let mine = Model.appVersion
        let source = Managed.updateSource
        Task.detached {
            let result = Updates.latest(from: source)
            // GitHub's commit list only when updates come from GitHub: a company server says nothing about it.
            let changes = source == .gitHub ? Updates.changes(since: mine) : nil
            await MainActor.run {
                self.changes = changes
                self.lastUpdateCheck = Date().timeIntervalSince1970
                switch result {
                case .success(let rel):
                    self.taskHealth.ran(.updateCheck)
                    Model.updateRetries = 0
                    if Updates.isNewer(rel.version, than: Model.appVersion) {
                        self.update = rel
                        self.updateState = .idle
                        self.announce(rel)
                    } else {
                        self.update = nil
                        self.updateState = .upToDate
                        if manual { self.showToast(Toast(ok: true, title: "System Sentinel is up to date", detail: "You have the latest version, v\(Model.appVersion).", surface: surface)) }
                    }
                case .failure(let e):
                    self.updateState = .failed(e.text)
                    Diagnostics.report("update", "Update check failed: \(e.text)")
                    self.retryUpdateCheck()
                    if manual { self.showToast(Toast(ok: false, title: "Could not check for updates", detail: e.text, surface: surface)) }
                }
            }
        }
    }

    /// Failed checks are nearly always a network that was down for a moment (asleep, between
    /// Wi-Fi networks, a VPN reconnecting): try again after 2, 5 and 15 minutes rather than
    /// waiting 6 hours with "Could not check" on screen.
    nonisolated(unsafe) static var updateRetries = 0
    private func retryUpdateCheck() {
        let waits: [Double] = [120, 300, 900]
        guard autoUpdateCheck, Model.updateRetries < waits.count else { return }
        let wait = waits[Model.updateRetries]
        Model.updateRetries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, case .failed = self.updateState else { return }
            self.checkForUpdates(manual: false)
        }
    }

    private func announce(_ rel: Updates.Release) {
        guard notifiedUpdate != rel.version else { return }
        notifiedUpdate = rel.version
        let content = UNMutableNotificationContent()
        content.title = "System Sentinel \(rel.version) is available"
        let new = Updates.highlights(rel.notes, max: 2)
        content.body = (new.isEmpty ? "" : new.joined(separator: " ") + " ") + "Click to install."
        content.categoryIdentifier = "info"
        content.threadIdentifier = "updates"
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "update-\(rel.version)", content: content, trigger: nil))
    }

    /// Downloads the release, quits, and a small script swaps the new copy in and reopens it.
    /// Downloads the latest release and installs it even when it is this same version: a
    /// repair, and a way to try the installer.
    func reinstallLatest() {
        if Managed.noSelfUpdate { return showToast(Toast(ok: false, title: "Updates come from IT", detail: Managed.off)) }
        guard updateState != .checking, updateState != .installing else { return }
        updateState = .checking
        let source = Managed.updateSource
        Task.detached {
            let result = Updates.latest(from: source)
            await MainActor.run {
                self.updateState = .idle
                switch result {
                // Never older than this copy: a release marked latest by mistake (or by someone
                // with access to the repository) must not roll every Mac back.
                case .success(let rel) where Updates.isNewer(Model.appVersion, than: rel.version):
                    self.showToast(Toast(ok: false, title: "Not reinstalled", detail: "The latest release, \(rel.version), is older than this copy (\(Model.appVersion))."))
                case .success(let rel): self.installUpdate(rel)
                case .failure(let e):
                    self.updateState = .failed(e.text)
                    self.showToast(Toast(ok: false, title: "Could not reach \(source.name)", detail: e.text))
                }
            }
        }
    }

    func installUpdate(_ release: Updates.Release? = nil) {
        if Managed.noSelfUpdate { return showToast(Toast(ok: false, title: "Updates come from IT", detail: Managed.off)) }
        guard let rel = release ?? update, updateState != .installing else { return }
        // Never older than this copy, whichever way the install was reached.
        if Updates.isNewer(Model.appVersion, than: rel.version) {
            Log.update.error("refused to install \(rel.version, privacy: .public): older than this copy \(Model.appVersion, privacy: .public)")
            return showToast(Toast(ok: false, title: "Not installed", detail: "\(rel.version) is older than this copy (\(Model.appVersion))."))
        }
        let installed = Bundle.main.bundlePath
        guard installed.hasSuffix(".app") else {
            showToast(Toast(ok: false, title: "Not running from an app bundle", detail: "Download the DMG and install it by hand.",
                            linkTitle: "Download the DMG", link: Managed.manualDownload))
            return
        }
        updateState = .installing
        Task.detached {
            let result = Updates.download(rel)
            await MainActor.run {
                switch result {
                case .failure(let e):
                    Log.update.error("download of \(rel.version, privacy: .public) failed: \(e.text, privacy: .public)")
                    self.updateState = .failed(e.text)
                    self.showToast(Toast(ok: false, title: "Update not installed", detail: e.text,
                                         linkTitle: "Download the DMG", link: Managed.manualDownload))
                case .success(let app):
                    if let why = Updates.verify(app, version: rel.version, bundleID: Bundle.main.bundleIdentifier ?? "") {
                        Log.update.error("download of \(rel.version, privacy: .public) refused: \(why, privacy: .public)")
                        self.updateState = .failed(why)
                        self.showToast(Toast(ok: false, title: "Update not installed", detail: why + " Download the DMG, open it and drag the app into Applications.",
                                             linkTitle: "Download the DMG", link: Managed.manualDownload))
                        return
                    }
                    // In the download's own private folder, not a fixed name in the temp folder.
                    let script = app.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("swap.sh")
                    guard let requirement = Updates.ownRequirement() else {
                        self.updateState = .failed("This copy's signature could not be read.")
                        return
                    }
                    let text = Updates.swapScript(pid: ProcessInfo.processInfo.processIdentifier, newApp: app.path, installedAt: installed, requirement: requirement)
                    do {
                        try text.write(to: script, atomically: true, encoding: .utf8)
                        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
                        let p = Process()
                        p.executableURL = URL(fileURLWithPath: "/bin/bash")
                        p.arguments = [script.path]
                        p.standardOutput = FileHandle.nullDevice
                        p.standardError = FileHandle.nullDevice
                        try p.run()
                    } catch {
                        self.updateState = .failed("Could not start the installer: \(error.localizedDescription)")
                        self.showToast(Toast(ok: false, title: "Update not installed", detail: "Could not start the installer: \(error.localizedDescription)"))
                        return
                    }
                    Log.update.notice("installing \(rel.version, privacy: .public) over \(Model.appVersion, privacy: .public): signature checked, relaunching")
                    FileManager.default.createFile(atPath: Model.updateMarker.path, contents: Data(rel.version.utf8))
                    let note = UNMutableNotificationContent()
                    note.title = "System Sentinel"
                    note.subtitle = "Restarting to update"
                    note.body = "Installing v\(rel.version). Back in a few seconds."
                    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "restarting", content: note, trigger: nil))
                    // A moment for the notification to show; quitting saves the history (see saveOnQuit).
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { NSApplication.shared.terminate(nil) }
                }
            }
        }
    }

    var updateCheckedText: String {
        guard lastUpdateCheck > 0 else { return "Not checked yet" }
        let d = Date(timeIntervalSince1970: lastUpdateCheck)
        return "Last checked " + RelativeDateTimeFormatter().localizedString(for: d, relativeTo: Date())
    }
}

/// At the top of every tab while a newer version is out: hard to miss on purpose.
struct UpdateBanner: View {
    @ObservedObject var model: Model
    let rel: Updates.Release
    /// The version whose banner was dismissed. The next version brings it back; Settings still
    /// shows the update.
    @AppStorage("dismissedUpdate") private var dismissed = ""
    private let tint = Color(hex: "#2563eb")

    var body: some View {
        if dismissed != rel.version { banner }
    }

    private var banner: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text("Update available: v\(rel.version)").font(.headline).foregroundStyle(.white)
                let new = Updates.highlights(rel.notes, max: 2)
                let count = model.changes.map { " \($0.ahead) change\($0.ahead == 1 ? "" : "s") since yours." } ?? ""
                if case .failed = model.updateState {
                    // The reason is in the toast and in Settings; here, what to do.
                    Text("It could not install itself. Download the DMG, open it and drag the app into Applications.")
                        .font(.callout.weight(.medium)).foregroundStyle(.white).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text((new.isEmpty ? "You have v\(Model.appVersion).\(count)" : "You have v\(Model.appVersion).\(count) New: " + new.joined(separator: " ")))
                        .font(.caption).foregroundStyle(.white.opacity(0.92)).lineLimit(2)
                }
            }
            Spacer(minLength: 6)
            if let page = rel.page {
                Button { NSWorkspace.shared.open(page) } label: {
                    Text("Release notes").font(.callout.weight(.medium)).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Capsule().strokeBorder(.white.opacity(0.8), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            if case .failed = model.updateState {
                Button { NSWorkspace.shared.open(Managed.manualDownload) } label: {
                    Label("Download the DMG", systemImage: "arrow.down.circle.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(Color(hex: "#16a34a")))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.8), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .tip("Download the latest version to install by hand")
            }
            Button {
                model.confirmInstallUpdate()
            } label: {
                Group {
                    if model.updateState == .installing {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Installing…") }
                    } else {
                        Label("Install and relaunch", systemImage: "arrow.down.to.line")
                    }
                }
                .font(.callout.weight(.semibold)).foregroundStyle(tint)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(.white))
            }
            .buttonStyle(.plain)
            .disabled(model.updateState == .installing)
            Button { dismissed = rel.version } label: {
                Image(systemName: "xmark").font(.callout.weight(.bold)).foregroundStyle(.white)
                    .frame(width: 26, height: 26).background(Circle().fill(.white.opacity(0.2)))
            }
            .buttonStyle(.plain)
            .tip("Hide until the next version. Settings still has Install.")
            .accessibilityLabel("Hide")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint))
    }
}

struct UpdatesCard: View {
    @ObservedObject var model: Model
    @Binding var auto: Bool

    var body: some View {
        Card(title: "Updates", symbol: "arrow.down.circle", tint: Color(hex: "#2563eb")) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { updateStatus; Spacer(); HStack(spacing: 10) { updateButtons }.fixedSize() }
                VStack(alignment: .leading, spacing: 8) { updateStatus; HStack(spacing: 10) { updateButtons }.fixedSize() }
            }
            ChangesList(changes: model.changes)
            if case .failed(let why) = model.updateState {
                HStack(spacing: 10) {
                    Text(why + (auto && Model.updateRetries < 3 ? " Trying again in a few minutes." : "")).font(.callout).foregroundStyle(Color(hex: "#b45309")).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button { NSWorkspace.shared.open(Managed.manualDownload) } label: {
                        Label("Download the DMG", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent).tint(Color(hex: "#16a34a"))
                    .tip("Download the latest version to install by hand")
                }
            }
            Toggle("Check automatically (at launch and every 6 hours) and notify me", isOn: $auto).toggleStyle(.sentinel)
            Text(Managed.updateURL.map { "Updates come from your organisation's server, \($0.host ?? $0.absoluteString) (set by IT). Install and relaunch downloads the new version, checks its SHA-256 and signature, replaces this copy and reopens it." }
                 ?? "Updates come from the GitHub releases. Install and relaunch downloads the new version, checks its signature, replaces this copy and reopens it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var updateStatus: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(status).font(.callout.weight(.semibold)).foregroundStyle(statusColor)
            Text("You have v\(Model.appVersion)  ·  \(model.updateCheckedText)").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var updateButtons: some View {
        if model.update != nil {
            Button("Install and relaunch") { model.confirmInstallUpdate() }
                .tip("Download the new version, check it, install it and reopen. Asks first")
                .buttonStyle(.borderedProminent).tint(Color(hex: "#16a34a"))
                .disabled(model.updateState == .installing)
        }
        Button("Reinstall…") {
            Confirm.ask("Reinstall System Sentinel?", "Downloads the latest release from \(Managed.updateSource.name) and replaces this copy.",
                        symbol: "arrow.down.circle.fill", tint: Tab.settings.color,
                        points: ["Checks the download's signature before installing.", "Quits and reopens in a few seconds.",
                                 "Settings and history are kept."], button: "Reinstall") { model.reinstallLatest() }
        }
        .tip("Download and install the latest release again, even if you already have it")
        .buttonStyle(.bordered).tint(Tab.events.color)
        .disabled(model.updateState == .checking || model.updateState == .installing)
        Button {
            model.checkForUpdates(manual: true)
        } label: {
            if model.updateState == .checking {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking…") }
            } else {
                Label("Check for updates", systemImage: "arrow.clockwise")
            }
        }
        .buttonStyle(.borderedProminent).tint(Color(hex: "#2563eb"))
        .disabled(model.updateState == .checking || model.updateState == .installing)
    }

    private var status: String {
        if let u = model.update { return "Version \(u.version) is available" }
        switch model.updateState {
        case .checking: return "Checking…"
        case .installing: return "Installing…"
        case .failed: return "Could not check"
        case .upToDate: return "Up to date"
        case .idle: return model.lastUpdateCheck > 0 ? "Up to date" : "Not checked yet"
        }
    }

    private var statusColor: Color {
        if model.update != nil { return Color(hex: "#2563eb") }
        if case .failed = model.updateState { return Color(hex: "#b45309") }
        return .primary
    }
}

/// "N changes on GitHub since your version", the newest few, and links to them and to the
/// latest files.
struct ChangesList: View {
    let changes: Updates.Changes?
    @State private var showAll = false
    private let tint = Color(hex: "#2563eb")

    var body: some View {
        if let c = changes {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(c.ahead == 0 ? "No changes on GitHub since v\(Model.appVersion)"
                                      : "\(c.ahead) change\(c.ahead == 1 ? "" : "s") on GitHub since v\(Model.appVersion), \(c.files) file\(c.files == 1 ? "" : "s")")
                        .font(.callout.weight(.semibold)).foregroundStyle(c.ahead == 0 ? Color.primary : tint)
                    Spacer()
                    if c.ahead > 0, let page = c.page { link("See the changes", "plus.forwardslash.minus", page) }
                    link("Latest files", "folder", Updates.latestFiles)
                    link("All releases", "shippingbox", Updates.releasesPage)
                }
                ForEach(showAll ? c.commits : Array(c.commits.prefix(5))) { m in
                    HStack(spacing: 8) {
                        Text(m.sha).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Text(m.title).font(.caption).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        if let d = m.date {
                            Text(RelativeDateTimeFormatter().localizedString(for: d, relativeTo: Date())).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if c.commits.count > 5 {
                    Button(showAll ? "Show fewer" : "Show all \(c.commits.count)") { showAll.toggle() }.buttonStyle(.link).font(.caption)
                }
                if c.ahead > 0 {
                    Text("Changes reach you when they are released; ones newer than the latest release are not in Install or Reinstall yet.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.07)))
        } else {
            HStack(spacing: 8) {
                link("Latest files", "folder", Updates.latestFiles)
                link("All releases", "shippingbox", Updates.releasesPage)
            }
        }
    }

    private func link(_ title: String, _ symbol: String, _ url: URL) -> some View {
        Button { NSWorkspace.shared.open(url) } label: {
            Label(title, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(tint)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(tint.opacity(0.13)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .tip(url.absoluteString)
    }
}

/// `SystemSentinel --check-update-url https://bucket.s3.region.amazonaws.com/system-sentinel/`
/// checks an update folder the way an installed copy would, without opening the app: reads
/// latest.json, downloads the zip, checks its SHA-256, and checks its signature against this
/// copy's. For IT, before setting UpdateURL. Prints what it found; exits 0 when all passes.
@MainActor
enum UpdateCheckCLI {
    static func runIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--check-update-url") else { return }
        func out(_ s: String) { FileHandle.standardOutput.write(Data((s + "\n").utf8)) }
        guard args.indices.contains(i + 1), let base = Updates.serverURL(args[i + 1]) else {
            out("FAIL  not an https folder URL: \(args.indices.contains(i + 1) ? args[i + 1] : "(missing)")")
            exit(2)
        }
        out("==    \(base.absoluteString)\(Updates.manifestName)")
        let rel: Updates.Release
        switch Updates.latest(from: .server(base)) {
        case .failure(let e): out("FAIL  \(e.text)"); exit(1)
        case .success(let r): rel = r
        }
        out("ok    manifest: version \(rel.version), zip \(rel.zip?.lastPathComponent ?? "?"), sha256 \(rel.sha256?.prefix(12) ?? "?")…")
        let app: URL
        switch Updates.download(rel) {
        case .failure(let e): out("FAIL  \(e.text)"); exit(1)
        case .success(let a): app = a
        }
        out("ok    downloaded, SHA-256 matches")
        if let why = Updates.verify(app, version: rel.version, bundleID: Bundle.main.bundleIdentifier ?? "consulting.cloudscale.systemsentinel") {
            out("FAIL  \(why)")
            out("      This copy's signer: \(Updates.ownRequirement() ?? "unreadable")")
            exit(1)
        }
        out("ok    signed by the same signer as this copy: installed copies would accept it")
        out(Updates.isNewer(rel.version, than: Model.appVersion) ? "==    newer than this copy (\(Model.appVersion)): it would be offered as an update"
                                                                 : "==    not newer than this copy (\(Model.appVersion)): nothing would be offered")
        exit(0)
    }
}
