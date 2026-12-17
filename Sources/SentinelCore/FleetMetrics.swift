import Foundation

// Fleet metrics: what one Mac reports every 2 minutes for the estate dashboards.
// metrics/COLLECTOR.md lists every field and what is never sent. FleetCollector builds the
// report, FleetQueue keeps it until it is sent, FleetSend decides when.

public enum Fleet {
    /// One report per 2 minute window, aligned to the clock in UTC (10:00, 10:02, ...).
    public static let window: TimeInterval = 120
    /// Bumped when a field changes meaning, so the merge job can read old and new files.
    /// 2: 2 minute windows, `away`, several reports per file (one JSON object a line).
    public static let schema = 2
    /// Apps listed per report: the top ones by CPU and by memory; graphics and swap reads get
    /// `appsPerSmallList`. Few, because a report goes every 2 minutes.
    public static let appsPerList = 8
    public static let appsPerSmallList = 3
    /// An app is listed by memory only from this size (MB): small ones say nothing.
    public static let appMemoryFloorMB: Double = 200
    /// One reading stands for at most this long, so a Mac asleep for an hour does not count
    /// that hour as busy or on battery.
    public static let maxStep: TimeInterval = 60
    public static let pageSize = UInt64(vm_page_size)

    public static func windowStart(_ at: Date) -> Date {
        Date(timeIntervalSince1970: (at.timeIntervalSince1970 / window).rounded(.down) * window)
    }

    /// Two decimals: plenty for a dashboard, and keeps the file small.
    public static func r(_ v: Double) -> Double { (v * 100).rounded() / 100 }
    public static func gb(_ bytes: UInt64) -> Double { r(Double(bytes) / 1_073_741_824) }
    public static func mb(_ bytes: UInt64) -> Double { (Double(bytes) / 1_048_576).rounded() }

    /// What a program is called in the report. Apps, anything installed under ~/Library, ~/Applications
    /// or a hidden tools folder (~/.nvm, ~/.local) keep their names: they are products. A program
    /// elsewhere in the home folder is usually someone's own project, and its name could say what
    /// they work on, so it is sent only as this.
    public static let ownProgram = "Program in home folder"

    public static func label(name: String, path: String, home: String = NSHomeDirectory()) -> String {
        let h = home.hasSuffix("/") ? home : home + "/"
        guard path.hasPrefix(h) else { return name }
        if path.contains(".app/") || path.hasSuffix(".app") { return name }
        let first = path.dropFirst(h.count).split(separator: "/").first.map(String.init) ?? ""
        if first.hasPrefix(".") || first == "Library" || first == "Applications" { return name }
        return ownProgram
    }

    /// A crash report's first line (the .ips header): which program, its version, and whether
    /// it is a crash at all. nil for anything that is not a crash.
    public static func crash(header: String, fileName: String) -> (name: String, version: String?, bundleID: String?)? {
        if fileName.hasPrefix("JetsamEvent") { return ("Out of memory (macOS closed apps)", nil, nil) }
        guard fileName.hasSuffix(".ips") || fileName.hasSuffix(".crash"),
              let line = header.split(separator: "\n", maxSplits: 1).first,
              let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return nil }
        // 309: a crash. 109: a crash in the older format. Hangs, spins and resource reports are other kinds.
        guard let type = obj["bug_type"] as? String, type == "309" || type == "109" else { return nil }
        guard let name = (obj["app_name"] as? String) ?? (obj["name"] as? String), !name.isEmpty else { return nil }
        let v = obj["app_version"] as? String
        let b = obj["bundleID"] as? String
        return (name, v?.isEmpty == false ? v : nil, b?.isEmpty == false ? b : nil)
    }
}

// MARK: The report

/// Average, 95th percentile and peak of the readings in a window.
public struct FleetStat: Codable, Equatable, Sendable {
    public var avg: Double
    public var p95: Double
    public var max: Double

    public static func of(_ xs: [Double]) -> FleetStat? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        let i = Swift.max(0, Int((Double(s.count) * 0.95).rounded(.up)) - 1)
        return FleetStat(avg: Fleet.r(s.reduce(0, +) / Double(s.count)), p95: Fleet.r(s[i]), max: Fleet.r(s[s.count - 1]))
    }
}

