import AppKit
import Foundation
import SentinelCore

/// Fleet metrics on this Mac: builds the 2 minute report from readings the app already takes,
/// and hands it to FleetUploader when the organisation has set metrics up. The last report is
/// kept so the person can see exactly what is sent (FleetView).
///
/// Nothing is collected or sent while the Mac is not in use: locked, display off, asleep, or
/// switched to another user. The app does not run when nobody is logged in. The first report
/// after such a gap carries `away` (since when, and why) instead.
@MainActor
final class FleetStore: ObservableObject {
    /// Why the Mac is not in use right now; empty when it is.
    @Published private(set) var inactive: Set<String> = []
    /// The gap the next report will mention.
    @Published private(set) var away: FleetReport.Away?
    let uploader: FleetUploader
    private let stateURL: URL
    private struct State: Codable { var lastEnd: Date?; var away: FleetReport.Away?; var scanSent: Date? }
    private var state = State()
    private var observers: [NSObjectProtocol] = []

    /// The last full 10 minute report.
    @Published private(set) var last: FleetReport?
    /// Its size as it would be sent (gzipped JSON).
    @Published private(set) var lastBytes: Int?
    /// Full reports built since the app started.
    @Published private(set) var count = 0

    private let collector = FleetCollector()
    /// Snapshots: collect and show, but write nothing.
    private let readOnly: Bool
    private var versions: [String: String?] = [:]
    /// Crash reports already counted, so one is never sent twice.
    private var countedCrashes: Set<String> = []
    private var sealing = false
    let saveURL: URL

    init(supportDir: URL, readOnly: Bool) {
        self.readOnly = readOnly
        saveURL = supportDir.appendingPathComponent("fleet-last-report.json")
        stateURL = supportDir.appendingPathComponent("fleet-state.json")
        uploader = FleetUploader(dir: supportDir.appendingPathComponent("fleet-queue"))
        if let d = try? Data(contentsOf: stateURL), let s = try? FleetReport.decoder.decode(State.self, from: d) { state = s }
        // Not running since the last report (logged out, shut down, quit): say so in the next one.
        if state.away == nil, let end = state.lastEnd, Date().timeIntervalSince(end) > 2 * Fleet.window {
            state.away = .init(since: end, reason: "notRunning")
        }
        away = state.away
        if let d = try? Data(contentsOf: saveURL), let r = try? FleetReport.decoder.decode(FleetReport.self, from: d) {
            last = r
            lastBytes = (try? AWSDeviceAuth.gzip(d))?.count
        }
        // Crash reports from before this launch belong to earlier windows.
        countedCrashes = Set(Self.crashFiles(since: Date().addingTimeInterval(-86_400)).map(\.path))
    }

    var nextReport: Date { Fleet.windowStart(Date()).addingTimeInterval(Fleet.window) }

    /// Set up, not paused by IT, and the Mac in use.
    var sending: Bool { Managed.metricsConfigured && !Managed.metricsPaused && inactive.isEmpty }

    // MARK: In use or not

