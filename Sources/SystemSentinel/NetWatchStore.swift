import AppKit
import os
import ServiceManagement
import SentinelCore
import SwiftUI

/// "Diagnose my network": close watching for 1 to 30 minutes while the user reproduces the
/// problem, then a report for IT naming the app, address, name and port of every connection in
/// trouble. Two flavours: Light (anyone, no admin) and Full (adds a headers-only packet capture
/// of the same time through the admin-approved helper).
@MainActor
final class NetWatchStore: ObservableObject {
    static let shared = NetWatchStore()

    enum Phase: Equatable { case idle, watching, tracing, finishing, done }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var seconds = 0
    /// The length of the running check, fixed when it starts.
    @Published private(set) var planned = 120
    /// Whether the running check captures packets.
    @Published private(set) var capturing = false
    @Published private(set) var watch = NetWatch.Watch()
    @Published private(set) var names: [String: String] = [:]
    @Published private(set) var owners: [String: NetOwner] = [:]
    /// Each troubled program's full name and app, read while it still runs.
    @Published private(set) var programs: [Int32: (app: String?, program: String)] = [:]
    private var lookedUp = Set<String>()
    @Published private(set) var routes: [String] = []
    @Published private(set) var capture: NetCapture.Summary?
    @Published private(set) var captureNote: String?
    @Published private(set) var folder: URL?
    @Published private(set) var report = ""
    @Published private(set) var helper: SMAppService.Status = .notRegistered
    enum Flavour: String, CaseIterable { case light, full }
    @AppStorage("netWatch.flavour") var flavourRaw = Flavour.light.rawValue
    var flavour: Flavour { Flavour(rawValue: flavourRaw) ?? .light }
    /// Seconds; a short check by default, up to half an hour for trouble that comes and goes.
    // A new key: every Mac starts at 2 minutes, whatever an older version kept.
    @AppStorage("netWatch.duration.v2") var duration = 120
    private var finishEarly = false

    private var generation = 0
    var running: Bool { phase == .watching || phase == .tracing || phase == .finishing }
    var captureReady: Bool { helper == .enabled }

    static var service: SMAppService { SMAppService.daemon(plistName: NetCapture.daemonPlist) }