public struct FleetReport: Codable, Equatable, Sendable {
    public var schema = Fleet.schema
    public var device: Device
    /// The window, start inclusive, end exclusive.
    public var from: Date
    public var to: Date
    /// Minutes of the window the app was running and the Mac awake.
    public var awakeMinutes: Double
    /// Whole machine busy, 0 to 100 (100 = every core busy).
    public var cpu: FleetStat?
    public var memory: Memory?
    /// Graphics chip busy, 0 to 100.
    public var gpu: FleetStat?
    public var power: Power?
    /// One entry per minute the Mac was awake.
    public var network: [NetMinute] = []
    public var storage: Storage?
    public var apps: [App] = []
    public var crashes: [Crash] = []
    /// Processes started in the window and who started them. Many short-lived processes cost
    /// kernel time that no process row shows. Nil when the app had no process readings.
    public var starts: Starts? = nil
    /// Set on the first report after a time with nothing sent: when that began and why.
    public var away: Away?

    /// Dates as text (2026-12-13T10:00:00Z) and keys in a fixed order, so two copies of one report match.
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public struct Device: Codable, Equatable, Sendable {
        /// From the Mac's certificate when uploads are set up; nil in the preview.
        public var id: String?
        public var model: String
        public var chip: String
        public var memoryGB: Double
        public var diskGB: Double
        public var macOS: String
        public var app: String
        public var uptimeHours: Double
        public init(id: String? = nil, model: String, chip: String, memoryGB: Double, diskGB: Double, macOS: String, app: String, uptimeHours: Double) {
            self.id = id; self.model = model; self.chip = chip; self.memoryGB = memoryGB; self.diskGB = diskGB
            self.macOS = macOS; self.app = app; self.uptimeHours = uptimeHours
        }
    }

    public struct Memory: Codable, Equatable, Sendable {
        /// Memory used (app, wired, compressed) as a percent of installed.
        public var usedPercent: FleetStat
        /// Minutes at each pressure level.
        public var warningMinutes: Double
        public var criticalMinutes: Double
        public var swapUsedMB: FleetStat
        /// Moved to and from the swap file during the window: the cost of too little memory.
        public var swapInMB: Double
        public var swapOutMB: Double
        public var compressedMB: Double
    }

    public struct Power: Codable, Equatable, Sendable {
        public var onBatteryMinutes: Double
        public var batteryStart: Int?
        public var batteryEnd: Int?
        /// Watts drawn from the battery or charger.
        public var watts: FleetStat?
        /// Full charge now against new, percent.
        public var batteryHealth: Int?
        public var cycles: Int?
        public var lowPowerMode: Bool
        /// Minutes macOS said the Mac was hot (thermal state serious or critical).
        public var hotMinutes: Double
        /// Hottest the chip got, °C.
        public var chipMaxC: Double?
    }

    public struct NetMinute: Codable, Equatable, Sendable {
        /// Minutes since the start of the window, 0 to 9.
        public var m: Int
        /// wifi, ethernet, hotspot, vpn or offline.
        public var link: String
        /// The VPN or zero trust client carrying traffic (Zscaler, GlobalProtect...), if any.
        public var vpn: String?
        /// Office name from the organisation's list; nil means home or elsewhere. Not yet set.
        public var site: String?
        public var rssi: Int?
        public var noise: Int?
        public var band: Double?
        public var linkMbps: Double?
        /// Average Mbit/s actually moved this minute.
        public var downMbps: Double?
        public var upMbps: Double?
        /// From the network test, when one ran this minute: round trip ms and percent lost.
        public var routerMs: Double?
        public var routerLoss: Double?
        public var internetMs: Double?
        public var internetLoss: Double?
        public var dnsMs: Double?
        public var dnsFailed: Bool?
        /// TCP bytes sent again, percent.
        public var resentPercent: Double?
        /// The internet provider of the line in use: tidied name, AS number and public address.
        public var isp: String? = nil
        public var asn: Int? = nil
        public var ip: String? = nil
    }

    public struct Storage: Codable, Equatable, Sendable {
        public var totalGB: Double
        public var freeGB: Double
        public var growthGBPerDay: Double?
        public var daysUntilFull: Double?
        /// The last folder scan (every 6 hours). nil until one has run.
        public var scan: Scan?
        public init(totalGB: Double, freeGB: Double, growthGBPerDay: Double?, daysUntilFull: Double?, scan: Scan?) {
            self.totalGB = totalGB; self.freeGB = freeGB; self.growthGBPerDay = growthGBPerDay; self.daysUntilFull = daysUntilFull; self.scan = scan
        }