    func watchActivity() {
        let ws = NSWorkspace.shared.notificationCenter
        let dc = DistributedNotificationCenter.default()
        func on(_ c: NotificationCenter, _ name: Notification.Name, _ reason: String, _ inUse: Bool) {
            observers.append(c.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.set(reason, inUse: inUse) }
            })
        }
        on(dc, .init("com.apple.screenIsLocked"), "locked", false)
        on(dc, .init("com.apple.screenIsUnlocked"), "locked", true)
        on(ws, NSWorkspace.willSleepNotification, "asleep", false)
        on(ws, NSWorkspace.didWakeNotification, "asleep", true)
        on(ws, NSWorkspace.screensDidSleepNotification, "displayOff", false)
        on(ws, NSWorkspace.screensDidWakeNotification, "displayOff", true)
        on(ws, NSWorkspace.sessionDidResignActiveNotification, "otherUser", false)
        on(ws, NSWorkspace.sessionDidBecomeActiveNotification, "otherUser", true)
        // Launched while locked (an MDM restart, a login item before unlock).
        if let d = CGSessionCopyCurrentDictionary() as? [String: Any] {
            if d["CGSSessionScreenIsLocked"] as? Bool == true { set("locked", inUse: false) }
            if d[kCGSessionOnConsoleKey as String] as? Bool == false { set("otherUser", inUse: false) }
        }
    }

    private func set(_ reason: String, inUse: Bool) {
        if inUse {
            inactive.remove(reason)
            if inactive.isEmpty { uploader.flush() }
            return
        }
        let was = inactive.isEmpty
        inactive.insert(reason)
        guard was else { return }
        // The part window is dropped: a report covers only time in use.
        collector.discard()
        if state.away == nil { state.away = .init(since: Date(), reason: reason); saveState() }
        away = state.away
    }

    private func saveState() {
        guard !readOnly, let d = try? FleetReport.encoder.encode(state) else { return }
        Diagnostics.write(d, to: stateURL, what: "fleet state")
    }

    /// The window so far.
    func draft(_ model: Model) -> FleetReport? {
        collector.draft(device: device(model), storage: storage(model.storage), crashes: [])
    }

    // MARK: Feeding

    func observe(_ model: Model) {
        guard inactive.isEmpty else { return }
        let now = Date()
        sealIfDue(model, now: now)
        let usage = model.processUsage
        let processes = model.sentinel.latest.map { s -> FleetCollector.Process in
            let (key, name) = appOf(s.path)
            let u = usage[s.pid]
            return .init(pid: s.pid, key: key, name: name, path: s.path, version: version(s.path),
                         cpu: s.cpu, memory: u?.footprint ?? UInt64(s.rssKB) * 1024, pageins: u?.pageins, gpu: model.gpuShares[s.pid])
        }
        collector.observe(.init(at: now, cpu: model.machineLoad, memory: model.memory, gpu: model.gpu, battery: model.battery,
                                thermal: model.thermal.rawValue, chipC: model.chipTemp?.die ?? model.chipTemp?.cpu, processes: processes))
    }

    func observe(link: NetworkLink, speed: Throughput.Point?) {
        guard inactive.isEmpty else { return }
        lookUpISP(link)
        collector.observe(link: .init(at: Date(), link: Self.kind(link), vpn: link.vpn, site: nil, wifi: link.wifi,
                                      down: speed?.down, up: speed?.up, isp: isp))
    }

    // MARK: Internet provider

    /// The provider of the line in use, for the fleet's ISP comparison. Looked up only while
    /// reports are being sent with network readings, again when the network changes and every 30 minutes.
    private var isp: ISPInfo?
    /// Why the last lookup on this network found nothing; nil once one works.
    @Published private(set) var ispProblem: ISPLookupProblem?
    private var ispNetwork: String?
    private var ispAt = Date.distantPast
    private var ispLooking = false

    private func lookUpISP(_ link: NetworkLink) {
        let network = link.interface.map { "\($0) \(link.gateway ?? "-") \(link.wifi?.ssid ?? "") \(link.vpn ?? "")" }
        if network != ispNetwork { isp = nil; ispProblem = nil; ispNetwork = network; ispAt = .distantPast }
        // IT turned the lookup off (DisableISPLookup): no provider, AS number or public address.
        if Managed.noISPLookup { isp = nil; ispProblem = nil; return }
        guard network != nil, sending, Managed.fleetPolicy.network, !ispLooking, Date().timeIntervalSince(ispAt) >= 1800 else { return }
        ispLooking = true
        ispAt = Date()
        Task.detached(priority: .utility) {
            let (found, problem) = await Self.findISP()
            await MainActor.run {
                self.ispLooking = false
                // Still the same network: the answer belongs to it.
                if self.ispNetwork == network { self.isp = found; self.ispProblem = found == nil ? problem : nil; if found == nil { self.ispAt = Date().addingTimeInterval(-1500) } }
            }
        }
    }

    /// The public address from ip.zscaler.com (which, through Zscaler, names the line's own gateway),
    /// else Cloudflare's trace; then its network and name from Team Cymru over DNS.
    private nonisolated static func findISP() async -> (ISPInfo?, ISPLookupProblem?) {
        var ip: String?
        if let page = await get("https://ip.zscaler.com/"), let z = NetParse.zscalerPage(page) {
            ip = ISP.publicIP(z)
            if z.throughProxy && ip == nil { return (nil, .zscalerOnly) }   // only Zscaler's own address: not the line's
        } else if let trace = await get("https://1.1.1.1/cdn-cgi/trace") {
            ip = ISP.traceIP(trace)
        }
        guard let ip, let q = DNSMap.cymruQuery(ip) else { return (nil, .noAddress) }
        guard let o = NetParse.cymruOrigin(sh("/usr/bin/dig", [q, "TXT", "+short", "+time=2", "+tries=1"], timeout: 5)) else { return (nil, .cymruDNS) }
        let name = await DNSMapStore.asName(o.asn).map(ISP.tidy) ?? "AS\(o.asn)"
        return (ISPInfo(name: name, asn: o.asn, ip: ip), nil)
    }

    private nonisolated static func get(_ url: String) async -> String? {
        guard let u = URL(string: url) else { return nil }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, resp) = try? await session.data(from: u), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func observe(traffic: [String: (name: String, path: String, down: UInt64, up: UInt64)], at: Date) {
        guard inactive.isEmpty else { return }
        collector.observe(traffic: traffic, at: at)
    }

    func observe(starts s: (started: Int, by: [String: Int], detail: [String: String], kernel: Double?), at: Date) {
        guard inactive.isEmpty else { return }
        collector.observe(started: s.started, by: s.by, detail: s.detail, kernel: s.kernel, at: at)
    }

    func observe(test: LinkHealth) {
        guard inactive.isEmpty else { return }
        collector.observe(test: test)
    }

    static func kind(_ l: NetworkLink) -> String {
        guard l.interface != nil else { return "offline" }
        if l.isHotspot { return "hotspot" }
        if l.wifi != nil { return "wifi" }
        switch l.kind {
        case "VPN": return "vpn"
        case "Ethernet": return "ethernet"
        default: return "other"
        }
    }

    private func sealIfDue(_ model: Model, now: Date) {
        guard !sealing, let start = collector.start, now >= start.addingTimeInterval(Fleet.window) else { return }
        // The crash reports for the window that ended, read off the main thread, then the report.
        sealing = true
        let seen = countedCrashes
        let running = Set(model.sentinel.latest.map { Fleet.label(name: Model.appName(Model.appKey($0.path)), path: $0.path) })
        let end = start.addingTimeInterval(Fleet.window)
        Task.detached(priority: .utility) {
            let found = Self.crashes(since: start, until: end, skip: seen, running: running)
            await MainActor.run {
                self.sealing = false
                self.countedCrashes.formUnion(found.files)
                guard self.inactive.isEmpty,
                      var r = self.collector.seal(now: Date(), device: self.device(model), storage: self.storage(model.storage), crashes: found.crashes)
                else { return }
                // The folder scan runs every 6 hours: sent once, not with every report.
                if let at = r.storage?.scan?.at, at == self.state.scanSent { r.storage?.scan = nil }
                r.away = self.state.away
                // What the organisation turned off is never kept or shown as sent.
                let policy = Managed.fleetPolicy
                r = policy.apply(r)
                r.device.id = Managed.metricsConfigured ? FleetUploader.serial.map(policy.deviceID) : nil
                self.last = r
                self.count += 1
                // Not set up: kept in memory for "See what would be sent", nothing encoded or written.
                guard Managed.metricsConfigured, let data = try? FleetReport.encoder.encode(r) else { self.lastBytes = nil; return }
                self.lastBytes = (try? AWSDeviceAuth.gzip(data))?.count
                guard !self.readOnly else { return }
                Diagnostics.write(data, to: self.saveURL, what: "fleet report")
                guard !Managed.metricsPaused else { return }
                self.uploader.add(r)
                if let at = r.storage?.scan?.at { self.state.scanSent = at }
                self.state.away = nil
                self.away = nil
                self.state.lastEnd = r.to
                self.saveState()
            }
        }
    }

    // MARK: Readings

    /// A program's app key and name, worked out once per path rather than on every tick.
    private var apps: [String: (key: String, name: String)] = [:]
    private func appOf(_ path: String) -> (key: String, name: String) {
        if let a = apps[path] { return a }
        if apps.count > 4000 { apps.removeAll() }
        let key = Model.appKey(path)
        let a = (key, Model.appName(key))
        apps[path] = a
        return a
    }

    private func version(_ path: String) -> String? {
        guard let bundle = AppIdentity.bundlePath(of: path) else { return nil }
        if let v = versions[bundle] { return v }
        let v = Bundle(path: bundle)?.infoDictionary?["CFBundleShortVersionString"] as? String
        versions[bundle] = v
        return v
    }

    private lazy var hardware: (model: String, chip: String) = (Self.sysctl("hw.model") ?? "Mac", Self.sysctl("machdep.cpu.brand_string") ?? "")

    func device(_ model: Model) -> FleetReport.Device {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return .init(id: nil, model: hardware.model, chip: hardware.chip,
                     memoryGB: Fleet.gb(ProcessInfo.processInfo.physicalMemory).rounded(),
                     diskGB: model.storage.disk.map { Fleet.gb($0.total).rounded() } ?? 0,
                     macOS: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
                     app: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
                     uptimeHours: Fleet.r(ProcessInfo.processInfo.systemUptime / 3600))
    }

    func storage(_ s: StorageStore) -> FleetReport.Storage? {
        guard let d = s.disk else { return nil }
        let growth = StorageAnalysis.growthPerDay(s.history.since(Date().addingTimeInterval(-7 * 86_400)))
        let known = Set(StoragePlace.all.map(\.key))
        let scan = s.foundAt.map { at -> FleetReport.Storage.Scan in
            let f = s.found
            func item(_ xs: [FoundItem]) -> FleetReport.Storage.Item { .init(count: xs.count, gb: Fleet.gb(xs.reduce(0) { $0 + $1.bytes })) }
            return .init(at: at, fullDiskAccess: s.fullAccess,
                         folders: f.places.filter { known.contains($0.key) }.mapValues(Fleet.gb),
                         recoverable: ["downloads": item(f.downloads), "installers": item(f.installers), "movies": item(f.movies),
                                       "unusedApps": item(f.unusedApps), "nodeModules": item(f.nodeModules),
                                       "photoFolders": .init(count: f.photoFolders.count, gb: Fleet.gb(f.photoFolders.reduce(0) { $0 + $1.bytes }))],
                         localSnapshots: f.localSnapshots)
        }
        return .init(totalGB: Fleet.gb(d.total), freeGB: Fleet.gb(d.available),
                     growthGBPerDay: growth.map { Fleet.r($0 / 1_073_741_824) },
                     daysUntilFull: StorageAnalysis.daysUntilFull(free: d.available, trash: s.trashBytes, perDay: growth).map { $0.rounded() },
                     scan: scan)
    }

    nonisolated static func sysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    // MARK: Crashes

    nonisolated static let crashDirs = [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports").path,
                                        "/Library/Logs/DiagnosticReports"]

    nonisolated static func crashFiles(since: Date, until: Date = .distantFuture) -> [(path: String, name: String)] {
        crashDirs.flatMap { dir -> [(path: String, name: String)] in
            let url = URL(fileURLWithPath: dir)
            // A new report changes the folder's date: nothing added since `since`, nothing to read.
            if let m = (try? FileManager.default.attributesOfItem(atPath: dir))?[.modificationDate] as? Date, m < since { return [] }
            let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            return items.compactMap { u in
                guard let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      d >= since, d < until else { return nil }
                return (u.path, u.lastPathComponent)
            }
        }
    }

    /// Crashes in the window, by program. A program without an app bundle that was not seen
    /// running is sent without its name: it may be someone's own project.
    nonisolated static func crashes(since: Date, until: Date, skip: Set<String>, running: Set<String>) -> (crashes: [FleetReport.Crash], files: [String]) {
        var counts: [String: (version: String?, count: Int)] = [:]
        var files: [String] = []
        for f in crashFiles(since: since, until: until) where !skip.contains(f.path) {
            files.append(f.path)
            guard let h = FileHandle(forReadingAtPath: f.path) else { continue }
            let text = String(decoding: (try? h.read(upToCount: 16_384)) ?? Data(), as: UTF8.self)
            try? h.close()
            guard !CheckParse.notACrash(text), let c = Fleet.crash(header: text, fileName: f.name) else { continue }
            let name = c.bundleID != nil || running.contains(c.name) || f.name.hasPrefix("JetsamEvent") ? c.name : Fleet.ownProgram
            counts[name, default: (c.version, 0)].count += 1
        }
        let list = counts.map { FleetReport.Crash(name: $0.key, version: $0.value.version, count: $0.value.count) }
            .sorted { $0.count > $1.count }
        return (list, files)
    }
}