    /// macOS answers notFound for a daemon never registered, not only for one missing from the
    /// app: the plist in the bundle tells the two apart.
    func refreshHelper() {
        let st = Self.service.status
        helper = st == .notFound && Self.helperInBundle ? .notRegistered : st
    }
    static var helperInBundle: Bool {
        FileManager.default.fileExists(atPath: Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchDaemons/\(NetCapture.daemonPlist)").path)
    }

    /// MDM's word on the helper (PacketCapture), at launch: set it up, or take it away.
    func applyPolicy() {
        switch Managed.packetCapture {
        case true?:
            if Self.service.status != .enabled {
                do { try Self.service.register(); Log.capture.notice("helper registered by policy") }
                catch { Log.capture.error("helper registration by policy failed: \(error.localizedDescription, privacy: .public)") }
            }
        case false?:
            if Self.service.status != .notRegistered {
                do { try Self.service.unregister(); Log.capture.notice("helper removed by policy") }
                catch { Log.capture.error("helper removal by policy failed: \(error.localizedDescription, privacy: .public)") }
            }
        case nil: break
        }
        refreshHelper()
    }

    /// Whether this Mac may offer to set the helper up: not when IT said no, or bans admin prompts.
    var maySetUp: Bool { Managed.packetCapture != false && !Managed.noAdminActions }

    /// Asks macOS to add the helper; an admin then allows it in Login Items (MDM can pre-approve).
    func installHelper() {
        do { try Self.service.register(); Log.capture.notice("helper registered by the user") } catch {
            Log.capture.notice("helper registration: \(error.localizedDescription, privacy: .public)")
            // requiresApproval is reported as an error too: the job is added, waiting for an admin.
            if Self.service.status != .requiresApproval && Self.service.status != .enabled { captureNote = "Could not add the capture helper: \(error.localizedDescription)" }
        }
        refreshHelper()
        if helper == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func removeHelper() {
        do { try Self.service.unregister(); Log.capture.notice("helper removed by the user") }
        catch { Log.capture.error("helper removal failed: \(error.localizedDescription, privacy: .public)") }
        refreshHelper()
    }

    /// Ends the watching now and goes on to the report with what was seen (and captured) so far.
    func stop() {
        finishEarly = true
        if capturing { Task.detached { Self.stopCapture() } }
    }

    /// Full needs the helper; Light runs anywhere.
    var canStart: Bool { flavour == .light || captureReady }

    /// `seconds` overrides the chosen length for this run only (the health report asks its own).
    func start(link: NetworkLink, seconds length: Int? = nil) {
        generation += 1
        let gen = generation
        refreshHelper()
        ThreatIntelStore.shared.load()
        watch = NetWatch.Watch()
        names = [:]; owners = [:]; programs = [:]; lookedUp = []; routes = []; capture = nil; captureNote = nil; folder = nil; report = ""
        seconds = 0
        finishEarly = false
        let total = NetCapture.allowed(length ?? duration)
        planned = total
        let full = flavour == .full && captureReady
        capturing = full
        phase = .watching
        if !full {
            captureNote = "Light check: no packet capture. The Full check adds one (headers only) through a helper an admin or IT approves once."
        }
        let captureTask: Task<(Data?, String?), Never>? = full ? Task.detached(priority: .utility) { await Self.runCapture(seconds: total) } : nil
        let step = NetCapture.interval(for: total)
        let began = Date()

        Task.detached(priority: .userInitiated) {
            var previous: Date?
            while true {
                let t0 = Date()
                let go = await MainActor.run { self.generation == gen && !self.finishEarly }
                guard go, t0.timeIntervalSince(began) < Double(total) else { break }
                let rows = NetWatch.parse(sh("/usr/bin/nettop", NetWatch.nettopArgs, timeout: 4))
                let ip = sh("/usr/sbin/netstat", ["-s", "-p", "ip"], timeout: 3)
                let fragments: NetWatch.Fragments? = ip.contains("fragment") ? NetWatch.Fragments.parse(ip) : nil   // a failed read is skipped, not zero
                let gap = previous.map { max(1, Int(t0.timeIntervalSince($0).rounded())) } ?? step
                previous = t0
                await MainActor.run {
                    guard self.generation == gen else { return }
                    self.watch.add(rows, at: t0, interval: gap, fragments: fragments)
                    self.seconds = min(total, Int(Date().timeIntervalSince(began)))
                    self.identifyNew(gen)
                }
                let wait = Double(step) - Date().timeIntervalSince(t0)
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            }
            if captureTask != nil { Self.stopCapture() }   // the watch ended first (Stop, or rounding): end the capture with it
            let troubles = await MainActor.run { () -> [NetWatch.Trouble]? in
                guard self.generation == gen else { return nil }
                self.phase = .tracing
                return self.watch.troubles
            }
            guard let troubles else { Self.stopCapture(); return }
            // Names and owners for every address in trouble; a route test to the worst three.
            let hosts = Array(NSOrderedSet(array: troubles.map(\.host)).array as! [String])
            let worst = Array(hosts.filter { !DNSMap.isPrivate($0) }.prefix(3))
            async let traced = Self.routes(worst)
            // Names and owners for the report's tables too: the addresses in trouble first, then every other one seen.
            let seen = await MainActor.run { () -> [String] in
                for c in self.watch.conns.values where self.programs[c.first.pid] == nil {
                    self.programs[c.first.pid] = NetWatch.identify(pid: c.first.pid, process: c.first.process)
                }
                return self.watch.conns.values.map(\.first.remoteHost)
            }
            let named = await Self.lookUp(Array((NSOrderedSet(array: hosts + seen).array as! [String]).prefix(120)))
            let (n, o) = named
            let r = await traced
            await MainActor.run {
                guard self.generation == gen else { return }
                self.names.merge(n) { a, _ in a }; self.owners.merge(o) { a, _ in a }; self.routes = r
                self.phase = .finishing
            }
            if let captureTask {
                let (data, error) = await captureTask.value
                let owners = await MainActor.run { self.watch.portOwner }
                let summary: NetCapture.Summary? = data.map { data in
                    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sentinel-\(UUID().uuidString).pcapng")
                    try? data.write(to: tmp)
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    let text = sh("/usr/sbin/tcpdump", NetCapture.readArgs(tmp.path), timeout: 30)
                    return NetCapture.summarize(text, localAddresses: NetCapture.localAddresses(), owners: owners)
                }
                await MainActor.run { self.pcap = data }
                await MainActor.run {
                    guard self.generation == gen else { return }
                    self.capture = summary
                    if summary == nil { self.captureNote = "The capture did not work: \(error ?? "no reply from the helper")." }
                }
            }
            await MainActor.run {
                guard self.generation == gen else { return }
                self.phase = .done
                self.buildReport(link: link)
            }
        }
    }

    /// As soon as a connection is in trouble: the program's full name and app (nettop cuts names
    /// to 15 characters, and the program may be gone by the end), and the server's name and owner.
    private func identifyNew(_ gen: Int) {
        for t in watch.troubles {
            if programs[t.pid] == nil { programs[t.pid] = NetWatch.identify(pid: t.pid, process: t.process) }
            guard lookedUp.insert(t.host).inserted else { continue }
            let host = t.host
            Task.detached(priority: .utility) {
                let (n, o) = await Self.lookUp([host])
                await MainActor.run {
                    guard self.generation == gen else { return }
                    self.names.merge(n) { a, _ in a }
                    self.owners.merge(o) { a, _ in a }
                }
            }
        }
    }

    /// For the table behind a graph: the program's full name and the server's name and owner,
    /// for the connections shown (at most 60 looked up at once).
    func explain(_ conns: [NetWatch.Conn]) {
        let gen = generation
        var hosts: [String] = []
        for c in conns.prefix(60) {
            if programs[c.first.pid] == nil { programs[c.first.pid] = NetWatch.identify(pid: c.first.pid, process: c.first.process) }
            if lookedUp.insert(c.first.remoteHost).inserted { hosts.append(c.first.remoteHost) }
        }
        guard !hosts.isEmpty else { return }
        Task.detached(priority: .utility) {
            let (n, o) = await Self.lookUp(hosts)
            await MainActor.run {
                guard self.generation == gen else { return }
                self.names.merge(n) { a, _ in a }
                self.owners.merge(o) { a, _ in a }
            }
        }
    }

    private var pcap: Data?
    private var lastLink = NetworkLink()

    /// The report, saved with the capture into its own folder, ready to send to IT.
    private func buildReport(link: NetworkLink? = nil) {
        if let link { lastLink = link }
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
        let dir = NetworkStore.supportDir.appendingPathComponent("\(NetDiag.folderName)/\(stamp)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var file: String?
        if let pcap {
            let f = dir.appendingPathComponent("capture.pcapng")
            if (try? pcap.write(to: f)) != nil { file = f.lastPathComponent }
        }
        report = NetFaultReport.text(watch: watch, link: lastLink, macName: Host.current().localizedName ?? "this Mac",
                                     osVersion: ProcessInfo.processInfo.operatingSystemVersionString, names: names, owners: owners,
                                     routes: routes, capture: capture, captureFile: file, captureNote: captureNote, programs: programs)
            + contactsText()
            + NetTableText.all(self)
            + wifiSection()
        try? report.write(to: dir.appendingPathComponent(NetDiag.reportFile), atomically: true, encoding: .utf8)
        // Data for the console and the MCP, written last: its presence marks the folder complete.
        let summary = NetDiag.summary(watch: watch, link: lastLink, device: FleetUploader.serial, macName: Host.current().localizedName ?? "this Mac",
                                      osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                                      appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev",
                                      source: "app", full: capturing, names: names, owners: owners, capture: capture,
                                      captureNote: captureNote, hasCapture: file != nil, programs: programs)
        var summaryOut = summary
        summaryOut["contacts"] = Contacts.json(contacts)
        try? NetDiag.json(summaryOut).write(to: dir.appendingPathComponent(NetDiag.summaryFile), options: .atomic)
        folder = dir
        pcap = nil
        FleetUploader.current?.sendNetworkReports()
    }

    /// For `--snapshot`: a finished check from readings taken now, report text only (nothing saved or sent).
    func snapshot(_ readings: [[NetWatch.Row]], link: NetworkLink) {
        var w = NetWatch.Watch()
        for (i, r) in readings.enumerated() { w.add(r, at: Date().addingTimeInterval(Double(i))) }
        watch = w
        phase = .done
        report = NetFaultReport.text(watch: watch, link: link, macName: Host.current().localizedName ?? "this Mac",
                                     osVersion: ProcessInfo.processInfo.operatingSystemVersionString, names: names, owners: owners,
                                     routes: [], capture: nil, captureFile: nil, captureNote: nil, programs: programs)
            + contactsText() + NetTableText.all(self)
    }

    /// Every public address the check saw, with country, owner and threat lists.
    var contacts: Contacts.Summary { ThreatIntelStore.shared.summarize(Contacts.traffic(watch)) }

    private func contactsText() -> String {
        let intel = ThreatIntelStore.shared
        return Contacts.text(contacts, lists: intel.lists, geoMonth: intel.geo?.month, watchCountries: intel.watchCountries,
                             names: names, programs: programs)
    }

    /// The Wi-Fi test run alongside this check (the health report starts both), so IT sees it too.
    private func wifiSection() -> String {
        let w = WiFiTestStore.shared
        guard let t = w.test, !t.samples.isEmpty, let s = w.started, let began = watch.started,
              s >= began.addingTimeInterval(-30) else { return "" }
        return "\n\n" + t.report(at: s)
    }

    /// Whether finished checks go to IT support (fleet metrics set up, and the organisation allows it).
    var sendsToSupport: Bool { Managed.sendNetworkReports }

    /// Asks the helper to end its capture now; it then replies to `runCapture` with what it has.
    nonisolated static func stopCapture() {
        let c = helperConnection()
        c.resume()
        (c.remoteObjectProxyWithErrorHandler { _ in c.invalidate() } as? CaptureService)?.stop()
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { c.invalidate() }
    }

    /// The helper's XPC connection. `.privileged` already means only a root launchd job can hold
    /// the name; the requirement also makes the app talk only to our own signed helper.
    nonisolated static func helperConnection() -> NSXPCConnection {
        let c = NSXPCConnection(machServiceName: NetCapture.machService, options: .privileged)
        c.remoteObjectInterface = NSXPCInterface(with: CaptureService.self)
        if let req = CodeSigning.peerRequirement(identifier: NetCapture.machService) { c.setCodeSigningRequirement(req) }
        return c
    }

    /// Calls the helper daemon. Only the length is ours to choose; the capture itself is fixed.
    nonisolated static func runCapture(seconds: Int) async -> (Data?, String?) {
        await withCheckedContinuation { (k: CheckedContinuation<(Data?, String?), Never>) in
            let c = helperConnection()
            let once = Once()
            c.resume()
            let proxy = c.remoteObjectProxyWithErrorHandler { e in
                if once.take() { k.resume(returning: (nil, e.localizedDescription)) }
                c.invalidate()
            } as? CaptureService
            guard let proxy else {
                if once.take() { k.resume(returning: (nil, "could not reach the helper")) }
                return
            }
            proxy.capture(seconds: seconds) { data, error in
                if once.take() { k.resume(returning: (data, error)) }
                c.invalidate()
            }
        }
    }

    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func take() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    nonisolated static func lookUp(_ hosts: [String]) async -> ([String: String], [String: NetOwner]) {
        await withTaskGroup(of: (String, String?, NetOwner?).self) { g in
            for h in hosts {
                g.addTask {
                    let name = NetworkStore.reverse(h)
                    var owner: NetOwner?
                    if !DNSMap.isPrivate(h), let q = DNSMap.cymruQuery(h),
                       var o = NetParse.cymruOrigin(sh("/usr/bin/dig", [q, "TXT", "+short", "+time=2", "+tries=1"], timeout: 5)) {
                        o.name = await DNSMapStore.asName(o.asn)
                        owner = o
                    }
                    return (h, name, owner)
                }
            }
            var n: [String: String] = [:], o: [String: NetOwner] = [:]
            for await (h, name, owner) in g {
                if let name { n[h] = name }
                if let owner { o[h] = owner }
            }
            return (n, o)
        }
    }

    /// A short route test to each address: trace once, then 10 pings to every hop.
    nonisolated static func routes(_ ips: [String]) async -> [String] {
        await withTaskGroup(of: (Int, String).self) { g in
            for (i, ip) in ips.enumerated() {
                g.addTask {
                    let six = ip.contains(":")
                    let trace = NetParse.traceroute(sh(six ? "/usr/sbin/traceroute6" : "/usr/sbin/traceroute", ["-n", "-w", "1", "-q", "1", "-m", "24", ip], timeout: 40))
                    var hops = MTR.hops(from: trace)
                    if hops.last?.address != ip { hops.append(MTRHop(n: (hops.last?.n ?? 0) + 1, address: ip)) }
                    for _ in 0..<10 {
                        let results: [Int: Double?] = await withTaskGroup(of: (Int, Double?).self) { pg in
                            for h in hops {
                                guard let a = h.address else { continue }
                                pg.addTask {
                                    let out = six ? sh("/sbin/ping6", ["-n", "-c", "1", a], timeout: 2)
                                                  : sh("/sbin/ping", ["-n", "-c", "1", "-W", "1000", a], timeout: 2)
                                    return (h.n, MTR.pingMS(out))
                                }
                            }
                            var r: [Int: Double?] = [:]
                            for await (n, ms) in pg { r[n] = ms }
                            return r
                        }
                        for j in hops.indices { if let r = results[hops[j].n] { hops[j].record(r) } }
                    }
                    var s = MTR.report(target: ip, address: ip, hops: hops, owners: [:], at: Date())
                    if let v = MTR.verdict(hops, isPrivate: DNSMap.isPrivate) { s += "\(v.title). \(v.detail)\n" }
                    return (i, s)
                }
            }
            var out: [(Int, String)] = []
            for await x in g { out.append(x) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}

/// Says that the check goes to IT support, and whether this one has gone.
struct SupportSendRow: View {
    @ObservedObject var uploader: FleetUploader
    @ObservedObject var store: NetWatchStore

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).font(.callout).foregroundStyle(store.phase == .done ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
    }

    private var sent: Bool { store.folder.map { uploader.reportsSent.contains($0.lastPathComponent) } ?? false }
    private var symbol: String { sent ? "checkmark.icloud.fill" : uploader.reportError != nil && store.phase == .done ? "exclamationmark.icloud" : "icloud.and.arrow.up" }
    private var color: Color { sent ? Theme.heat(0) : uploader.reportError != nil && store.phase == .done ? Theme.heat(100) : Tab.network.color }
    private var text: String {
        guard store.phase == .done else {
            return "Your organisation's IT support gets each finished check (the report\(store.flavour == .full ? " and the packet capture" : "")), to look into it with you."
        }
        if sent { return "Sent to IT support: they can open this report\(store.capture != nil ? " and the capture" : "") in their console." }
        if let e = uploader.reportError { return "Not sent to IT support yet (it will try again): \(e)" }
        return "Sending to IT support…"
    }
}

/// The Network tab's "Something wrong with my network?" card.
struct NetWatchCard: View {
    @Environment(\.confirmSurface) private var surface
    @ObservedObject var store = NetWatchStore.shared
    @ObservedObject var network: NetworkStore
    @State private var copied = false
    /// Shown when Copy, Share, Export or Show files is clicked before the check has finished.
    @State private var wait: String?
    private let tint = Tab.network.color

    var body: some View {
        Card(title: "Diagnose my network", symbol: "stethoscope", tint: tint, trailing: AnyView(trailing)) {
            if let wait {
                Label(wait, systemImage: "hourglass").font(.callout.weight(.semibold)).foregroundStyle(Theme.heat(70))
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.heat(70).opacity(0.15)))
            }
            if store.phase == .idle {
                Text("Start a check, then repeat whatever is failing: open the app, join the call or load the page. While it runs, it watches every connection on this Mac for attempts that get no answer, connections that are cut off, data that has to be resent, servers that stop accepting data and slow round trips. When it finishes, it traces the route to the worst addresses and writes a report for IT or tech support, with the app, address, name and port behind each problem.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            options
            captureRow
            if store.sendsToSupport, let u = FleetUploader.current { SupportSendRow(uploader: u, store: store) }
            if store.running { progress }
            if store.phase != .idle && !store.watch.samples.isEmpty { NetWatchLive(store: store) }
            if store.phase != .idle { results }
            if store.phase != .idle && !store.watch.samples.isEmpty { contacts }
        }
        .onAppear { store.refreshHelper() }
        // Approval happens in System Settings: catch it on coming back, and every few seconds while it waits.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in store.refreshHelper() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if store.helper != .enabled && !store.running { store.refreshHelper() }
        }
    }

    @ViewBuilder
    private var trailing: some View {
        // Always shown, so people know they are there; clicked before the report is written,
        // they say to wait instead.
        HStack(spacing: 6) {
                RowButton(title: copied ? "Copied" : "Copy report", symbol: copied ? "checkmark" : "doc.on.doc", color: Theme.trends) {
                    guard ready() else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(store.report, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                }
                .tip("Copy the report as text, to paste into a ticket or an email to IT")
                RowButton(title: "Share…", symbol: "square.and.arrow.up", color: Tab.network.color, filled: true) { if ready() { sharePDF() } }
                    .tip("Send the check as a PDF by Mail, Messages, AirDrop, Teams and more")
                RowButton(title: "Export PDF…", symbol: "doc.richtext", color: Tab.battery.color) { if ready() { exportPDF() } }
                    .tip("Save the check as a PDF: the graphs and the full report. You pick where")
                RowButton(title: "Show files", symbol: "folder", color: tint) {
                    if let f = store.folder, ready() { NSWorkspace.shared.activateFileViewerSelecting([f]) } else { _ = ready() }
                }
                .tip("The report and, with packet capture, the capture file: attach them to a ticket")
        }
    }

    /// True once the report is written; otherwise says what to wait for, under the buttons.
    private func ready() -> Bool {
        if store.phase == .done && !store.report.isEmpty { wait = nil; return true }
        wait = store.running ? "Wait until the analysis is complete: the report, PDF and files are ready when the check finishes."
                             : "Run a check first: start one below, and the report, PDF and files are ready when it finishes."
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { wait = nil }
        NSSound.beep()
        return false
    }

    private func exportPDF() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = NetCheckPDF.fileName(store)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try NetCheckPDF.write(store, network: network, to: url); NSWorkspace.shared.activateFileViewerSelecting([url]) }
        catch { NSSound.beep() }
    }

    /// The PDF, saved with the check's files, then the share menu under the mouse.
    private func sharePDF() {
        let dir = store.folder ?? FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent(NetCheckPDF.fileName(store))
        guard (try? NetCheckPDF.write(store, network: network, to: url)) != nil,
              let window = NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible), let view = window.contentView else { NSSound.beep(); return }
        let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1), of: view, preferredEdge: .minY)
    }