        public struct Scan: Codable, Equatable, Sendable {
            public var at: Date
            /// False: without Full Disk Access some folders could not be measured; they are missing, not zero.
            public var fullDiskAccess: Bool
            /// Known folders by key (StoragePlace.all: downloads, caches, derivedData...), GB.
            public var folders: [String: Double]
            /// What could be cleaned up, as totals: counts and GB, never file names.
            public var recoverable: [String: Item]
            public var localSnapshots: Int
            public init(at: Date, fullDiskAccess: Bool, folders: [String: Double], recoverable: [String: Item], localSnapshots: Int) {
                self.at = at; self.fullDiskAccess = fullDiskAccess; self.folders = folders; self.recoverable = recoverable; self.localSnapshots = localSnapshots
            }
        }

        public struct Item: Codable, Equatable, Sendable {
            public var count: Int
            public var gb: Double
            public init(count: Int, gb: Double) { self.count = count; self.gb = gb }
        }
    }

    public struct App: Codable, Equatable, Sendable {
        public var name: String
        public var version: String?
        /// Percent of one core: 100 = one core busy all the time.
        public var cpuAvg: Double
        public var cpuMax: Double
        public var memoryMaxMB: Double
        /// Read back from disk into memory (page-ins) during the window: swap and memory-mapped files.
        /// macOS does not say which process swaps, so this and memory stand in for it.
        public var pageInMB: Double
        /// Share of the graphics chip, percent.
        public var gpuAvg: Double?
        public var processes: Int
        /// Data the app received and sent during the window, MB (nettop, all its processes).
        /// Nil when it moved nothing or the reading was not available.
        public var netDownMB: Double? = nil
        public var netUpMB: Double? = nil
        /// Received and sent together, MB.
        public var netMB: Double { (netDownMB ?? 0) + (netUpMB ?? 0) }
    }

    /// Nothing is sent while a Mac is locked, asleep, logged out or switched to another user,
    /// or while the app is not running. The next report says so, once.
    public struct Away: Codable, Equatable, Sendable {
        public var since: Date
        /// locked, asleep, otherUser, or notRunning (logged out, shut down, or the app quit).
        public var reason: String
        public init(since: Date, reason: String) { self.since = since; self.reason = reason }
    }

    public struct Starts: Codable, Equatable, Sendable {
        /// Processes started during the window (how far the newest pid moved on), caught by a sample or not.
        public var count: Int
        /// The kernel's share of the whole machine, 0 to 100, averaged over the window: where the
        /// cost of starting and ending processes shows.
        public var kernelAvg: Double?
        /// The biggest starters among the new processes the samples caught, up to 5.
        public var top: [Starter]
        public init(count: Int, kernelAvg: Double?, top: [Starter]) { self.count = count; self.kernelAvg = kernelAvg; self.top = top }

        public struct Starter: Codable, Equatable, Sendable {
            /// The script, program or family that started them (`Fleet.label` rules for the home folder).
            public var name: String
            /// Its share of the new processes the samples caught, 0 to 1.
            public var share: Double
            public init(name: String, share: Double) { self.name = name; self.share = share }
        }
    }

    public struct Crash: Codable, Equatable, Sendable {
        public var name: String
        public var version: String?
        public var count: Int
        public init(name: String, version: String?, count: Int) { self.name = name; self.version = version; self.count = count }
    }
}

// MARK: Collecting

/// Builds one report per 2 minute window from the readings the app already takes. Not thread
/// safe: feed it from one thread (the app's main thread).
public final class FleetCollector {
    public struct Process: Sendable {
        public var pid: Int32
        /// Groups processes into one app (the app bundle, or the program).
        public var key: String
        public var name: String
        public var path: String
        public var version: String?
        /// Percent of one core.
        public var cpu: Double
        public var memory: UInt64
        /// Pages read in since the process started (a running count, as the kernel gives it).
        public var pageins: UInt64?
        public var gpu: Double?
        public init(pid: Int32, key: String, name: String, path: String, version: String? = nil, cpu: Double, memory: UInt64, pageins: UInt64? = nil, gpu: Double? = nil) {
            self.pid = pid; self.key = key; self.name = name; self.path = path; self.version = version
            self.cpu = cpu; self.memory = memory; self.pageins = pageins; self.gpu = gpu
        }
    }

