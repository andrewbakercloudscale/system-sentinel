import AppKit
import Foundation
import SentinelCore
import SwiftUI

/// Everything needed to see why macOS keeps saying Full Disk Access is off when its switch is
/// on: which copy of the app is running, how it is signed, what each protected place answered,
/// every other copy on the Mac, and what macOS's privacy service (TCC) logged about this app.
/// A running log of permission checks is kept in permissions.log beside the other logs.
enum PermissionLog {
    static let bundleID = Bundle.main.bundleIdentifier ?? "consulting.cloudscale.systemsentinel"

    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SystemSentinel/permissions.log")
    }

    private static let queue = DispatchQueue(label: "permission.log")
    nonisolated(unsafe) private static var lastLine = ""

    /// One line per launch and per change in what the checks found; repeats are skipped.
    static func note(_ event: String, force: Bool = false, wait: Bool = false) {
        let work = {
            let probes = Permissions.fdaProbe().map { "\($0.path)=\($0.result)" }.joined(separator: " ")
            let flags = "opened=\(UserDefaults.standard.bool(forKey: "perm.fdaOpened")) reopened=\(UserDefaults.standard.bool(forKey: "perm.fdaReopened"))"
            let body = "\(event) | \(probes) | \(flags)"
            guard force || body != lastLine else { return }
            lastLine = body
            let line = ISO8601DateFormatter().string(from: Date()) + " " + body + "\n"
            let url = fileURL
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
            // Keep it small: the last 2,000 lines.
            if let s = try? String(contentsOf: url, encoding: .utf8) {
                let lines = s.split(separator: "\n", omittingEmptySubsequences: true)
                if lines.count > 2_500 { try? (lines.suffix(2_000).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8) }
            }
        }
        if wait { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    /// Runs a tool and returns what it printed on both outputs, with its exit status when not 0.
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 20) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        do { try p.run() } catch { return "(could not run \(exe): \(error.localizedDescription))" }
        var data = Data()
        let reader = DispatchQueue(label: "permission.log.read")
        reader.async { data = out.fileHandleForReading.readDataToEndOfFile() }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); return "(timed out after \(Int(timeout)) s)" }
        reader.sync {}
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return p.terminationStatus == 0 ? text : text + "\n(exit \(p.terminationStatus))"
    }

    private static func indent(_ s: String) -> String {
        s.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }.joined(separator: "\n")
    }

    /// How a copy is signed: authority, team, cdhash, and the requirement TCC stores for it.
    static func signature(_ path: String) -> String {
        let info = run("/usr/bin/codesign", ["-dvv", path]).split(separator: "\n")
            .filter { ["Identifier=", "Authority=", "TeamIdentifier=", "CDHash=", "Signature=", "Timestamp=", "Notarization", "Format="].contains(where: $0.hasPrefix) }
            .joined(separator: "\n")
        let req = run("/usr/bin/codesign", ["-dr", "-", path])
        let gate = run("/usr/sbin/spctl", ["-a", "-vv", path])
        let version = Bundle(path: path).map { b in
            "\(b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (\(b.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))"
        } ?? "?"
        let mod = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date).map { "\($0)" } ?? "?"
        return [path, "  version \(version), modified \(mod)", indent(info.isEmpty ? "(not signed)" : info),
                "  designated requirement:", indent(req), "  Gatekeeper:", indent(gate)].joined(separator: "\n")
    }

    /// Every System Sentinel on the Mac: Spotlight's list plus the usual places.
    static func copies() -> [String] {
        var found = run("/usr/bin/mdfind", ["kMDItemCFBundleIdentifier == '\(bundleID)'"]).split(separator: "\n").map(String.init)
            .filter { $0.hasSuffix(".app") }
        let home = NSHomeDirectory()
        for p in ["/Applications/System Sentinel.app", home + "/Applications/System Sentinel.app",
                  home + "/Downloads/System Sentinel.app", home + "/Desktop/System Sentinel.app"]
        where FileManager.default.fileExists(atPath: p) { found.append(p) }
        let running = Bundle.main.bundlePath
        var seen = Set<String>(), list = [running]
        seen.insert(running)
        for p in found where !seen.contains(p) { seen.insert(p); list.append(p) }
        return list
    }

    /// What the TCC databases say about this app. Readable only once Full Disk Access works,
    /// so in the broken case this says so; the TCC log below is the part that still works.
    static func tccRows() -> String {
        var out: [String] = []
        for db in ["/Library/Application Support/com.apple.TCC/TCC.db",
                   NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"] {
            let q = "select service, auth_value, auth_reason, datetime(last_modified,'unixepoch'), hex(csreq) from access where client = '\(bundleID)' or client like '%System Sentinel%';"
            let r = run("/usr/bin/sqlite3", ["-readonly", db, q])
            out.append("  \(db):")
            var rows: [String] = []
            for line in r.split(separator: "\n") {
                let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard f.count == 5 else { rows.append("    " + line); continue }
                rows.append("    \(f[0]) auth=\(f[1]) (2 = allowed, 0 = denied) reason=\(f[2]) changed \(f[3]) UTC")
                rows.append("      stored requirement: " + decode(csreqHex: f[4]))
            }
            out.append(rows.isEmpty ? "    (no rows for System Sentinel)" : rows.joined(separator: "\n"))
        }
        return out.joined(separator: "\n")
    }

    private static func decode(csreqHex hex: String) -> String {
        guard !hex.isEmpty else { return "(none)" }
        var bytes = [UInt8](), chars = Array(hex)
        var i = 0
        while i + 1 < chars.count { if let b = UInt8(String(chars[i...i + 1]), radix: 16) { bytes.append(b) }; i += 2 }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ss-csreq-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (try? Data(bytes).write(to: tmp)) != nil else { return hex }
        return run("/usr/bin/csreq", ["-r", tmp.path, "-t"])
    }

    /// The whole report, as plain text. Slow (a few seconds): run it off the main thread.
    static func report() -> String {
        var s: [String] = []
        let now = Date()
        s.append("System Sentinel permission report, \(ISO8601DateFormatter().string(from: now))")
        s.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), user \(NSUserName()) (uid \(getuid()))")
        s.append("Running: \(Bundle.main.bundlePath)")
        s.append("Executable: \(Bundle.main.executablePath ?? "?")  pid \(getpid())  started \(launched)")
        let translocated = Bundle.main.bundlePath.contains("/AppTranslocation/")
        s.append("App Translocation (running from a random read-only copy): \(translocated ? "YES: move the app to Applications" : "no")")
        let q = run("/usr/bin/xattr", ["-p", "com.apple.quarantine", Bundle.main.bundlePath])
        s.append("Quarantine flag (set on downloads until first opened): " + (q.contains("No such xattr") ? "none" : q))
        s.append("")
        s.append("Full Disk Access checks (read = allowed, blocked = macOS refused, missing = not on this Mac):")
        for p in Permissions.fdaProbe() {
            let path = NSHomeDirectory() + "/" + p.path
            var why = ""
            if p.result == "blocked" {
                errno = 0
                let fd = open(path, O_RDONLY)
                why = fd >= 0 ? " (opened on retry)" : " (\(String(cString: strerror(errno))))"
                if fd >= 0 { close(fd) }
            }
            s.append("  \(p.path): \(p.result)\(why)")
        }
        s.append("  Result: " + (Permissions.hasFullDiskAccess() ? "GRANTED" : "NOT GRANTED"))
        s.append("  Settings flags: opened=\(UserDefaults.standard.bool(forKey: "perm.fdaOpened")) reopened=\(UserDefaults.standard.bool(forKey: "perm.fdaReopened"))")
        s.append("")
        s.append("Copies of System Sentinel on this Mac (the first is the one running). macOS ties the Full Disk Access switch to how a copy is signed, so a switch made for a copy signed differently does nothing for this one:")
        for c in copies() { s.append(signature(c)); s.append("") }
        s.append("Login items and helpers:")
        s.append(indent(run("/bin/launchctl", ["print", "gui/\(getuid())"]).split(separator: "\n")
            .filter { $0.localizedCaseInsensitiveContains("sentinel") }.joined(separator: "\n")))
        s.append("")
        s.append("Configuration profiles that grant privacy permissions (PPPC) mentioning System Sentinel:")
        let profiles = run("/usr/bin/profiles", ["show", "-type", "configuration"])
        let hits = profiles.split(separator: "\n").filter { $0.localizedCaseInsensitiveContains("sentinel") || $0.localizedCaseInsensitiveContains("cloudscale") }
        s.append(hits.isEmpty ? "  none found (or profiles could not be read)" : indent(hits.joined(separator: "\n")))
        s.append("")
        s.append("What the TCC databases hold for this app:")
        s.append(tccRows())
        s.append("")
        s.append("Full Disk Access granted by MDM privacy profiles (PPPC), per app (the Mac's own profiles list):")
        let sp = run("/usr/sbin/system_profiler", ["SPConfigurationProfileDataType"], timeout: 30).split(separator: "\n").map(String.init)
        var pppc: [String] = []
        for (i, l) in sp.enumerated() where l.contains("SystemPolicyAllFiles =") {
            pppc.append("  profile block at line \(i):")
            for m in sp[(i + 1)..<min(sp.count, i + 80)] {
                if m.trimmingCharacters(in: .whitespaces) == ");" { break }
                if ["Identifier =", "Allowed =", "Authorization ="].contains(where: m.contains) { pppc.append("    " + m.trimmingCharacters(in: .whitespaces)) }
            }
        }
        s.append(pppc.isEmpty ? "  none" : pppc.joined(separator: "\n"))
        let named = sp.indices.filter { sp[$0].contains(bundleID) }
        s.append(named.isEmpty ? "  System Sentinel is not named in any profile" : "  System Sentinel IS named in a profile. Each place, with the lines around it (CodeRequirement must name Team ID 6FFVAKTKNB to match this app):")
        var shown = -1
        for i in named where i > shown {
            let lo = max(0, i - 25), hi = min(sp.count, i + 15)
            s.append("  --- profile lines \(lo)-\(hi):")
            for l in sp[max(lo, shown + 1)..<hi] { s.append("    " + l.trimmingCharacters(in: .whitespaces)) }
            shown = hi - 1
        }
        s.append("")
        // A fresh check with macOS's full privacy log on, so its answer and reason are captured.
        let from = Date().addingTimeInterval(-2)
        _ = Permissions.fdaProbe()
        Thread.sleep(forTimeInterval: 2)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"
        s.append("macOS's privacy service (tccd), every line during a fresh Full Disk Access check just now (info and debug on):")
        let live = run("/usr/bin/log", ["show", "--info", "--debug", "--style", "compact", "--start", stamp.string(from: from),
                                        "--predicate", "subsystem == \"com.apple.TCC\" OR process == \"tccd\" OR process == \"sandboxd\""], timeout: 60)
            .split(separator: "\n").map(String.init)
        // Keep only the requests about this app: find their message ids, then every line with one.
        let me = ["systemsentinel", "pid:\(getpid()),", "pid=\(getpid()),"]
        var ids = Set<String>()
        for l in live where me.contains(where: l.contains) || l.contains("SystemPolicyAllFiles") {
            if let r = l.range(of: #"msgID=[0-9]+\.[0-9]+"#, options: .regularExpression) { ids.insert(String(l[r])) }
        }
        let mine = live.filter { l in
            guard !l.contains("kTCCCodeIdentity") else { return false }
            if let r = l.range(of: #"msgID=[0-9]+\.[0-9]+"#, options: .regularExpression) { return ids.contains(String(l[r])) }
            return l.contains("SystemPolicyAllFiles") || l.contains("systemsentinel")
        }
        s.append(mine.isEmpty ? "  (nothing: macOS answered from its cache, without asking tccd)" : indent(mine.suffix(400).joined(separator: "\n")))
        s.append("")
        s.append("Managed privacy settings (MDM) logged in the last 2 hours:")
        let managed = run("/usr/bin/log", ["show", "--last", "2h", "--info", "--style", "compact", "--predicate",
                                           "subsystem == \"com.apple.TCC\" AND category == \"managed_settings\""], timeout: 60)
            .split(separator: "\n").filter { !$0.hasPrefix("Timestamp") }
        s.append(managed.isEmpty ? "  (nothing)" : indent(managed.suffix(100).joined(separator: "\n")))
        s.append("")
        s.append("What tccd logged about System Sentinel in the last 2 hours (identity dumps and Spotlight noise left out):")
        let log = run("/usr/bin/log", ["show", "--last", "2h", "--info", "--style", "compact", "--predicate",
                                       "(subsystem == \"com.apple.TCC\" OR process == \"tccd\") AND (eventMessage CONTAINS[c] \"systemsentinel\" OR eventMessage CONTAINS[c] \"System Sentinel\" OR eventMessage CONTAINS \"SystemPolicyAllFiles\")"],
                      timeout: 90)
        let noise = ["kTCCCodeIdentity", "mdfind", "TCCAccessRequestIndirect", "target_executable_path_URL", "staticCode", "AUTHREQ_ATTRIBUTION"]
        let logLines = log.split(separator: "\n").filter { l in !noise.contains { l.contains($0) } && l.hasPrefix("20") }
        s.append(logLines.isEmpty ? "  (nothing)" : indent(logLines.suffix(300).joined(separator: "\n")))
        s.append("")
        s.append("Recent crash reports:")
        let reports = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        let crashes = ((try? FileManager.default.contentsOfDirectory(atPath: reports.path)) ?? [])
            .filter { $0.hasPrefix("SystemSentinel") || $0.hasPrefix("System Sentinel") }.sorted().suffix(10)
        s.append(crashes.isEmpty ? "  none" : crashes.map { "  " + reports.appendingPathComponent($0).path }.joined(separator: "\n"))
        s.append("")
        s.append("Permission log (permissions.log, last 200 lines):")
        let past = (try? String(contentsOf: fileURL, encoding: .utf8))?.split(separator: "\n").suffix(200).joined(separator: "\n") ?? "(empty)"
        s.append(indent(past))
        return s.joined(separator: "\n")
    }

    static let launched = Date()
}

