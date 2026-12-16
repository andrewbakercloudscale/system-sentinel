import AppKit
import ServiceManagement
import SentinelCore
import SwiftUI

/// "Something's wrong with my network": a minute of close watching while the user reproduces
/// the problem, then a report for IT naming the app, address, name and port of every connection
/// in trouble. With the admin helper, a headers-only packet capture of the same minute too.
@MainActor
final class NetWatchStore: ObservableObject {
    static let shared = NetWatchStore()

    enum Phase: Equatable { case idle, watching, tracing, finishing, done }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var seconds = 0
    @Published private(set) var watch = NetWatch.Watch()
    @Published private(set) var names: [String: String] = [:]
    @Published private(set) var owners: [String: NetOwner] = [:]
    @Published private(set) var routes: [String] = []
    @Published private(set) var capture: NetCapture.Summary?
    @Published private(set) var captureNote: String?
    @Published private(set) var folder: URL?
    @Published private(set) var report = ""
    @Published private(set) var helper: SMAppService.Status = .notRegistered
    /// Capture packets too, when the helper is approved.
    @AppStorage("netWatch.capture") var wantCapture = true

    private var generation = 0
    var running: Bool { phase == .watching || phase == .tracing || phase == .finishing }
    var captureReady: Bool { helper == .enabled }

    static var service: SMAppService { SMAppService.daemon(plistName: NetCapture.daemonPlist) }

    func refreshHelper() { helper = Self.service.status }

    /// MDM's word on the helper (PacketCapture), at launch: set it up, or take it away.
    func applyPolicy() {
        switch Managed.packetCapture {
        case true?: if Self.service.status != .enabled { try? Self.service.register() }
        case false?: if Self.service.status != .notRegistered { try? Self.service.unregister() }
        case nil: break
        }
        refreshHelper()
    }

    /// Whether this Mac may offer to set the helper up: not when IT said no, or bans admin prompts.
    var maySetUp: Bool { Managed.packetCapture != false && !Managed.noAdminActions }