    public struct Tick: Sendable {
        public var at: Date
        /// Whole machine, 0 to 100.
        public var cpu: Double
        public var memory: MemoryStatus?
        public var gpu: Double?
        public var battery: BatteryStatus?
        /// ProcessInfo.ThermalState raw value: 2 serious, 3 critical.
        public var thermal: Int
        public var chipC: Double?
        public var processes: [Process]
        public init(at: Date, cpu: Double, memory: MemoryStatus? = nil, gpu: Double? = nil, battery: BatteryStatus? = nil,
                    thermal: Int = 0, chipC: Double? = nil, processes: [Process] = []) {
            self.at = at; self.cpu = cpu; self.memory = memory; self.gpu = gpu; self.battery = battery
            self.thermal = thermal; self.chipC = chipC; self.processes = processes
        }
    }

    /// The link every few seconds: what kind and how much moved.
    public struct Link: Sendable {
        public var at: Date
        public var link: String
        public var vpn: String?
        public var site: String?
        public var wifi: WiFiInfo?
        /// Bytes a second.
        public var down: Double?
        public var up: Double?
        public var isp: ISPInfo?
        public init(at: Date, link: String, vpn: String? = nil, site: String? = nil, wifi: WiFiInfo? = nil, down: Double? = nil, up: Double? = nil,
                    isp: ISPInfo? = nil) {
            self.at = at; self.link = link; self.vpn = vpn; self.site = site; self.wifi = wifi; self.down = down; self.up = up; self.isp = isp
        }
    }

    public private(set) var start: Date?
    private var lastAt: Date?
    private var awake: TimeInterval = 0
    private var cpu: [Double] = [], gpu: [Double] = [], used: [Double] = [], swap: [Double] = [], watts: [Double] = []
    private var warning: TimeInterval = 0, critical: TimeInterval = 0, onBattery: TimeInterval = 0, hot: TimeInterval = 0
    private var swapFirst: (ins: UInt64, outs: UInt64)?, swapLast: (ins: UInt64, outs: UInt64)?
    private var compressed: [Double] = []
    private var batteryFirst: BatteryStatus?, batteryLast: BatteryStatus?
    private var chipMax: Double?
    private var lowPower = false
    private var apps: [String: AppAcc] = [:]
    private var lastPageins: [Int32: UInt64] = [:]
    private var minutes: [Int: MinuteAcc] = [:]
    private var started = 0, startedBy: [String: Int] = [:], kernel: [Double] = [], startsSeen = false

    private struct AppAcc {
        var name: String, version: String?
        var cpuSeconds: Double = 0, cpuMax: Double = 0, memoryMax: UInt64 = 0, pageins: UInt64 = 0
        var gpuSeconds: Double = 0, gpuSeen = false
        var netDown: UInt64 = 0, netUp: UInt64 = 0
        var pids: Set<Int32> = []
    }

    private struct MinuteAcc {
        var link: Link?
        var down: [Double] = [], up: [Double] = []
        var test: LinkHealth?
    }

    /// The home folder, to tell someone's own programs from installed ones.
    let home: String

    public init(home: String = NSHomeDirectory()) { self.home = home }

    /// The window being filled is over: the report for it, and the collector starts the next
    /// one. nil when the window is not over, or the app saw none of it.
    public func seal(now: Date, device: FleetReport.Device, storage: FleetReport.Storage?, crashes: [FleetReport.Crash]) -> FleetReport? {
        guard let s = start, now >= s.addingTimeInterval(Fleet.window) else { return nil }
        defer { reset(to: Fleet.windowStart(now)) }
        guard awake > 0 else { return nil }
        return report(from: s, device: device, storage: storage, crashes: crashes)
    }

    /// The report so far, for the preview.
    public func draft(device: FleetReport.Device, storage: FleetReport.Storage?, crashes: [FleetReport.Crash]) -> FleetReport? {
        guard let s = start, awake > 0 else { return nil }
        return report(from: s, device: device, storage: storage, crashes: crashes)
    }

    /// The Mac stopped being in use (locked, asleep, logged out): the part window is dropped,
    /// and the gap counts for nothing when it comes back.
    public func discard() {
        start = nil
        lastAt = nil
        lastPageins = [:]
        swapLast = nil
    }