/// "Diagnose permission issue": the full report on screen, with what happened in order
/// (launches, reopens, settings opened, each change in the checks), and Copy and Save.
struct PermissionDiagnoseView: View {
    /// A report already collected (snapshots), so the view does not collect its own.
    var preset: String?
    @State private var text = ""
    @State private var loading = true
    @State private var copied = false
    @State private var saved: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "stethoscope").font(.system(size: 26, weight: .semibold)).foregroundStyle(Color(hex: "#7c3aed"))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Why Full Disk Access is not working").font(.title3.weight(.semibold))
                    Text("Which copy is running, how it is signed, every other copy on this Mac, what each protected place answered, what macOS logged, and each launch and reopen.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            if loading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Collecting: reading macOS's privacy log takes up to a minute…").font(.callout) }
            }
            ScrollView {
                Text(text.isEmpty ? " " : text)
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.4)))
            HStack(spacing: 10) {
                if let saved { Text("Saved to Desktop: \(saved.lastPathComponent)").font(.callout) }
                Spacer()
                Button { PrivacyProfileSaver.save() } label: { Label("Profile for IT", systemImage: "building.2") }
                    .help("Save the MDM privacy profile for this copy, for your IT team to push: it grants Full Disk Access centrally")
                Button { load() } label: { Label("Run again", systemImage: "arrow.clockwise") }.disabled(loading)
                Button {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                } label: { Label(copied ? "Copied" : "Copy all", systemImage: copied ? "checkmark" : "doc.on.doc") }.disabled(loading)
                Button { save() } label: { Label("Save to Desktop", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.borderedProminent).disabled(loading)
            }
            .controlSize(.large)
        }
        .padding(18)
        .frame(minWidth: 760, minHeight: 560)
        .onAppear {
            if let preset { text = preset; loading = false } else { load() }
        }
    }

    private func load() {
        loading = true
        PermissionLog.note("diagnose opened", force: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let t = PermissionLog.report()
            DispatchQueue.main.async { text = t; loading = false }
        }
    }

    private func save() {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/System Sentinel permission report \(stamp).txt")
        if (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil {
            saved = url
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}

enum PermissionDiagnoseWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: PermissionDiagnoseView()))
            w.title = "Diagnose Permission Issue"
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 900, height: 700))
            w.center()
            w.dropContentOnClose { window = nil }
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Help > Save privacy profile for IT: the MDM (PPPC) profile for this exact copy's signature,
/// so IT can pre-approve Full Disk Access and the Trash and Chrome permissions without the
/// repository. Writes a file the person picks; changes nothing on this Mac.
enum PrivacyProfileSaver {
    static func save() {
        let req = Updates.ownRequirement()
        if let why = PrivacyProfile.problem(with: req) {
            let a = NSAlert()
            a.messageText = "No privacy profile for this copy"
            a.informativeText = why
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
            return
        }
        let fda = NSButton(checkboxWithTitle: "Full Disk Access (recommended: no switch to turn on, and stuck switches stop mattering)", target: nil, action: nil)
        fda.state = .on
        let ax = NSButton(checkboxWithTitle: "Accessibility (shows which Chrome tab uses which memory)", target: nil, action: nil)
        ax.state = .off
        let stack = NSStackView(views: [fda, ax])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        let panel = NSSavePanel()
        panel.title = "Save privacy profile for IT"
        panel.message = "For your IT team to upload to MDM (Intune, Jamf, Kandji). It names this copy's signature"
            + (PrivacyProfile.teamID(in: req!).map { ", Team ID \($0)" } ?? "")
            + ". Always also approves emptying the Trash and listing Chrome tabs. Never Terminal."
        panel.nameFieldStringValue = "SystemSentinel-Privacy.mobileconfig"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        panel.accessoryView = stack
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try PrivacyProfile.make(requirement: req!, fullDisk: fda.state == .on, accessibility: ax.state == .on,
                                               receivers: PrivacyProfile.receivers())
            try data.write(to: url, options: .atomic)
            PermissionLog.note("privacy profile saved: fda=\(fda.state == .on) ax=\(ax.state == .on)", force: true)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            let a = NSAlert(error: error)
            a.runModal()
        }
    }
}
