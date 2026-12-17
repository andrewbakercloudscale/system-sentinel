import AppKit
import SentinelCore
import SwiftUI

/// "What would be sent": the fleet metrics report in plain words, and the exact file.
struct FleetView: View {
    @ObservedObject var model: Model
    @ObservedObject var store: FleetStore
    @ObservedObject var uploader: FleetUploader
    @State private var showDraft = false
    @State private var showFile = false

    private let tint = Tab.network.color

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let report = showDraft || store.last == nil ? store.draft(model) : store.last
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    status
                    Picker("", selection: $showDraft) {
                        Text(store.last.map { "Last full report, \(Self.time($0.from))–\(Self.time($0.to))" } ?? "No full report yet").tag(false)
                        Text("This window so far").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .disabled(store.last == nil)
                    if let r = report {
                        ExperienceCard(report: r, source: showDraft || store.last == nil ? "this window so far" : "this report")
                        summary(r)
                        network(r)
                        apps(r)
                        crashes(r)
                        neverSent
                        file(r)
                    } else {
                        Card { Text("Collecting the first readings…").font(.body) }
                    }
                }
                .padding(16)
            }
        }
        .frame(minWidth: 640, minHeight: 600)
    }

    // MARK: Sections

    private var status: some View {
        Card(title: "Fleet metrics", symbol: "chart.bar.doc.horizontal.fill", tint: tint) {
            Label(Self.headline(store: store, uploader: uploader), systemImage: Managed.metricsConfigured ? "building.2.fill" : "lock.fill")
                .font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Text("When your organisation turns fleet metrics on, this Mac sends one small report every 2 minutes while you use it: how busy it was, memory, power, network health, free space and which apps used the most. Nothing is collected or sent while it is locked, asleep or logged out; the next report only says since when. On a phone hotspot or Low Data Mode reports go together every 10 minutes. This is that report, built from what System Sentinel already measures.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                Text("Next report \(Self.time(store.nextReport))").font(.callout.weight(.semibold))
                if let b = store.lastBytes { Text("Last one \(Self.kb(b)) compressed").font(.callout.weight(.semibold)) }
                if uploader.sentBytes > 0 { Text("Sent since the app started \(Self.kb(uploader.sentBytes))").font(.callout.weight(.semibold)) }
            }
            SupportCodeView()
            if Managed.metricsConfigured, !Managed.noISPLookup, let p = model.fleet.ispProblem { ISPProblemView(problem: p) }
            FleetCollectionSettings()
            if let e = uploader.lastError, Managed.metricsConfigured {
                Label(e, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func headline(store: FleetStore, uploader: FleetUploader) -> String {
        guard let bucket = Managed.metricsBucket else { return "Off. Nothing leaves this Mac." }
        if !Managed.metricsSetup.missing.isEmpty { return "Set up by your organisation, but the profile is missing \(Managed.metricsSetup.missing.joined(separator: ", ")). Nothing is sent." }
        if FleetUploader.serial == nil { return "This Mac's serial number could not be read. Nothing is sent." }
        if Managed.metricsPaused { return "Paused by your organisation. Nothing is sent." }
        let waiting = uploader.pending > 0 ? " \(uploader.pending) waiting to go." : ""
        let sent = uploader.lastSent.map { "Last sent \(time($0))." } ?? "Nothing sent yet."
        return "On, set by your organisation, to \(bucket). \(sent)\(waiting)\(uploader.metered ? " Hotspot or Low Data Mode: every 10 minutes." : "")"
    }

    private func summary(_ r: FleetReport) -> some View {
        Card(title: "Summary, \(Self.time(r.from))–\(Self.time(r.to))", symbol: "list.bullet.rectangle", tint: tint) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                row("Mac", "\(r.device.model), \(r.device.chip), \(Int(r.device.memoryGB)) GB memory, \(Int(r.device.diskGB)) GB disk, macOS \(r.device.macOS)")
                row("Which Mac", r.device.id ?? "From the Mac's certificate once set up; nothing in the preview")
                row("In use", "\(Self.n(r.awakeMinutes)) of \(Int(Fleet.window / 60)) minutes")
                if let a = r.away { row("Before this", "Not in use since \(Self.time(a.since)) (\(Self.awayName(a.reason)))") }
                if let c = r.cpu { row("CPU", Self.stat(c, "%")) }
                if let m = r.memory {
                    row("Memory used", Self.stat(m.usedPercent, "%"))
                    row("Swap", "\(Self.n(m.swapUsedMB.max)) MB used, \(Self.n(m.swapInMB)) MB read back, \(Self.n(m.swapOutMB)) MB written")
                    if m.warningMinutes + m.criticalMinutes > 0 {
                        row("Memory pressure", "\(Self.n(m.warningMinutes)) min under pressure, \(Self.n(m.criticalMinutes)) min critical")
                    }
                }
                if let g = r.gpu { row("Graphics", Self.stat(g, "%")) }
                if let p = r.power {
                    let battery = p.batteryStart.map { s in "battery \(s)% → \(p.batteryEnd ?? s)%" }
                    row("Power", [p.onBatteryMinutes > 0 ? "\(Self.n(p.onBatteryMinutes)) min on battery" : "plugged in",
                                  battery, p.watts.map { "\(Self.n($0.avg)) W average" },
                                  p.batteryHealth.map { "health \($0)%" }, p.cycles.map { "\($0) cycles" },
                                  p.hotMinutes > 0 ? "\(Self.n(p.hotMinutes)) min hot" : nil,
                                  p.chipMaxC.map { "chip up to \(Int($0)) °C" }].compactMap { $0 }.joined(separator: ", "))
                }
                if let s = r.storage {
                    row("Storage", "\(Self.n(s.freeGB)) of \(Self.n(s.totalGB)) GB free"
                        + (s.daysUntilFull.map { ", full in about \(Int($0)) days" } ?? "")
                        + (s.growthGBPerDay.map { ", \(Self.n($0)) GB a day" } ?? ""))
                    if let scan = s.scan {
                        let top = scan.folders.sorted { $0.value > $1.value }.prefix(6)
                            .map { k, v in "\(StoragePlace.all.first { $0.key == k }?.name ?? k) \(Self.n(v)) GB" }
                        row("Folders", top.joined(separator: ", ") + (scan.fullDiskAccess ? "" : " (some not measured: no Full Disk Access)"))
                        let rec = scan.recoverable.filter { $0.value.gb >= 0.1 }.sorted { $0.value.gb > $1.value.gb }
                            .map { "\(Self.recoverableName($0.key)) \(Self.n($0.value.gb)) GB" }
                        if !rec.isEmpty { row("Could be cleaned", rec.joined(separator: ", ")) }
                    } else {
                        row("Folders", "After the first storage scan")
                    }
                }
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).font(.callout.weight(.semibold)).gridColumnAlignment(.leading)
            Text(value).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func network(_ r: FleetReport) -> some View {
        Card(title: "Network, minute by minute", symbol: "network", tint: tint) {
            if r.network.isEmpty {
                Text("No readings yet.").font(.callout)
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow {
                        ForEach(["Time", "Link", "Signal", "Down", "Up", "Internet", "Lost", "DNS"], id: \.self) {
                            Text($0).font(.callout.weight(.semibold))
                        }
                    }
                    ForEach(r.network, id: \.m) { m in
                        GridRow {
                            Text(Self.time(r.from.addingTimeInterval(Double(m.m) * 60))).font(.callout.monospacedDigit())
                            Text(m.link + (m.vpn.map { " · \($0)" } ?? "")).font(.callout).gridColumnAlignment(.leading)
                            Text(m.rssi.map { "\($0) dBm" } ?? "–")
                            Text(m.downMbps.map { "\(Self.n($0)) Mb/s" } ?? "–")
                            Text(m.upMbps.map { "\(Self.n($0)) Mb/s" } ?? "–")
                            Text(m.internetMs.map { "\(Int($0)) ms" } ?? "–")
                            Text(m.internetLoss.map { "\(Int($0))%" } ?? "–")
                            Text(m.dnsFailed == true ? "failed" : m.dnsMs.map { "\(Int($0)) ms" } ?? "–")
                        }
                        .font(.callout.monospacedDigit())
                    }
                }
                if let m = r.network.last(where: { $0.isp != nil }), let name = m.isp {
                    Text("Internet provider: \(name)" + (m.asn.map { " (AS\($0))" } ?? "") + (m.ip.map { ", public address \($0)" } ?? "")
                         + ". Sent so IT can compare providers.")
                        .font(.callout)
                } else if Managed.noISPLookup {
                    Text("Internet provider: not looked up or sent (turned off by your organisation).")
                        .font(.callout)
                } else if let p = store.ispProblem {
                    ISPProblemView(problem: p)
                }
                Text("Office name will come from your organisation's list of offices; home Wi-Fi names are never sent.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func apps(_ r: FleetReport) -> some View {
        Card(title: "Apps (\(r.apps.count))", symbol: "square.stack.3d.up.fill", tint: tint) {
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    ForEach(["App", "Version", "CPU avg", "CPU peak", "Memory", "Read back", "Graphics"], id: \.self) {
                        Text($0).font(.callout.weight(.semibold))
                    }
                }
                ForEach(r.apps, id: \.name) { a in
                    GridRow {
                        Text(a.name).lineLimit(1).gridColumnAlignment(.leading)
                        Text(a.version ?? "–")
                        Text("\(Self.n(a.cpuAvg))%")
                        Text("\(Self.n(a.cpuMax))%")
                        Text("\(Self.n(a.memoryMaxMB)) MB")
                        Text("\(Self.n(a.pageInMB)) MB")
                        Text(a.gpuAvg.map { "\(Self.n($0))%" } ?? "–")
                    }
                    .font(.callout.monospacedDigit())
                }
            }
            Text("CPU as a share of one core. Read back: memory macOS had to fetch from disk, the sign of a Mac short of memory.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func crashes(_ r: FleetReport) -> some View {
        Card(title: "Crashes", symbol: "exclamationmark.triangle.fill", tint: tint) {
            if r.crashes.isEmpty {
                Text(showDraft ? "Counted when the window ends." : "None in this window.").font(.callout)
            } else {
                ForEach(r.crashes, id: \.name) { c in
                    Text("\(c.name)\(c.version.map { " \($0)" } ?? ""): \(c.count)").font(.callout)
                }
            }
        }
    }

    private var neverSent: some View {
        Card(title: "Never sent", symbol: "eye.slash.fill", tint: tint) {
            Text("Web addresses, window titles, file names and paths, command lines, the Wi-Fi network's name, this Mac's own (local) IP address, who is signed in, and the names of programs kept in your home folder (sent as \u{201C}\(Fleet.ownProgram)\u{201D}). The internet line\u{2019}s public address and provider are sent, the address every website already sees, so IT can compare providers.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func file(_ r: FleetReport) -> some View {
        let json = (try? Self.pretty.encode(r)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return Card(title: "The exact file", symbol: "doc.text.fill", tint: tint) {
            HStack {
                Button(showFile ? "Hide" : "Show") { showFile.toggle() }
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(json, forType: .string)
                }
                if FileManager.default.fileExists(atPath: store.saveURL.path) {
                    Button("Show last report in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.saveURL]) }
                }
            }
            if showFile {
                Text(json).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Formatting

    private static var pretty: JSONEncoder {
        let e = FleetReport.encoder
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        return e
    }

    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
    static func awayName(_ reason: String) -> String {
        ["locked": "locked", "asleep": "asleep", "displayOff": "display off", "otherUser": "another user's turn",
         "notRunning": "logged out, shut down or the app was not running"][reason] ?? reason
    }
    static func n(_ v: Double) -> String { v >= 100 || v == v.rounded() ? String(Int(v.rounded())) : String(format: "%.1f", v) }
    static func kb(_ b: Int) -> String { String(format: "%.1f KB", Double(b) / 1024) }
    static func stat(_ s: FleetStat, _ unit: String) -> String { "average \(n(s.avg))\(unit), 95% of the time under \(n(s.p95))\(unit), peak \(n(s.max))\(unit)" }
    static func recoverableName(_ k: String) -> String {
        ["downloads": "old downloads", "installers": "installers", "movies": "videos", "unusedApps": "unused apps",
         "nodeModules": "node_modules folders", "photoFolders": "loose photos"][k] ?? k
    }
}

/// The fleet report in its own window.
@MainActor
enum FleetWindow {
    private static var window: NSWindow?

    static func show(_ model: Model) {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: FleetView(model: model, store: model.fleet, uploader: model.fleet.uploader)))
            w.title = "Fleet metrics: what would be sent"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 760, height: 820))
            w.setFrameAutosaveName("FleetWindow")
            if !w.setFrameUsingName("FleetWindow") { w.center() }
            w.dropContentOnClose { window = nil }
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        if let w = window { keepOnScreen(w) }
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Settings: whether fleet metrics are on, and the way to the report.
struct FleetSettingsCard: View {
    @ObservedObject var model: Model

    var body: some View {
        Card(title: "Fleet metrics", symbol: "chart.bar.doc.horizontal.fill", tint: Tab.network.color) {
            Text(FleetView.headline(store: model.fleet, uploader: model.fleet.uploader)
                 + (Managed.metricsConfigured ? "" : " Your organisation can turn it on with a configuration profile."))
                .font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            SupportCodeView()
            FleetCollectionSettings()
            Button(Managed.metricsConfigured ? "See what is sent" : "See what would be sent") { FleetWindow.show(model) }
        }
    }
}

/// The organisation's data collection settings, read only: what reports carry, which ID, where
/// they go, how often, and how long unsent ones stay. "Set by your organisation" marks each value
/// the profile forces; the rest are the defaults.
struct FleetCollectionSettings: View {
    var body: some View {
        let p = Managed.fleetPolicy
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            row("Apps", p.apps ? "Sent" : "Not sent", "MetricsCollectApps")
            row("Crashes", p.crashes ? "Sent" : "Not sent", "MetricsCollectCrashes")
            row("Network", p.network ? "Sent every minute" : "Not sent", "MetricsCollectNetwork")
            row("Internet provider", Managed.noISPLookup ? "Not looked up or sent" : p.network ? "Looked up and sent with network readings" : "Not sent", "DisableISPLookup")
            row("Folder scan", p.storageScan ? "Sent after each scan" : "Not sent (free space still is)", "MetricsCollectStorageScan")
            row("Which Mac", p.anonymous ? "An anonymous ID, not the serial number" : "Serial number", "MetricsAnonymous")
            row("Sent to", Managed.metricsSetup.setup.map { "\($0.bucket) (\($0.region))" } ?? "Nowhere", "MetricsBucket")
            row("Uploads", p.uploadMinutes <= 2 ? "Each report as it is made" : "Every \(p.uploadMinutes) minutes", "MetricsUploadMinutes")
            row("Kept if unsent", "\(p.queueDays) day\(p.queueDays == 1 ? "" : "s") of use", "MetricsQueueDays")
        }
    }

    private func row(_ label: String, _ value: String, _ key: String) -> some View {
        GridRow {
            Text(label).font(.callout.weight(.semibold))
            Text(value).font(.callout)
            Text(Managed.isSet(key) ? "Set by your organisation" : "Default").font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// The code the service desk finds this Mac by in the fleet console, with a Copy button. With
/// MetricsAnonymous on it is the anonymous ID, grouped so it can be read out over the phone; the
/// organisation never sees the serial, so the person chooses whether to give it. Otherwise it is
/// the serial number. Hidden while fleet metrics are off: nothing is sent, so there is nothing to find.
struct SupportCodeView: View {
    @State private var copied = false

    static var code: String? {
        guard Managed.metricsConfigured, let serial = FleetUploader.serial else { return nil }
        return Managed.fleetPolicy.deviceID(serial: serial)
    }

    var body: some View {
        if let code = Self.code {
            let anonymous = Managed.fleetPolicy.anonymous
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Label("Support code", systemImage: "person.badge.key.fill").font(.callout.weight(.semibold))
                    Text(FleetPolicy.spoken(code)).font(.title3.monospaced().weight(.semibold)).textSelection(.enabled)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                }
                Text(anonymous
                     ? "Your organisation sees this Mac only by this code, not by your name or serial number. If you want IT support to look at this Mac, read them this code."
                     : "IT support can find this Mac in the fleet console by this code, which is its serial number.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The provider lookup failed: why, and the network rule that fixes it, for the person and IT.
struct ISPProblemView: View {
    let problem: ISPLookupProblem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Internet provider: not found on this network.", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(.orange)
            Text(problem.text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Text(ISP.allowList).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}