    public func observe(_ t: Tick) {
        begin(t.at)
        let dt = lastAt.map { min(max(0, t.at.timeIntervalSince($0)), Fleet.maxStep) } ?? 0
        lastAt = t.at
        awake += dt
        cpu.append(t.cpu)
        if let g = t.gpu { gpu.append(g) }
        if let m = t.memory, m.total > 0 {
            used.append(Double(m.used) / Double(m.total) * 100)
            swap.append(Double(m.swapUsed) / 1_048_576)
            compressed.append(Double(m.compressed) / 1_048_576)
            if m.pressure == .warning { warning += dt }
            if m.pressure == .critical { critical += dt }
            if swapFirst == nil { swapFirst = (m.swapIns, m.swapOuts) }
            swapLast = (m.swapIns, m.swapOuts)
        }
        if let b = t.battery {
            if batteryFirst == nil { batteryFirst = b }
            batteryLast = b
            if b.onBattery { onBattery += dt }
            if let w = b.watts { watts.append(w) }
            lowPower = lowPower || b.lowPowerMode
        }
        if t.thermal >= 2 { hot += dt }
        if let c = t.chipC { chipMax = max(chipMax ?? c, c) }
        for p in t.processes {
            var a = apps[p.key] ?? AppAcc(name: Fleet.label(name: p.name, path: p.path, home: home), version: p.version)
            a.pids.insert(p.pid)
            a.version = a.version ?? p.version
            if let n = p.pageins {
                if let b = lastPageins[p.pid], n >= b { a.pageins += (n - b) * Fleet.pageSize }
                lastPageins[p.pid] = n
            }
            apps[p.key] = a
        }
        // CPU and memory per app, summed over its processes this tick.
        for (key, group) in Dictionary(grouping: t.processes, by: \.key) {
            let c = group.reduce(0) { $0 + $1.cpu }
            let m = group.reduce(UInt64(0)) { $0 + $1.memory }
            guard var a = apps[key] else { continue }
            a.cpuSeconds += c * dt
            a.cpuMax = max(a.cpuMax, c)
            a.memoryMax = max(a.memoryMax, m)
            let gs = group.compactMap(\.gpu)
            if !gs.isEmpty { a.gpuSeconds += gs.reduce(0, +) * dt; a.gpuSeen = true }
            apps[key] = a
        }
        let live = Set(t.processes.map(\.pid))
        lastPageins = lastPageins.filter { live.contains($0.key) }
    }

    /// Bytes each app moved since the previous network reading, by the same app key as
    /// `Process.key`. An app not seen in a tick yet is added, named from `name` and `path`.
    public func observe(traffic: [String: (name: String, path: String, down: UInt64, up: UInt64)], at: Date) {
        begin(at)
        for (key, t) in traffic where t.down + t.up > 0 {
            var a = apps[key] ?? AppAcc(name: Fleet.label(name: t.name, path: t.path, home: home), version: nil)
            a.netDown += t.down
            a.netUp += t.up
            apps[key] = a
        }
    }

    /// One process reading's starts (RecentLoad.lastStarts): how many began since the reading
    /// before, who started the ones it caught, what each starter is, and the kernel's share.
    public func observe(started n: Int, by: [String: Int], detail: [String: String], kernel k: Double?, at: Date) {
        begin(at)
        startsSeen = true
        started += max(n, 0)
        for (name, c) in by { startedBy[Self.starter(name, detail: detail[name], home: home), default: 0] += c }
        if let k { kernel.append(k) }
    }

    /// A starter's name for the report. A shell command line becomes "Shell command" (it could
    /// carry anything); a script or program in someone's own folders follows `Fleet.label`.
    static func starter(_ name: String, detail: String?, home: String) -> String {
        if name.contains(" -c ") { return "Shell command" }
        let path = (detail ?? "").hasPrefix("~/") ? home + "/" + detail!.dropFirst(2) : detail ?? ""
        let n = path.hasPrefix("/") ? Fleet.label(name: name, path: path, home: home) : name
        return n.count > 60 ? String(n.prefix(60)) : n
    }

    public func observe(link l: Link) {
        begin(l.at)
        guard let m = minute(l.at) else { return }
        minutes[m, default: MinuteAcc()].link = l
        if let d = l.down { minutes[m]?.down.append(d) }
        if let u = l.up { minutes[m]?.up.append(u) }
    }

