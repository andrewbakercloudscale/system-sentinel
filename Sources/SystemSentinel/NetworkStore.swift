import AppKit
import CoreWLAN
import IOKit.ps
import SentinelCore
import SystemConfiguration

/// The Network tab's data: speed now and over the last hour, every connection and where it
/// goes, which apps move the most, the link's quality, and connections that keep failing.
@MainActor
final class NetworkStore: ObservableObject {
    @Published var throughput = Throughput()
    /// Data per app per minute, last hour.
    @Published var appData = AppDataHistory()
    @Published var link = NetworkLink()
    @Published var health: LinkHealth?
    @Published var testing = false
    @Published var apps: [NetworkAnalysis.AppRow] = []
    @Published var problems: [ConnectionProblem] = []
    /// Processes scanning, retrying in a loop or being connected to over and over, in the last hour.
    @Published var interesting: [ProcessOfInterest] = []
    @Published var flows: [ConnectionTracker.Flow] = []
    @Published var insights: [Insight] = []
    /// Every problem raised, with when and on which network (7 days).
    let issueLog = NetIssueLog(fileURL: Model.snapshotDir == nil ? Model.supportDir.appendingPathComponent("network-issues-7d.json") : nil)
    @Published var openCount = 0
    /// Reverse lookups: address to host name, filled in the background.
    @Published var names: [String: String] = [:]

    // The doctor: DNS, HTTPS inspection, speed, phone hotspots (NetDoctorStore.swift).
    @Published var dns: DNSReport?
    @Published var dnsHistory = DNSHistory()
    @Published var doctorRunning = false
    @Published var speed: SpeedResult?
    @Published var speedRunning = false
    @Published var inspection: TLSInspection?
    @Published var tools: [ToolTrust] = []
    @Published var inspecting = false
    /// The inspection certificate saved for tools to use, once exported.
    @Published var exportedPEM: String?
    @Published var hotspot = HotspotWatch()
    /// Network.framework's view: a hotspot or a network marked as metered.
    var expensive = false
    /// Traffic per process when the Mac joined the hotspot, to say what used the data.
    var hotspotBase: [Int32: AppTraffic] = [:]
    var rootCertificate: Data?
    let readOnly: Bool

    let tracker = ConnectionTracker()
    let activity = ProcessActivity()
    /// The model's processes, for names, icons and grouping by app.
    var processes: () -> [ProcessSample] = { [] }
    var ran: (TaskHealth.Job) -> Void = { _ in }
    /// Fleet metrics: the link and speed every sample, and each test's result.
    var onLink: (NetworkLink, Throughput.Point?) -> Void = { _, _ in }
    var onTest: (LinkHealth) -> Void = { _ in }
    /// Bytes each app moved since the previous reading, by app key, for fleet reports.
    var onAppTraffic: ([String: (name: String, path: String, down: UInt64, up: UInt64)], Date) -> Void = { _, _ in }
    /// Fleet metrics want a test every minute: set up, not paused, and the Mac in use.
    var fleetWantsTests: () -> Bool = { false }
    private var lastAutoTest = Date.distantPast

    var timers: [Timer] = []
    var traffic: [Int32: AppTraffic] = [:]
    private var rates: [Int32: (down: Double, up: Double)] = [:]
    private var lastTraffic: (at: Date, by: [Int32: AppTraffic])?