    /// Asks macOS to add the helper; an admin then allows it in Login Items (MDM can pre-approve).
    func installHelper() {
        do { try Self.service.register() } catch {
            // requiresApproval is reported as an error too: the job is added, waiting for an admin.
            if Self.service.status != .requiresApproval { captureNote = "Could not add the capture helper: \(error.localizedDescription)" }
        }
        refreshHelper()
        if helper == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func removeHelper() {
        try? Self.service.unregister()
        refreshHelper()
    }

    func stop() {
        generation += 1
        phase = watch.readings > 0 ? .done : .idle
        if watch.readings > 0 { buildReport() }
    }

    func start(link: NetworkLink) {
        generation += 1
        let gen = generation
        refreshHelper()
        watch = NetWatch.Watch()
        names = [:]; owners = [:]; routes = []; capture = nil; captureNote = nil; folder = nil; report = ""
        seconds = 0
        phase = .watching
        let capturing = wantCapture && captureReady
        if !captureReady {
            captureNote = helper == .requiresApproval
                ? "Not run: the capture helper is waiting for an admin to allow it in System Settings > General > Login Items."
                : "Not run: the packet capture helper is not set up on this Mac (it needs an admin or MDM to approve it once)."
        } else if !wantCapture {
            captureNote = "Not run: packet capture was turned off for this check."
        }
        let captureTask: Task<(Data?, String?), Never>? = capturing ? Task.detached(priority: .utility) { await Self.runCapture() } : nil

        Task.detached(priority: .userInitiated) {
            for _ in 0..<NetCapture.seconds {
                let t0 = Date()
                guard await MainActor.run(body: { self.generation == gen }) else { captureTask?.cancel(); return }
                let rows = NetWatch.parse(sh("/usr/bin/nettop", NetWatch.nettopArgs, timeout: 4))
                await MainActor.run {
                    guard self.generation == gen else { return }
                    self.watch.add(rows, at: t0)
                    self.seconds += 1
                }
                let wait = 1 - Date().timeIntervalSince(t0)
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            }
            let troubles = await MainActor.run { () -> [NetWatch.Trouble]? in
                guard self.generation == gen else { return nil }
                self.phase = .tracing
                return self.watch.troubles
            }
            guard let troubles else { return }
            // Names and owners for every address in trouble; a route test to the worst three.
            let hosts = Array(NSOrderedSet(array: troubles.map(\.host)).array as! [String])
            let worst = Array(hosts.filter { !DNSMap.isPrivate($0) }.prefix(3))
            async let named = Self.lookUp(Array(hosts.prefix(20)))
            async let traced = Self.routes(worst)
            let (n, o) = await named
            let r = await traced
            await MainActor.run {
                guard self.generation == gen else { return }
                self.names = n; self.owners = o; self.routes = r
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

    private var pcap: Data?
    private var lastLink = NetworkLink()

    /// The report, saved with the capture into its own folder, ready to send to IT.
    private func buildReport(link: NetworkLink? = nil) {
        if let link { lastLink = link }
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
        let dir = NetworkStore.supportDir.appendingPathComponent("Network reports/\(stamp)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var file: String?
        if let pcap {
            let f = dir.appendingPathComponent("capture.pcapng")
            if (try? pcap.write(to: f)) != nil { file = f.lastPathComponent }
        }
        report = NetFaultReport.text(watch: watch, link: lastLink, macName: Host.current().localizedName ?? "this Mac",
                                     osVersion: ProcessInfo.processInfo.operatingSystemVersionString, names: names, owners: owners,
                                     routes: routes, capture: capture, captureFile: file, captureNote: captureNote)
        try? report.write(to: dir.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        folder = dir
        pcap = nil
    }

    /// Calls the helper daemon. No arguments: it can only ever run its one fixed capture.
    nonisolated static func runCapture() async -> (Data?, String?) {
        await withCheckedContinuation { (k: CheckedContinuation<(Data?, String?), Never>) in
            let c = NSXPCConnection(machServiceName: NetCapture.machService, options: .privileged)
            c.remoteObjectInterface = NSXPCInterface(with: CaptureService.self)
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
            proxy.capture { data, error in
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

/// The Network tab's "Something wrong with my network?" card.
struct NetWatchCard: View {
    @ObservedObject var store = NetWatchStore.shared
    @ObservedObject var network: NetworkStore
    @State private var copied = false
    private let tint = Tab.network.color

    var body: some View {
        Card(title: "Something wrong with my network?", symbol: "stethoscope", tint: tint, trailing: AnyView(trailing)) {
            if store.phase == .idle {
                Text("Start this, then do what goes wrong (open the app, join the call, load the page). For a minute it watches every connection on this Mac: attempts that get no answer, connections cut off, data resent, servers that stop taking data, slow round trips. Then it traces the route to the worst addresses and writes a report for IT with the app, address, name and port of each problem.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            captureRow
            if store.running { progress }
            if store.phase != .idle { results }
        }
        .onAppear { store.refreshHelper() }
    }

    @ViewBuilder
    private var trailing: some View {
        HStack(spacing: 6) {
            if store.phase == .done {
                RowButton(title: copied ? "Copied" : "Copy report", symbol: copied ? "checkmark" : "doc.on.doc", color: Theme.trends) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(store.report, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                }
                .tip("Copy the report as text, to paste into a ticket or an email to IT")
                if let f = store.folder {
                    RowButton(title: "Show files", symbol: "folder", color: tint) { NSWorkspace.shared.activateFileViewerSelecting([f]) }
                        .tip("The report and, with packet capture, the capture file: attach them to a ticket")
                }
            }
            if store.running {
                RowButton(title: store.phase == .watching ? "Stop  \(store.seconds) / \(NetCapture.seconds) s" : "Finishing…", symbol: "stop.fill", color: Theme.heat(100)) { store.stop() }
                    .tip("Stop now and report what was seen so far")
            } else {
                RowButton(title: store.phase == .done ? "Check again" : "Check my network", symbol: "play.fill", color: tint, filled: true) {
                    store.start(link: network.link)
                }
                .tip("Watch every connection for a minute, then report what went wrong")
            }
        }
    }

    @ViewBuilder
    private var captureRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.path.ecg.rectangle").foregroundStyle(tint)
            switch store.helper {
            case .enabled:
                Toggle("Also capture packets (headers only, 60 s, kept on this Mac)", isOn: $store.wantCapture)
                    .toggleStyle(.checkbox).font(.callout).disabled(store.running)
                Spacer()
                if Managed.packetCapture == nil {
                    Button("Remove helper") { store.removeHelper() }.buttonStyle(.link).font(.callout)
                }
            case .requiresApproval:
                Text("Packet capture helper: waiting for an admin to allow it in Login Items.").font(.callout)
                Spacer()
                Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(.link).font(.callout)
            case .notFound:
                Text("Packet capture is not part of this build.").font(.callout).foregroundStyle(.secondary)
                Spacer()
            case _ where !store.maySetUp:
                Text("Packet capture is turned off by your organisation.").font(.callout).foregroundStyle(.secondary)
                Spacer()
            default:
                Text("Packet capture needs a helper an admin approves once (or your IT installs it). Without it, the check still runs.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Set up…") { store.installHelper() }.buttonStyle(.link).font(.callout)
                    .tip("Adds the capture helper; macOS then asks an admin to allow it in System Settings > Login Items")
            }
        }
    }

    private var progress: some View {
        HStack(spacing: 10) {
            ProgressView(value: Double(store.seconds), total: Double(NetCapture.seconds)).tint(tint)
            Text(status).font(.callout).foregroundStyle(.secondary).fixedSize()
        }
    }

    private var status: String {
        switch store.phase {
        case .watching: "Watching \(store.watch.conns.count) connections · \(store.watch.troubles.count) with trouble so far"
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
                Label("No connection trouble in this minute. If it still feels wrong, run the route test and the DNS check above, or check again while the problem is happening.", systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(Theme.heat(0)).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(troubles.count) app-to-server connection\(troubles.count == 1 ? "" : "s") in trouble, worst first. The full report has the details and what each one means.")
                    .font(.callout.weight(.semibold))
            }
        }
        ForEach(troubles.prefix(8)) { t in
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(t.process).font(.callout.weight(.semibold))
                    Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    Text(hostLabel(t.host) + " port \(t.port)").font(.callout.monospaced()).textSelection(.enabled)
                }
                ForEach(t.lines, id: \.self) { l in
                    Text("• " + l).font(.callout).foregroundStyle(color(t.worst))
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

    private func hostLabel(_ h: String) -> String {
        let n = store.names[h] ?? store.capture?.names[h] ?? network.names[h].flatMap { $0.isEmpty ? nil : $0 }
        let base = n.map { $0.contains(h) ? $0 : "\($0) (\(h))" } ?? h
        return base + (store.owners[h].map { ", \($0.label)" } ?? "")
    }

    private func color(_ k: NetWatch.Kind) -> Color {
        switch k {
        case .noAnswer, .reset: Theme.heat(100)
        case .zeroWindow, .resent: Color(hex: "#d97706")
        default: .secondary
        }
    }
}