    /// A network test's result (latency, loss, DNS), filed under the minute it ran.
    public func observe(test: LinkHealth) {
        begin(test.at)
        guard let m = minute(test.at) else { return }
        minutes[m, default: MinuteAcc()].test = test
    }

    private func begin(_ at: Date) {
        if start == nil { reset(to: Fleet.windowStart(at)) }
    }

    private func minute(_ at: Date) -> Int? {
        guard let s = start else { return nil }
        let m = Int(at.timeIntervalSince(s) / 60)
        return (0..<Int(Fleet.window / 60)).contains(m) ? m : nil
    }

    private func reset(to s: Date) {
        start = s
        awake = 0
        cpu = []; gpu = []; used = []; swap = []; watts = []; compressed = []
        warning = 0; critical = 0; onBattery = 0; hot = 0
        swapFirst = swapLast.map { ($0.ins, $0.outs) }
        batteryFirst = nil; batteryLast = nil; chipMax = nil; lowPower = false
        apps = [:]
        minutes = [:]
        started = 0; startedBy = [:]; kernel = []; startsSeen = false
        // lastAt and lastPageins carry over: the first tick of the next window counts the time and
        // page-ins since the last one.
    }

    private func report(from s: Date, device: FleetReport.Device, storage: FleetReport.Storage?, crashes: [FleetReport.Crash]) -> FleetReport {
        var r = FleetReport(device: device, from: s, to: s.addingTimeInterval(Fleet.window), awakeMinutes: Fleet.r(awake / 60))
        r.cpu = FleetStat.of(cpu)
        r.gpu = FleetStat.of(gpu)
        if let u = FleetStat.of(used), let sw = FleetStat.of(swap) {
            let ins = swapLast.flatMap { l in swapFirst.map { l.ins >= $0.ins ? l.ins - $0.ins : 0 } } ?? 0
            let outs = swapLast.flatMap { l in swapFirst.map { l.outs >= $0.outs ? l.outs - $0.outs : 0 } } ?? 0
            r.memory = .init(usedPercent: u, warningMinutes: Fleet.r(warning / 60), criticalMinutes: Fleet.r(critical / 60),
                             swapUsedMB: sw, swapInMB: Fleet.mb(ins), swapOutMB: Fleet.mb(outs),
                             compressedMB: (compressed.reduce(0, +) / Double(max(compressed.count, 1))).rounded())
        }
        if let first = batteryFirst, let last = batteryLast {
            let health = last.maxCapacity.flatMap { m in last.designCapacity.flatMap { $0 > 0 ? Int((Double(m) / Double($0) * 100).rounded()) : nil } }
            r.power = .init(onBatteryMinutes: Fleet.r(onBattery / 60),
                            batteryStart: first.present ? first.percent : nil, batteryEnd: last.present ? last.percent : nil,
                            watts: FleetStat.of(watts), batteryHealth: last.present ? health : nil, cycles: last.present ? last.cycleCount : nil,
                            lowPowerMode: lowPower, hotMinutes: Fleet.r(hot / 60), chipMaxC: chipMax.map { $0.rounded() })
        } else if hot > 0 || chipMax != nil {
            r.power = .init(onBatteryMinutes: 0, watts: nil, lowPowerMode: false, hotMinutes: Fleet.r(hot / 60), chipMaxC: chipMax.map { $0.rounded() })
        }
        r.network = minutes.keys.sorted().compactMap { m in
            let acc = minutes[m]!
            guard acc.link != nil || acc.test != nil else { return nil }
            let mbps: ([Double]) -> Double? = { $0.isEmpty ? nil : Fleet.r($0.reduce(0, +) / Double($0.count) * 8 / 1_000_000) }
            let t = acc.test
            return FleetReport.NetMinute(m: m, link: acc.link?.link ?? "unknown", vpn: acc.link?.vpn, site: acc.link?.site,
                                         rssi: acc.link?.wifi?.rssi, noise: acc.link?.wifi?.noise, band: acc.link?.wifi?.band,
                                         linkMbps: acc.link?.wifi.map { Fleet.r($0.txRate) },
                                         downMbps: mbps(acc.down), upMbps: mbps(acc.up),
                                         routerMs: t?.routerMs.map(Fleet.r), routerLoss: t?.routerLoss.map(Fleet.r),
                                         internetMs: t?.internetMs.map(Fleet.r), internetLoss: t?.internetLoss.map(Fleet.r),
                                         dnsMs: t?.dnsMs.map(Fleet.r), dnsFailed: t.map { !$0.dnsOK },
                                         resentPercent: t?.packets?.resentPercent.map(Fleet.r),
                                         isp: acc.link?.isp?.name, asn: acc.link?.isp?.asn, ip: acc.link?.isp?.ip)
        }
        r.storage = storage
        r.apps = Self.pick(apps.values.map { a in
            FleetReport.App(name: a.name, version: a.version, cpuAvg: awake > 0 ? Fleet.r(a.cpuSeconds / awake) : 0,
                            cpuMax: Fleet.r(a.cpuMax), memoryMaxMB: Fleet.mb(a.memoryMax), pageInMB: Fleet.mb(a.pageins),
                            gpuAvg: a.gpuSeen && awake > 0 ? Fleet.r(a.gpuSeconds / awake) : nil, processes: a.pids.count,
                            netDownMB: a.netDown > 0 ? Fleet.r(Double(a.netDown) / 1_048_576) : nil,
                            netUpMB: a.netUp > 0 ? Fleet.r(Double(a.netUp) / 1_048_576) : nil)
        })
        r.crashes = crashes
        if startsSeen {
            let caught = Double(max(startedBy.values.reduce(0, +), 1))
            r.starts = .init(count: started, kernelAvg: kernel.isEmpty ? nil : Fleet.r(kernel.reduce(0, +) / Double(kernel.count)),
                             top: startedBy.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(5)
                                 .map { .init(name: $0.key, share: Fleet.r(Double($0.value) / caught)) })
        }
        return r
    }