    /// Bytes in and out per pid from the last nettop reading, when under 20 s old: the
    /// Energy tab's disk and network counters use it instead of running nettop a second time.
    var recentTotals: [Int32: (UInt64, UInt64)]? {
        guard let l = lastTraffic, Date().timeIntervalSince(l.at) < 20 else { return nil }
        return l.by.mapValues { ($0.bytesIn, $0.bytesOut) }
    }
    /// Bytes on each process's open local connections at the last reading.
    private var lastLocal: [Int32: [String: (bytesIn: UInt64, bytesOut: UInt64)]] = [:]
    private var closeWait: [String: Int] = [:]
    private var looking: Set<String> = []
    private var busy = false
    /// The Network tab is on screen: sockets every 3 s. Otherwise every 15 s, which still
    /// catches most connections and runs netstat a fifth as often in the background.
    var onScreen = false
    private var lastSample = Date.distantPast
    private var mtuAt: Date?
    /// Bytes sent and resent per 10 s reading, for the resend rate over the last 5 minutes.
    private var resends: [(at: Date, sent: UInt64, resent: UInt64)] = []
    /// `netstat -s -p ip` fragment counters at the previous test.
    private var lastFragments: (made: UInt64, lost: UInt64)?
    /// The tunnel's path measured at the last packet-size sweep.
    private var lastTunnel: PacketHealth.TunnelPath?