    /// Start, Finish now or Check again: beside the time it runs for.
    @ViewBuilder
    private var startButton: some View {
        if store.running {
            if store.phase == .watching {
                RowButton(title: "Stop check  \(clock(store.seconds)) / \(clock(store.planned))", symbol: "stop.fill", color: Theme.heat(100), filled: true) { store.stop() }
                    .disabled(store.seconds < 3)   // it replaces Start check in the same place: a double click would stop it
                    .tip("Stop watching and write the report from what was seen so far")
            } else {
                BusyButton(title: "Finishing…")
            }
        } else {
            RowButton(title: store.phase == .done ? "Check again" : "Start check", symbol: "play.fill", color: tint, filled: true) {
                store.start(link: network.link)
            }
            .disabled(!store.canStart)
            .tip(store.canStart ? "Watch every connection for \(label(store.duration)), then report what went wrong"
                                : "The Full check needs the capture helper: set it up below, or choose Light")
        }
    }

    private static let durationLabels = NetCapture.durations.map { $0 < 3600 ? "\($0 / 60) min" : "1 hour" }
    private func label(_ s: Int) -> String { s == 60 ? "a minute" : "\(s / 60) minutes" }
    private func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }

    /// Light or Full, and for how long.
    private var options: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { choices; Spacer(minLength: 8); startButton }
            // Two lines: the button sits under the last duration chip, its right edge on the chips'.
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 8) { choices }
                startButton
            }
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var choices: some View {
                Text("Check").font(.callout).foregroundStyle(.secondary)
                ChipPicker(options: ["Light", "Full (packet capture)"],
                           selection: Binding(get: { store.flavour == .full ? "Full (packet capture)" : "Light" },
                                              set: { store.flavourRaw = ($0 == "Light" ? NetWatchStore.Flavour.light : .full).rawValue }),
                           color: tint)
                    .disabled(store.running)
                    .tip("Light: anyone, no admin, the system's per-connection counters. Full: adds a headers-only packet capture of resets, connection attempts, zero windows, ICMP errors and DNS, each tagged with its app")
                Text("for").font(.callout).foregroundStyle(.secondary)
                ChipPicker(options: Self.durationLabels,
                           selection: Binding(get: { Self.durationLabels[NetCapture.durations.firstIndex(of: NetCapture.allowed(store.running ? store.planned : store.duration)) ?? 1] },
                                              set: { if let i = Self.durationLabels.firstIndex(of: $0) { store.duration = NetCapture.durations[i] } }),
                           color: tint)
                    .disabled(store.running)
                    .tip("Short for a problem you can make happen now; up to 30 minutes for one that comes and goes")
    }

    @ViewBuilder
    private var captureRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.path.ecg.rectangle").foregroundStyle(tint)
            switch store.helper {
            case .enabled:
                Text("Packet capture helper is set up: the Full check keeps headers only (no content), on this Mac.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if Managed.packetCapture == nil {
                    RowButton(title: "Remove helper", symbol: "trash", color: Theme.heat(100)) {
                        Confirm.ask("Remove the packet capture helper?", "The Full network check needs it; the Light check does not.",
                                    symbol: "trash.fill", points: ["The helper stops and is removed from Login Items.",
                                                                   "Full checks are not offered until it is set up again."],
                                    undo: "Set up packet capture again (an admin approves it once more).", button: "Remove helper", destructive: true, surface: surface) {
                            store.removeHelper()
                        }
                    }
                }
            case .requiresApproval:
                Text("Packet capture helper: waiting for an admin to allow it in Login Items.").font(.callout)
                Spacer()
                RowButton(title: "Open Login Items", symbol: "gearshape", color: tint, filled: true) { SMAppService.openSystemSettingsLoginItems() }
            case .notFound:
                Text("Packet capture is not part of this build.").font(.callout).foregroundStyle(.secondary)
                Spacer()
            case _ where !store.maySetUp:
                Text("Packet capture is turned off by your organisation.").font(.callout).foregroundStyle(.secondary)
                Spacer()
            default:
                Text("The Full check needs a capture helper an admin approves once (or your IT installs it). The Light check needs nothing.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                RowButton(title: "Set up packet capture…", symbol: "lock.shield", color: tint, filled: true) {
                    Confirm.ask("Set up packet capture?", "Adds a small helper so the Full check can record network headers.",
                                symbol: "lock.shield.fill", tint: tint,
                                points: ["Headers only (who talked to whom, sizes, timing): never the content.",
                                         "It stays on this Mac. Nothing is uploaded.",
                                         "macOS then asks an admin to allow it in System Settings > Login Items."],
                                undo: "Remove helper, on this card.", button: "Set up", surface: surface) { store.installHelper() }
                }
                    .tip("Adds the capture helper; macOS then asks an admin to allow it in System Settings > Login Items")
            }
        }
    }

    private var progress: some View {
        HStack(spacing: 10) {
            ProgressView(value: Double(store.seconds), total: Double(max(store.planned, 1))).tint(tint)
            Text(status).font(.callout).foregroundStyle(.secondary).fixedSize()
        }
    }

    private var status: String {
        switch store.phase {
        case .watching: (store.capturing ? "Capturing · " : "") + "\(store.watch.conns.count) connections seen · \(store.watch.troubles.count) with trouble so far"
        case .tracing: "Tracing the route to the worst addresses…"
        case .finishing: "Reading the packet capture…"
        default: ""
        }
    }

    @ViewBuilder
    private var results: some View {
        let troubles = store.watch.troubles
        if store.phase == .done {
            if troubles.isEmpty && (store.capture?.flows.isEmpty ?? true) {
                Label("No connection trouble while it watched. If it still feels wrong, run the route test and the DNS check above, or check again while the problem is happening.", systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(Theme.heat(0)).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(troubles.count) app-to-server connection\(troubles.count == 1 ? "" : "s") in trouble, worst first. The full report has the details and what each one means.")
                    .font(.callout.weight(.semibold))
            }
        }
        ForEach(troubles.prefix(8)) { t in
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(appLabel(t)).font(.callout.weight(.semibold))
                    Image(systemName: "arrow.right").font(.callout.weight(.bold)).foregroundStyle(.secondary)
                    Text(hostLabel(t.host) + " port \(t.port)" + (NetWatch.service(port: t.port).map { " (\($0))" } ?? ""))
                        .font(.callout.monospaced()).textSelection(.enabled)
                }
                if let o = store.owners[t.host] {
                    Text("Network: \(o.label), \(o.country)").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(t.lines, id: \.self) { l in
                    Text("• " + l).font(.callout).foregroundStyle(color(t.worst))
                }
                Text("• " + NetWatch.detail(t)).font(.callout).foregroundStyle(.secondary)
                Text(t.worst.meaning).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if store.planned > 120, let a = t.from, let b = t.to {
                    Text("• Seen \(a.formatted(date: .omitted, time: .standard)) to \(b.formatted(date: .omitted, time: .standard))").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        if troubles.count > 8 { Text("…and \(troubles.count - 8) more in the report").font(.callout).foregroundStyle(.secondary) }
        if let c = store.capture, !c.flows.isEmpty || !c.dnsFailures.isEmpty {
            Divider()
            Text("Packet capture: \(c.packets) packets kept").font(.callout.weight(.semibold))
            ForEach(c.flows.prefix(5)) { f in
                VStack(alignment: .leading, spacing: 2) {
                    Text((f.process.isEmpty ? "" : "\(f.process) → ") + hostLabel(f.host) + (f.port == 0 ? "" : " port \(f.port)"))
                        .font(.callout.monospaced()).textSelection(.enabled)
                    ForEach(f.lines, id: \.self) { l in Text("• " + l).font(.callout).foregroundStyle(.secondary) }
                }
            }
            if !c.dnsFailures.isEmpty {
                Text("DNS lookups that failed: " + c.dnsFailures.prefix(6).map { "\($0.name) (\($0.rcode))" }.joined(separator: ", "))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else if store.phase == .done, let note = store.captureNote {
            Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Who this Mac talked to during the check: anything worth a look, countries and networks. No map:
    /// the Traffic map card below draws one, and two maps on one tab read as the same thing twice.
    private var contacts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Label("Who this Mac talked to during the check", systemImage: "globe.europe.africa.fill").font(.headline).foregroundStyle(tint)
            ContactsPanel(summary: store.contacts, names: store.names, programs: store.programs, rows: 10, showMap: false)
        }
    }

    private func hostLabel(_ h: String) -> String {
        let n = store.names[h] ?? store.capture?.names[h] ?? network.names[h].flatMap { $0.isEmpty ? nil : $0 }
        return n.map { $0.contains(h) ? $0 : "\($0) (\(h))" } ?? h
    }

    /// "Company Portal (UPMServiceController)", or the program's full name.
    private func appLabel(_ t: NetWatch.Trouble) -> String {
        guard let p = store.programs[t.pid] else { return t.process }
        return p.app.map { "\($0) (\(p.program))" } ?? p.program
    }

    private func color(_ k: NetWatch.Kind) -> Color {
        switch k {
        case .noAnswer, .reset: Theme.heat(100)
        case .zeroWindow, .resent: Color(hex: "#d97706")
        default: .secondary
        }
    }
}