    /// The top apps by CPU, by memory, by graphics, by page-ins and by network, each once. Several programs in
    /// the home folder become one "Program in home folder" line.
    static func pick(_ all: [FleetReport.App]) -> [FleetReport.App] {
        var merged: [FleetReport.App] = all.filter { $0.name != Fleet.ownProgram }
        let own = all.filter { $0.name == Fleet.ownProgram }
        if !own.isEmpty {
            merged.append(.init(name: Fleet.ownProgram, version: nil, cpuAvg: Fleet.r(own.reduce(0) { $0 + $1.cpuAvg }),
                                cpuMax: own.map(\.cpuMax).max() ?? 0, memoryMaxMB: own.reduce(0) { $0 + $1.memoryMaxMB },
                                pageInMB: own.reduce(0) { $0 + $1.pageInMB },
                                gpuAvg: own.contains { $0.gpuAvg != nil } ? Fleet.r(own.reduce(0) { $0 + ($1.gpuAvg ?? 0) }) : nil,
                                processes: own.reduce(0) { $0 + $1.processes },
                                netDownMB: own.contains { $0.netDownMB != nil } ? Fleet.r(own.reduce(0) { $0 + ($1.netDownMB ?? 0) }) : nil,
                                netUpMB: own.contains { $0.netUpMB != nil } ? Fleet.r(own.reduce(0) { $0 + ($1.netUpMB ?? 0) }) : nil))
        }
        let n = Fleet.appsPerList
        var keep: [String] = []
        func add(_ list: [FleetReport.App]) { for a in list where !keep.contains(a.name) { keep.append(a.name) } }
        let small = Fleet.appsPerSmallList
        add(Array(merged.filter { $0.cpuAvg >= 1 }.sorted { $0.cpuAvg > $1.cpuAvg }.prefix(n)))
        add(Array(merged.filter { $0.memoryMaxMB >= Fleet.appMemoryFloorMB }.sorted { $0.memoryMaxMB > $1.memoryMaxMB }.prefix(n)))
        add(Array(merged.filter { ($0.gpuAvg ?? 0) >= 1 }.sorted { ($0.gpuAvg ?? 0) > ($1.gpuAvg ?? 0) }.prefix(small)))
        add(Array(merged.filter { $0.pageInMB >= 1 }.sorted { $0.pageInMB > $1.pageInMB }.prefix(small)))
        add(Array(merged.filter { $0.netMB >= 1 }.sorted { $0.netMB > $1.netMB }.prefix(small)))
        // Two app bundles with the same name (two copies of an app) stay as the first, busiest one.
        let byName = Dictionary(merged.map { ($0.name, $0) }, uniquingKeysWith: { a, b in a.cpuAvg >= b.cpuAvg ? a : b })
        return keep.compactMap { byName[$0] }
    }
}