    init(readOnly: Bool) {
        self.readOnly = readOnly
        loadDoctor()
        sample()
        readLink()
        startDoctor()
        timers = [
            Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in Task { @MainActor in self?.sample() } },
            // nettop is a whole program each time: every 10 s while the Network tab shows, every 20 s otherwise.
            Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in Task { @MainActor in
                guard let self, self.onScreen || Date().timeIntervalSince(self.lastTrafficRead) >= 19.5 else { return }
                self.readTraffic()
            } },
            Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in Task { @MainActor in self?.readLink() } },
            // Every 3 minutes; once per 2 minute report while fleet metrics are sending (on power, not in Low Power Mode).
            Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in Task { @MainActor in
                guard let self else { return }
                let often = self.fleetWantsTests() && !ProcessInfo.processInfo.isLowPowerModeEnabled && !Self.onBattery()
                guard Date().timeIntervalSince(self.lastAutoTest) >= (often ? 115 : 175) else { return }
                self.lastAutoTest = Date()
                SelfGuard.when("network test") { self.test() }
            } },
        ]
        // Slack lets macOS fire these with other wakeups. Kept under each timer's margin above
        // (14.5 s of 15, 19.5 of 20, 115 of 120), so no reading is skipped for being early.
        for (t, slack) in zip(timers, [0.3, 0.4, 3, 3]) { t.tolerance = slack }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.readTraffic() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.test() }
    }

    // MARK: Sampling

    /// Every 3 s while the Network tab shows, every 15 s otherwise: sockets (to catch connections that live only seconds) and interface bytes.
    private func sample() {
        guard !busy, onScreen || Date().timeIntervalSince(lastSample) >= 14.5 else { return }
        busy = true
        lastSample = Date()
        Task.detached(priority: .utility) {
            // netstat lists no internet sockets since macOS 26.2; nettop still does.
            let conns = NetParse.nettopConnections(sh("/usr/bin/nettop", ["-L", "1", "-n", "-x", "-J", "state,bytes_in,bytes_out"], timeout: 6))
            let counters = InterfaceCounters.read().filter { InterfaceCounters.physical($0.key) }
            let rx = counters.values.reduce(UInt64(0)) { $0 + $1.rx }
            let tx = counters.values.reduce(UInt64(0)) { $0 + $1.tx }
            await MainActor.run {
                let now = Date()
                self.busy = false
                self.tracker.update(conns, at: now)
                self.activity.update(conns, at: now)
                self.throughput.record(rx: rx, tx: tx, at: now)
                self.onLink(self.link, self.throughput.latest.flatMap { now.timeIntervalSince($0.at) < 1 ? $0 : nil })
                self.watchHotspot(rx: rx, tx: tx, at: now)
                var wait: [String: Int] = [:]
                let paths = Dictionary(self.processes().map { ($0.pid, $0.path) }, uniquingKeysWith: { a, _ in a })
                for c in conns where c.state == "CLOSE_WAIT" { wait[self.appName(pid: c.pid, fallback: c.process, paths: paths), default: 0] += 1 }
                self.closeWait = wait
                self.openCount = self.tracker.open.count
                self.refresh()
            }
        }
    }

    /// Every 10 s: per-process totals since each started, from nettop, and rates from them.
    private var lastTrafficRead = Date.distantPast

    private func readTraffic() {
        lastTrafficRead = Date()
        Task.detached(priority: .utility) {
            // Without -P: process totals plus each open connection, to tell local from internet.
            let out = sh("/usr/bin/nettop", ["-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out,packets_in,packets_out,re-tx"], timeout: 8)
            let t = NetParse.nettop(out)
            let local = NetParse.localConnections(out)
            await MainActor.run {
                let now = Date()
                if let last = self.lastTraffic, now > last.at {
                    let dt = now.timeIntervalSince(last.at)
                    self.rates = t.compactMapValues { cur in
                        guard let p = last.by[cur.pid] else { return nil }
                        return (Double(cur.bytesIn >= p.bytesIn ? cur.bytesIn - p.bytesIn : 0) / dt,
                                Double(cur.bytesOut >= p.bytesOut ? cur.bytesOut - p.bytesOut : 0) / dt)
                    }
                    self.recordAppData(t, previous: last.by, local: local, at: now)
                    let r = PacketHealth.resent(from: last.by, to: t)
                    self.resends = self.resends.filter { now.timeIntervalSince($0.at) < 300 } + [(now, r.sent, r.resent)]
                }
                self.lastTraffic = (now, t)
                self.lastLocal = local
                self.traffic = t
                self.refresh()
            }
        }
    }

    /// Every 30 s: which interface, router, address, DNS, VPN and Wi-Fi radio.
    private func readLink() {
        let known = processes().map(\.name)
        Task.detached(priority: .utility) {
            // CoreWLAN asks airportd over XPC: off the main thread, as the Wi-Fi test reads it.
            let wifi = Self.readWiFi()
            // At launch the first process sample is not in yet; without this the card said
            // "VPN or proxy: none seen" for the first 30 seconds with Zscaler running.
            let names = known.isEmpty ? ((try? ProcessSampler.sample()) ?? []).map(\.name) : known
            // From the system's network state, no programs run; the command line tools if it has nothing.
            let st = Self.primaryState()
            let route = st.map { (interface: Optional($0.interface), gateway: $0.router) }
                ?? { let r = CheckParse.defaultRoute(sh("/sbin/route", ["-n", "get", "default"], timeout: 4)); return (interface: r.interface, gateway: r.gateway) }()
            let dns = st.map(\.dns).flatMap { $0.isEmpty ? nil : $0 } ?? NetParse.dnsServers(sh("/usr/sbin/scutil", ["--dns"], timeout: 4))
            let address = st?.address ?? route.interface.flatMap { i in
                sh("/usr/sbin/ipconfig", ["getifaddr", i], timeout: 3).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let link = NetworkLink(interface: route.interface, gateway: route.gateway,
                                   address: address?.isEmpty == false ? address : nil, dns: Array(dns.prefix(4)),
                                   vpn: NetworkLink.vpn(processNames: names),
                                   wifi: route.interface == wifi?.interface ? wifi?.info : nil)
            await MainActor.run {
                self.link = link
                self.refresh()
            }
        }
    }

    /// The primary interface, its router and address, and the DNS servers, as the system keeps them
    /// (what `route get default`, `ipconfig getifaddr` and `scutil --dns` print). Nil without an IPv4 route.
    nonisolated static func primaryState() -> (interface: String, router: String?, address: String?, dns: [String])? {
        guard let store = SCDynamicStoreCreate(nil, "SystemSentinel" as CFString, nil, nil),
              let v4 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let iface = v4["PrimaryInterface"] as? String else { return nil }
        let ifv4 = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(iface)/IPv4" as CFString) as? [String: Any]
        let dns = (SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any])?["ServerAddresses"] as? [String] ?? []
        return (iface, v4["Router"] as? String, (ifv4?["Addresses"] as? [String])?.first, dns)
    }

    /// Running on battery now (IOKit's power source, no program run).
    nonisolated static func onBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPSBatteryPowerValue
    }

    nonisolated static func readWiFi() -> (interface: String, info: WiFiInfo)? {
        guard let i = CWWiFiClient.shared().interface(), let name = i.interfaceName, i.powerOn(), i.rssiValue() != 0 else { return nil }
        let ch = i.wlanChannel()
        let band: Double? = {
            switch ch?.channelBand {
            case .band2GHz: return 2.4
            case .band5GHz: return 5
            case .band6GHz: return 6
            default: return nil
            }
        }()
        let width: Int? = {
            switch ch?.channelWidth {
            case .width20MHz: return 20
            case .width40MHz: return 40
            case .width80MHz: return 80
            case .width160MHz: return 160
            default: return nil
            }
        }()
        // The network name needs Location access since macOS 14; without it, nil.
        return (name, WiFiInfo(ssid: Model.publicName(i.ssid()), rssi: i.rssiValue(), noise: i.noiseMeasurement(), txRate: i.transmitRate(),
                               channel: ch?.channelNumber, band: band, width: width))
    }

    /// Latency and loss to the router and to the internet, and how long a name lookup takes.
    func test(full: Bool = false) {
        guard !testing else { return }
        if full { mtuAt = nil }
        testing = true
        let gateway = link.gateway
        let iface = link.interface
        // The packet-size sweep sends up to 9 pings; every half hour is plenty.
        let sweep = mtuAt.map { Date().timeIntervalSince($0) >= 1800 } ?? true
        let known = (health?.pathMTU, health?.interfaceMTU)
        let knownTrace = health?.mtuTrace
        let knownTunnel = lastTunnel
        let vpn = link.vpn
        let open = tracker.open
        let tunnelEdges = DNSMap.tunnels(open)
        // The tunnel app also proxies some apps' connections itself; its server is the one carrying the most.
        let edgeIP = tunnelEdges.first.flatMap { t in
            open.filter { $0.process == t.process && t.edges.contains($0.remoteHost) && !$0.remoteHost.contains(":") }
                .max { $0.rx + $0.tx < $1.rx + $1.tx }?.remoteHost
        }
        let sent = resends.reduce(UInt64(0)) { $0 + $1.sent }, again = resends.reduce(UInt64(0)) { $0 + $1.resent }
        // Under 1 MB sent says little either way.
        let resent: Double? = sent >= 1_000_000 ? Double(again) / Double(sent) * 100 : nil
        let prevFragments = lastFragments
        Task.detached(priority: .utility) {
            async let router: (loss: Double, avg: Double?)? = gateway.flatMap { g in
                g.contains(":") ? nil : CheckParse.ping(sh("/sbin/ping", ["-c", "8", "-i", "0.2", "-t", "5", g], timeout: 8))
            }
            async let internet = CheckParse.ping(sh("/sbin/ping", ["-c", "8", "-i", "0.2", "-t", "5", "1.1.1.1"], timeout: 8))
            let t0 = Date()
            let resolved = !sh("/usr/bin/dscacheutil", ["-q", "host", "-a", "name", DNSHistory.probeName], timeout: 6).isEmpty
            let dnsMs = Date().timeIntervalSince(t0) * 1000
            // On a failure, ask each server straight away, so the history says which one failed and how.
            // Slow too: then the card says which server, or the Mac itself, held it up.
            var servers: [String]?
            var probe: DNSProbe?
            if !resolved || dnsMs >= 300 {
                let resolvers = NetParse.resolvers(sh("/usr/sbin/scutil", ["--dns"], timeout: 4))
                let routes = DNSProbe.routes(resolvers)
                let list = Array(NetParse.mainServers(resolvers).prefix(4))
                let answers = await withTaskGroup(of: (Int, String, DigResult?).self) { group in
                    for (n, a) in list.enumerated() {
                        group.addTask {
                            (n, a, NetParse.dig(sh("/usr/bin/dig", ["@\(a)", DNSHistory.probeName, "+time=2", "+tries=1"], timeout: 4)))
                        }
                    }
                    var out: [(Int, String, DigResult?)] = []
                    for await x in group { out.append(x) }
                    return out.sorted { $0.0 < $1.0 }
                }
                if !resolved { servers = answers.map { NetParse.serverLine($0.1, $0.2) } }
                let t1 = Date()
                let again = !sh("/usr/bin/dscacheutil", ["-q", "host", "-a", "name", DNSHistory.probeName], timeout: 6).isEmpty
                let againMs = Date().timeIntervalSince(t1) * 1000
                // Which names are slow and which server: a handful of everyday names and each
                // split DNS domain, through macOS and asked of each of their servers.
                let checks = await withTaskGroup(of: (Int, DNSProbe.NameCheck).self) { group in
                    for (n, name) in DNSProbe.sampleNames(routes: routes).enumerated() {
                        group.addTask {
                            let t = Date()
                            let ok = !sh("/usr/bin/dscacheutil", ["-q", "host", "-a", "name", name], timeout: 6).isEmpty
                            let mac = ok ? Int(Date().timeIntervalSince(t) * 1000) : nil
                            let direct = Array(DNSProbe.servers(for: name, routes: routes).prefix(3)).map { a -> DNSProbe.Server in
                                let d = NetParse.dig(sh("/usr/bin/dig", ["@\(a)", name, "+time=2", "+tries=1"], timeout: 4))
                                return DNSProbe.Server(address: a, ms: d?.ms, status: d?.status)
                            }
                            return (n, DNSProbe.NameCheck(name: name, macMs: mac, servers: direct))
                        }
                    }
                    var out: [(Int, DNSProbe.NameCheck)] = []
                    for await x in group { out.append(x) }
                    return out.sorted { $0.0 < $1.0 }.map(\.1)
                }
                let first = DNSProbe.NameCheck(name: DNSHistory.probeName, macMs: resolved ? Int(dnsMs) : nil,
                                               servers: answers.map { DNSProbe.Server(address: $0.1, ms: $0.2?.ms, status: $0.2?.status) })
                let slowBefore = await MainActor.run {
                    Array(self.dnsHistory.points.filter { $0.ok && ($0.ms ?? 0) >= DNSProbe.slowMs && $0.t >= Int(Date().timeIntervalSince1970) - 86_400 }.reversed())
                }
                probe = DNSProbe(name: DNSHistory.probeName, macMs: Int(dnsMs), resolved: resolved,
                                 againMs: again ? Int(againMs) : nil,
                                 servers: answers.map { DNSProbe.Server(address: $0.1, ms: $0.2?.ms, status: $0.2?.status) },
                                 routes: routes, names: [first] + checks, recentSlow: slowBefore)
            }
            let (r, icmp) = await (router, internet)
            // Zero trust networks drop pings: time TCP handshakes instead, as tcping does.
            let tcp = (icmp?.loss ?? 100) >= 100 ? { let r = TCPPing.internet(); return (loss: r.loss, avg: r.avg) }() : nil
            let i = (tcp?.loss ?? 100) < 100 ? tcp : icmp
            var mtu = known
            var trace = knownTrace
            if sweep, let icmp, icmp.loss < 100, let iface, let ifMTU = CheckParse.mtu(sh("/sbin/ifconfig", [iface], timeout: 3)) {
                // As by hand: ping -D -s size, halving the gap each time, to three hosts on
                // different networks, so one far server's limit is not mistaken for the line's.
                let hosts = ["1.1.1.1", "8.8.8.8", "9.9.9.9"]
                let swept = await withTaskGroup(of: (Int, MTUTrace.Host).self) { group in
                    for (n, host) in hosts.enumerated() {
                        group.addTask {
                            var told: (from: String, mtu: Int?)?
                            let r = PathMTU.trace(interfaceMTU: ifMTU) { size in
                                let out = sh("/sbin/ping", ["-D", "-c", "1", "-t", "2", "-s", String(size), host], timeout: 4)
                                if told == nil { told = MTUTrace.tooBig(out) }
                                return (CheckParse.ping(out)?.loss ?? 100) < 100
                            }
                            return (n, MTUTrace.Host(host: host, pathMTU: r.mtu, trials: r.trials, tooBigFrom: told?.from, tooBigMTU: told?.mtu ?? nil))
                        }
                    }
                    var out: [(Int, MTUTrace.Host)] = []
                    for await x in group { out.append(x) }
                    return out.sorted { $0.0 < $1.0 }.map(\.1).filter { !$0.trials.isEmpty && $0.trials.contains(where: \.ok) || $0.host == "1.1.1.1" }
                }
                // Too big for any path: it must be split to arrive at all.
                let split = (CheckParse.ping(sh("/sbin/ping", ["-c", "2", "-t", "3", "-s", "1600", "1.1.1.1"], timeout: 5))?.loss ?? 100) < 100
                let mss = TCPPing.mssHosts.compactMap { TCPPing.agreedSegment($0) }
                let t = MTUTrace(interfaceMTU: ifMTU, hosts: swept, splitGetsThrough: split, mss: mss)
                trace = t
                mtu = (t.pathMTU, ifMTU)
            }
            // A tunnel (Zscaler, a VPN) carrying the internet: its packets, once wrapped, must fit the
            // path to its server. Pings inside the tunnel are dropped, but its server answers pings
            // sent straight out of the Wi-Fi or Ethernet port.
            var tunnel = knownTunnel
            let via = CheckParse.defaultRoute(sh("/sbin/route", ["-n", "get", "1.1.1.1"], timeout: 4)).interface
            if let via, DNSMap.isTunnelInterface(via), via != iface, let tMTU = CheckParse.mtu(sh("/sbin/ifconfig", [via], timeout: 3)) {
                let t = tunnelEdges.first
                let edge = edgeIP
                if tunnel?.interface != via || tunnel?.mtu != tMTU || tunnel?.edge != edge || sweep {
                    var path: Int?
                    if let edge, let iface, let ifMTU = CheckParse.mtu(sh("/sbin/ifconfig", [iface], timeout: 3)) {
                        path = PathMTU.find(interfaceMTU: ifMTU) { size in
                            (CheckParse.ping(sh("/sbin/ping", ["-b", iface, "-D", "-c", "1", "-t", "2", "-s", String(size), edge], timeout: 4))?.loss ?? 100) < 100
                        }
                    }
                    tunnel = PacketHealth.TunnelPath(name: t?.vendor ?? vpn ?? via, interface: via, mtu: tMTU, edge: edge, underlayMTU: path)
                }
            } else {
                tunnel = nil
            }
            let frag = PacketHealth.fragmentCounters(sh("/usr/sbin/netstat", ["-s", "-p", "ip"], timeout: 4))
            let packets = PacketHealth(resentPercent: resent,
                                       fragmentsMade: prevFragments.map { frag.made >= $0.made ? frag.made - $0.made : 0 } ?? 0,
                                       fragmentsLost: prevFragments.map { frag.lost >= $0.lost ? frag.lost - $0.lost : 0 } ?? 0,
                                       tunnel: tunnel)
            var h = LinkHealth(routerMs: r?.avg, routerLoss: r?.loss, internetMs: i?.avg, internetLoss: i?.loss,
                               dnsMs: resolved ? dnsMs : nil, dnsOK: resolved, pathMTU: mtu.0, interfaceMTU: mtu.1,
                               icmpBlocked: (tcp?.loss ?? 100) < 100, packets: packets, at: Date())
            h.dnsProbe = probe
            h.mtuTrace = trace
            await MainActor.run {
                if sweep { self.mtuAt = Date() }
                self.lastTunnel = tunnel
                self.lastFragments = frag
                // A failure keeps how long it waited: a timeout and an instant refusal mean different things.
                self.recordLookup(ok: h.dnsOK, ms: dnsMs, servers: servers,
                                  offline: h.dnsOK ? nil : (h.internetLoss ?? 100) >= 100)
                self.health = h
                self.onTest(h)
                self.testing = false
                self.refresh()
            }
        }
    }

    // MARK: Putting it together

    func refreshAll() { refresh() }

    private func refresh() {
        let procs = processes()
        let paths = Dictionary(procs.map { ($0.pid, $0.path) }, uniquingKeysWith: { a, _ in a })
        // Connections per process now.
        var conns: [Int32: Int] = [:]
        for c in tracker.open { conns[c.pid, default: 0] += 1 }
        var acc: [String: (name: String, pids: [Int32], down: Double, up: Double, tin: UInt64, tout: UInt64, n: Int)] = [:]
        for (pid, t) in traffic {
            let key = paths[pid].map(Model.appKey) ?? "proc:" + t.name
            let name = paths[pid].map { Model.appName(Model.appKey($0)) } ?? t.name
            var a = acc[key] ?? (name, [], 0, 0, 0, 0, 0)
            a.pids.append(pid)
            a.down += rates[pid]?.down ?? 0
            a.up += rates[pid]?.up ?? 0
            a.tin += t.bytesIn
            a.tout += t.bytesOut
            a.n += conns[pid] ?? 0
            acc[key] = a
        }
        let now = Date()
        var hour: [Int32: (rx: UInt64, tx: UInt64)] = [:]
        // Folded once here and kept for `flows` below.
        let hourFlows = tracker.flows(since: now.addingTimeInterval(-3600))
        for f in hourFlows {
            hour[f.pid, default: (0, 0)].rx += f.rx
            hour[f.pid, default: (0, 0)].tx += f.tx
        }
        apps = acc.map { a in
            NetworkAnalysis.AppRow(key: a.key, name: a.value.name, pids: a.value.pids.sorted(), down: a.value.down,
                                   up: a.value.up, totalIn: a.value.tin, totalOut: a.value.tout, connections: a.value.n,
                                   hourIn: a.value.pids.reduce(0) { $0 + (hour[$1]?.rx ?? 0) },
                                   hourOut: a.value.pids.reduce(0) { $0 + (hour[$1]?.tx ?? 0) })
        }
        .filter { $0.totalIn + $0.totalOut > 0 || $0.connections > 0 }
        let events = tracker.events.map { e in
            ConnectionTracker.Event(kind: e.kind, at: e.at, pid: e.pid, process: appName(pid: e.pid, fallback: e.process, paths: paths),
                                    host: label(e.host), port: e.port, seconds: e.seconds, rx: e.rx, tx: e.tx)
        }
        problems = ConnectionProblem.group(events, since: now.addingTimeInterval(-3600))
        interesting = ProcessOfInterest.find(activity.attempts.map { a in
            ProcessActivity.Attempt(at: a.at, pid: a.pid, process: appName(pid: a.pid, fallback: a.process, paths: paths), host: a.host,
                                    port: a.port, inbound: a.inbound, localPort: a.localPort, ok: a.ok)
        }, since: now.addingTimeInterval(-3600))
        flows = hourFlows
        insights = NetworkAnalysis.insights(link: link, health: health, problems: problems, apps: apps, closeWait: closeWait, at: now)
            + doctorInsights(paths: paths, at: now)
        if link.interface != nil {
            issueLog.observe(insights.filter { $0.tone >= .warning }.map {
                (key: $0.id, title: $0.title, detail: $0.detail, why: $0.why, steps: $0.steps, tone: $0.tone.rawValue)
            }, network: link.label, at: now)
        }
        lookUp(Array(Set(flows.prefix(40).map(\.host) + tracker.events.suffix(60).map(\.host))))
    }

    /// Bytes each app moved since the previous nettop reading, into the per-minute history.
    private func recordAppData(_ t: [Int32: AppTraffic], previous: [Int32: AppTraffic],
                               local: [Int32: [String: (bytesIn: UInt64, bytesOut: UInt64)]], at now: Date) {
        let paths = Dictionary(processes().map { ($0.pid, $0.path) }, uniquingKeysWith: { a, _ in a })
        var by: [String: (name: String, down: UInt64, up: UInt64)] = [:]
        var near: [String: (down: UInt64, up: UInt64)] = [:]
        var fleet: [String: (name: String, path: String, down: UInt64, up: UInt64)] = [:]
        defer { if !fleet.isEmpty { onAppTraffic(fleet, now) } }
        for (pid, cur) in t {
            // A process seen for the first time has no earlier reading: its totals since it
            // started are not this interval's traffic.
            guard let p = previous[pid] else { continue }
            let down = cur.bytesIn >= p.bytesIn ? cur.bytesIn - p.bytesIn : 0
            let up = cur.bytesOut >= p.bytesOut ? cur.bytesOut - p.bytesOut : 0
            guard down + up > 0 else { continue }
            // By the name shown: a helper seen with and without its path is still one row.
            let name = paths[pid].map { Model.appName(Model.appKey($0)) } ?? cur.name
            let key = name
            var a = by[key] ?? (name, 0, 0)
            a.down += down
            a.up += up
            by[key] = a
            // Fleet reports group by the app's key, the way they group CPU and memory.
            let fk = paths[pid].map(Model.appKey) ?? cur.name
            var f = fleet[fk] ?? (name, paths[pid] ?? "", 0, 0)
            f.down += down
            f.up += up
            fleet[fk] = f
            // Local share: growth on each local connection since the last reading; one that
            // opened since then counts in full.
            var l = near[key] ?? (0, 0)
            for (c, b) in local[pid] ?? [:] {
                let was = lastLocal[pid]?[c] ?? (0, 0)
                l.down += b.bytesIn >= was.bytesIn ? b.bytesIn - was.bytesIn : 0
                l.up += b.bytesOut >= was.bytesOut ? b.bytesOut - was.bytesOut : 0
            }
            near[key] = (min(l.down, a.down), min(l.up, a.up))
        }
        appData.add(by, local: near, at: now)
    }

    func appName(pid: Int32, fallback: String, paths: [Int32: String]? = nil) -> String {
        let p = paths?[pid] ?? processes().first { $0.pid == pid }?.path
        return p.map { Model.appName(Model.appKey($0)) } ?? fallback
    }

    /// A host name for an address: from a reverse lookup, else who owns the range, else the address.
    func label(_ host: String) -> String {
        if let n = names[host], !n.isEmpty { return n }
        if host.hasPrefix("17.") { return "Apple (\(host))" }
        if host.hasPrefix("100.64.") || host.hasPrefix("100.65.") { return "VPN tunnel (\(host))" }
        return host
    }

    /// Reverse DNS, a few at a time, each once.
    private func lookUp(_ hosts: [String]) {
        // One entry per address ever seen grew all day; past the cap keep only the last hour's.
        if names.count > Self.namesKept {
            let keep = Set(hosts + tracker.events.map(\.host) + flows.map(\.host))
            names = names.filter { keep.contains($0.key) }
        }
        let todo = hosts.filter { names[$0] == nil && !looking.contains($0) }.prefix(12)
        guard !todo.isEmpty else { return }
        looking.formUnion(todo)
        for h in todo {
            Task.detached(priority: .background) {
                let name = NetworkStore.reverse(h)
                await MainActor.run {
                    self.names[h] = name.map { "\($0) (\(h))" } ?? ""
                    self.looking.remove(h)
                }
            }
        }
    }

    static let namesKept = 2000

    nonisolated static func reverse(_ host: String) -> String? {
        var hints = addrinfo(ai_flags: AI_NUMERICHOST, ai_family: AF_UNSPEC, ai_socktype: 0, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let ai = res else { return nil }
        defer { freeaddrinfo(res) }
        var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(ai.pointee.ai_addr, ai.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NAMEREQD) == 0 else { return nil }
        let name = String(cString: buf)
        return name == host ? nil : name
    }
}
