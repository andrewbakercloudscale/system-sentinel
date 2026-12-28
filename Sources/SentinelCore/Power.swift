import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

/// The battery and power supply right now: what the Mac is drawing, what is left, and how
/// healthy the battery is. Everything comes from IOKit; no admin rights needed.
public struct BatteryStatus: Equatable, Sendable {
    public var present: Bool
    public var onBattery: Bool
    public var charging: Bool
    public var fullyCharged: Bool
    /// Charge, 0 to 100.
    public var percent: Int
    /// The whole Mac's draw in watts, from the power telemetry (works plugged in too), else
    /// the battery's current times its voltage.
    public var watts: Double?
    /// macOS's own estimate, in minutes. nil while it is still calculating.
    public var minutesToEmpty: Int?
    public var minutesToFull: Int?
    public var cycleCount: Int?
    /// The cycle count the battery is designed for (1000 on recent MacBooks).
    public var designCycles: Int?
    /// What the battery holds now against what it held new, in mAh.
    public var maxCapacity: Int?
    public var designCapacity: Int?
    /// "Normal", or macOS's warning such as "Check Battery" or "Service Recommended".
    public var condition: String?
    public var temperature: Double?
    public var adapterWatts: Int?
    /// Watts coming in from the charger right now. nil on battery or when the Mac does not say.
    public var powerIn: Double?
    /// Watts going into the battery (positive, charging) or out of it (negative, draining).
    /// Negative while plugged in means the charger cannot keep up.
    public var batteryWatts: Double?
    public var lowPowerMode: Bool
    /// Just plugged in: the power telemetry still shows no charger input and the battery's
    /// last on-battery reading. For a few seconds it would look as if the battery covered
    /// everything, so the battery figure is held back until the charger shows up.
    public var settling = false
    /// Plugged in, yet the battery is giving out power now: the watts it covers. nil otherwise.
    public var netDraw: Double? {
        guard !onBattery, let w = batteryWatts, w <= -0.5 else { return nil }
        return -w
    }
    /// Battery voltage in volts, to turn mAh into watt-hours.
    public var voltage: Double?
    /// The "Maximum Capacity" percentage System Settings shows. Apple's own figure, which
    /// runs a few points above the raw `maxCapacity / designCapacity`.
    public var appleMaxPercent: Int?

    /// Energy left in the battery, in watt-hours.
    public var energyLeft: Double? {
        guard let m = maxCapacity, let v = voltage, v > 0 else { return nil }
        return Double(m) * Double(percent) / 100 * v / 1000
    }

    /// macOS's estimate, else charge left over the current draw.
    public var minutesLeft: Int? {
        guard onBattery else { return nil }
        if let m = minutesToEmpty { return m }
        guard let e = energyLeft, let w = watts, w > 0.5 else { return nil }
        return Int(e / w * 60)
    }

    /// On battery with half an hour or less left (or 10% when there is no estimate):
    /// the menu bar icon becomes a flashing plug.
    public var needsPlugIn: Bool {
        guard onBattery else { return false }
        if let m = minutesLeft, m > 0 { return m <= 30 }
        return percent <= 10
    }

    /// Capacity now against new, in percent.
    public var health: Double? {
        guard let m = maxCapacity, let d = designCapacity, d > 0 else { return nil }
        return Double(m) / Double(d) * 100
    }

    /// How long the charge would last if unplugged now, at the current draw.
    public var minutesIfUnplugged: Int? {
        guard let e = energyLeft, let w = watts, w > 0.5 else { return nil }
        return Int(e / w * 60)
    }

    /// Minutes until full while charging: macOS's estimate, else the room left over what is going in.
    public var minutesUntilFull: Int? {
        guard charging, !fullyCharged, percent < 100 else { return nil }
        if let m = minutesToFull, m > 0 { return m }
        guard let cap = maxCapacity, let v = voltage, let w = batteryWatts, w > 0.5 else { return nil }
        return Int(Double(cap) * Double(100 - percent) / 100 * v / 1000 / w * 60)
    }

    /// Plugged in, yet the battery is still going down: the charger is too small for the load.
    public var losingOnPower: Bool {
        !onBattery && (batteryWatts ?? 0) <= -0.5
    }

    /// Minutes until empty while plugged into a charger that cannot keep up.
    public var minutesLeftOnPower: Int? {
        guard losingOnPower, let e = energyLeft, let w = batteryWatts else { return nil }
        return Int(e / -w * 60)
    }

    public init(present: Bool = true, onBattery: Bool = false, charging: Bool = false, fullyCharged: Bool = false,
                percent: Int = 100, watts: Double? = nil, minutesToEmpty: Int? = nil, minutesToFull: Int? = nil,
                cycleCount: Int? = nil, designCycles: Int? = nil, maxCapacity: Int? = nil, designCapacity: Int? = nil,
                condition: String? = nil, temperature: Double? = nil, adapterWatts: Int? = nil,
                powerIn: Double? = nil, batteryWatts: Double? = nil, lowPowerMode: Bool = false,
                voltage: Double? = nil) {
        self.powerIn = powerIn
        self.batteryWatts = batteryWatts
        self.voltage = voltage
        self.present = present
        self.onBattery = onBattery
        self.charging = charging
        self.fullyCharged = fullyCharged
        self.percent = percent
        self.watts = watts
        self.minutesToEmpty = minutesToEmpty
        self.minutesToFull = minutesToFull
        self.cycleCount = cycleCount
        self.designCycles = designCycles
        self.maxCapacity = maxCapacity
        self.designCapacity = designCapacity
        self.condition = condition
        self.temperature = temperature
        self.adapterWatts = adapterWatts
        self.lowPowerMode = lowPowerMode
    }
}

public enum PowerReader {
    /// nil on a Mac without a battery (iMac, Mac mini, Studio).
    public static func read() -> BatteryStatus? {
        let source = powerSource()
        let registry = smartBattery()
        guard source != nil || registry != nil else { return nil }
        var b = parse(registry: registry ?? [:], source: source ?? [:],
                      lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        if let h = appleHealth() {
            b.condition = h.condition ?? b.condition
            b.appleMaxPercent = h.maxPercent
        }
        return b
    }

    private nonisolated(unsafe) static var healthCache: (at: Date, value: (condition: String?, maxPercent: Int?)?)?
    private nonisolated(unsafe) static var healthReading = false
    private static let healthLock = NSLock()

    /// The condition and maximum capacity exactly as System Settings shows them, from
    /// system_profiler. They change slowly, so read at most every 10 minutes, and in the
    /// background: system_profiler takes about a second, and `read()` runs on the main thread.
    /// Until the first reading arrives this gives nil and the registry's own figures stand.
    static func appleHealth() -> (condition: String?, maxPercent: Int?)? {
        let (cached, start) = healthLock.withLock { () -> ((condition: String?, maxPercent: Int?)??, Bool) in
            let fresh = healthCache.map { Date().timeIntervalSince($0.at) < 600 } ?? false
            let start = !fresh && !healthReading
            if start { healthReading = true }
            return (healthCache?.value, start)
        }
        if start {
            DispatchQueue.global(qos: .utility).async {
                let value = readAppleHealth()
                healthLock.withLock { healthCache = (Date(), value); healthReading = false }
            }
        }
        return cached ?? nil
    }

    private static func readAppleHealth() -> (condition: String?, maxPercent: Int?)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        p.arguments = ["SPPowerDataType", "-json"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitOffMain()
        return parseAppleHealth(data)
    }

    /// Parses `system_profiler SPPowerDataType -json`. "Good" is what Settings calls Normal.
    public static func parseAppleHealth(_ data: Data) -> (condition: String?, maxPercent: Int?)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["SPPowerDataType"] as? [[String: Any]] else { return nil }
        for item in items {
            guard let h = item["sppower_battery_health_info"] as? [String: Any] else { continue }
            let raw = h["sppower_battery_health"] as? String
            let condition = raw.map { $0 == "Good" ? "Normal" : $0 }
            let max = (h["sppower_battery_health_maximum_capacity"] as? String)
                .flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) }
            return (condition, max)
        }
        return nil
    }

    /// Builds the status from the AppleSmartBattery registry entry and the IOPS power source
    /// description. Split out so it can be tested with recorded dictionaries.
    public static func parse(registry r: [String: Any], source s: [String: Any], lowPowerMode: Bool) -> BatteryStatus {
        func int(_ d: [String: Any], _ k: String) -> Int? { (d[k] as? NSNumber)?.intValue }
        func bool(_ d: [String: Any], _ k: String) -> Bool? { (d[k] as? NSNumber)?.boolValue }
        // The registry's amperage is unsigned 64-bit on some Macs; read it back as signed.
        func signed(_ k: String) -> Int? {
            guard let n = r[k] as? NSNumber else { return nil }
            return Int(truncatingIfNeeded: n.int64Value)
        }

        let state = s[kIOPSPowerSourceStateKey] as? String
        let onBattery = state.map { $0 == kIOPSBatteryPowerValue } ?? !(bool(r, "ExternalConnected") ?? true)
        let charging = bool(s, kIOPSIsChargingKey) ?? bool(r, "IsCharging") ?? false

        var watts: Double?
        if let t = r["PowerTelemetryData"] as? [String: Any], let load = int(t, "SystemLoad"), load > 0 {
            watts = Double(load) / 1000
        } else if let mv = int(r, "Voltage"), let ma = signed("InstantAmperage") ?? signed("Amperage"), ma != 0 {
            watts = Double(abs(ma)) * Double(mv) / 1_000_000
        }

        // Charger in, and battery in or out, both from the telemetry; else current times voltage.
        let telemetry = r["PowerTelemetryData"] as? [String: Any]
        let powerIn = onBattery ? nil : (telemetry.flatMap { int($0, "SystemPowerIn") }).flatMap { $0 > 0 ? Double($0) / 1000 : nil }
        var batteryWatts: Double?
        // Plugged in but the telemetry still says no input: it has not caught up yet.
        let settling = !onBattery && telemetry.flatMap { int($0, "SystemPowerIn") } == 0
        if settling {
            batteryWatts = nil
        } else if let n = telemetry?["BatteryPower"] as? NSNumber, n.int64Value != 0 {
            batteryWatts = Double(Int(truncatingIfNeeded: n.int64Value)) / 1000
        } else if let mv = int(r, "Voltage"), let ma = signed("InstantAmperage") ?? signed("Amperage") {
            batteryWatts = Double(ma) * Double(mv) / 1_000_000
        }

        // IOPS reports -1 while estimating; the registry uses 65535 for "unknown".
        func minutes(_ v: Int?) -> Int? { v.flatMap { $0 >= 0 && $0 < 65535 ? $0 : nil } }
        let toEmpty = onBattery ? minutes(int(s, kIOPSTimeToEmptyKey) ?? int(r, "AvgTimeToEmpty")) : nil
        let toFull = charging ? minutes(int(s, kIOPSTimeToFullChargeKey) ?? int(r, "AvgTimeToFull")) : nil

        let temp = int(r, "Temperature").map { Double($0) / 100 }
        let adapter = (r["AdapterDetails"] as? [String: Any]).flatMap { int($0, "Watts") }
        // IOPS's "BatteryHealth" says "Check Battery" on healthy Apple silicon batteries, so it
        // is not used; the condition comes from system_profiler in `read()`, else this flag.
        // Newer macOS keeps the capacities only inside "BatteryData".
        let data = r["BatteryData"] as? [String: Any]
        let condition = int(r, "PermanentFailureStatus").map { $0 == 0 ? "Normal" : "Service Recommended" }

        var status = BatteryStatus(
            present: bool(r, "BatteryInstalled") ?? (s[kIOPSIsPresentKey] as? Bool) ?? true,
            onBattery: onBattery, charging: charging,
            fullyCharged: bool(r, "FullyCharged") ?? false,
            percent: int(s, kIOPSCurrentCapacityKey) ?? int(r, "CurrentCapacity") ?? 0,
            watts: watts, minutesToEmpty: toEmpty, minutesToFull: toFull,
            cycleCount: int(r, "CycleCount"), designCycles: int(s, "DesignCycleCount") ?? int(r, "DesignCycleCount9C"),
            maxCapacity: int(r, "AppleRawMaxCapacity") ?? int(r, "NominalChargeCapacity")
                ?? data.flatMap { int($0, "AppleRawMaxCapacity") ?? int($0, "FullChargeCapacity") ?? int($0, "NominalChargeCapacity") },
            designCapacity: int(r, "DesignCapacity") ?? data.flatMap { int($0, "DesignCapacity") },
            condition: condition, temperature: temp, adapterWatts: adapter,
            powerIn: powerIn, batteryWatts: batteryWatts, lowPowerMode: lowPowerMode,
            voltage: int(r, "Voltage").map { Double($0) / 1000 })
        status.settling = settling
        return status
    }

    static func powerSource() -> [String: Any]? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as NSArray as [AnyObject]
        for ps in list {
            if let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
               d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType {
                return d
            }
        }
        return nil
    }

    static func smartBattery() -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return props?.takeRetainedValue() as? [String: Any]
    }
}

/// A process holding the Mac awake: a power assertion that stops idle sleep or display sleep.
public struct SleepBlocker: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case system, display

        public var meaning: String {
            switch self {
            case .system: return "Keeps the Mac awake"
            case .display: return "Keeps the screen on"
            }
        }
    }

    public let pid: Int32
    public let name: String
    public let kind: Kind
    /// The assertion's own name, e.g. "caffeinate command-line tool" or a video player's reason.
    public let reason: String
    public let since: Date?
    /// caffeinate says who it works for: "on behalf of 'claude' (pid 61739)".
    public let onBehalfOf: String?
    public let onBehalfOfPID: Int32?
    /// Releases itself after this many seconds, if set.
    public let timeout: Int?
    public var id: String { "\(pid)-\(kind.rawValue)-\(reason)" }

    public init(pid: Int32, name: String, kind: Kind, reason: String, since: Date?, onBehalfOf: String? = nil,
                onBehalfOfPID: Int32? = nil, timeout: Int? = nil) {
        self.pid = pid
        self.name = name
        self.kind = kind
        self.reason = reason
        self.since = since
        self.onBehalfOf = onBehalfOf
        self.onBehalfOfPID = onBehalfOfPID
        self.timeout = timeout
    }
}

public enum SleepBlockers {
    public static func read() -> [SleepBlocker] {
        var dict: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&dict) == kIOReturnSuccess,
              let d = dict?.takeRetainedValue() as? [AnyHashable: Any] else { return [] }
        var byPID: [Int32: [[String: Any]]] = [:]
        for (k, v) in d {
            guard let pid = (k as? NSNumber)?.int32Value ?? Int32("\(k)"), let list = v as? [[String: Any]] else { continue }
            byPID[pid] = list
        }
        return parse(byPID)
    }

    /// Only assertions that stop sleep. macOS's own short-lived ones (UserIsActive from
    /// powerd, background tasks) are left out: they are not something to act on.
    public static func parse(_ byPID: [Int32: [[String: Any]]]) -> [SleepBlocker] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        var out: [SleepBlocker] = []
        for (pid, list) in byPID {
            for a in list {
                let type = (a["AssertionTrueType"] as? String) ?? (a["AssertType"] as? String) ?? ""
                let kind: SleepBlocker.Kind
                switch type {
                case "PreventUserIdleSystemSleep", "PreventSystemSleep", "NoIdleSleepAssertion": kind = .system
                case "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion": kind = .display
                default: continue
                }
                let name = (a["Process Name"] as? String) ?? "pid \(pid)"
                let details = a["Details"] as? String
                let behalf = details.flatMap(onBehalf)
                let since: Date? = {
                    if let d = a["AssertStartWhen"] as? Date { return d }
                    return (a["AssertStartWhen"] as? String).flatMap { formatter.date(from: $0) }
                }()
                out.append(SleepBlocker(pid: pid, name: name, kind: kind, reason: (a["AssertName"] as? String) ?? type,
                                        since: since, onBehalfOf: behalf?.0, onBehalfOfPID: behalf?.1,
                                        timeout: (a["TimeoutSeconds"] as? NSNumber)?.intValue))
            }
        }
        return out.sorted { ($0.since ?? .distantFuture) < ($1.since ?? .distantFuture) }
    }

    /// "caffeinate asserting on behalf of 'claude' (pid 61739)" gives ("claude", 61739).
    static func onBehalf(_ details: String) -> (String, Int32)? {
        guard let r = details.range(of: "on behalf of '") else { return nil }
        let rest = details[r.upperBound...]
        guard let q = rest.firstIndex(of: "'") else { return nil }
        let name = String(rest[..<q])
        let tail = rest[q...]
        guard let p = tail.range(of: "(pid "), let close = tail[p.upperBound...].firstIndex(of: ")"),
              let pid = Int32(tail[p.upperBound..<close]) else { return nil }
        return (name, pid)
    }
}

/// Activity Monitor's Energy Impact and idle wakeups for every process, from `top`, which
/// can read them for root processes too (it carries the entitlement an app cannot have).
public struct EnergySample: Equatable, Sendable {
    public let pid: Int32
    /// Energy Impact: a relative score, roughly CPU plus the cost of wakeups, GPU and disk.
    public let power: Double
    /// Times per second the process woke the CPU from idle.
    public let wakeups: Double
}

public enum EnergySampler {
    /// Two samples a second apart: `top`'s first sample has no interval to measure over.
    public static func sample() -> [Int32: (power: Double, idleWakeups: Int)] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        task.arguments = ["-l", "2", "-s", "1", "-stats", "pid,power,idlew"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitOffMain()
        return parse(String(decoding: data, as: UTF8.self))
    }

    /// Reads the last table in `top` output: `PID POWER IDLEW` rows. IDLEW is the running
    /// total since the process started, sometimes with a trailing "+".
    /// Above this an Energy Impact is a glitch: a whole Mac flat out scores a few thousand.
    public static let maxImpact = 5000.0

    public static func parse(_ output: String) -> [Int32: (power: Double, idleWakeups: Int)] {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        guard let header = lines.lastIndex(where: { $0.hasPrefix("PID") }) else { return [:] }
        var out: [Int32: (power: Double, idleWakeups: Int)] = [:]
        for line in lines[(header + 1)...] {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 3, let pid = Int32(f[0]),
                  let power = Double(f[1].replacingOccurrences(of: ",", with: ".")), power <= maxImpact else { continue }
            let w = Int(f[2].trimmingCharacters(in: CharacterSet(charactersIn: "+-*"))) ?? 0
            out[pid] = (power, w)
        }
        return out
    }
}

/// Turns successive `top` readings into wakeups per second, per process.
public final class WakeupTracker {
    private var last: [Int32: Int] = [:]
    private var lastTime: Date?

    public init() {}

    public func update(_ readings: [Int32: (power: Double, idleWakeups: Int)], at now: Date) -> [EnergySample] {
        defer {
            last = readings.mapValues(\.idleWakeups)
            lastTime = now
        }
        let span = lastTime.map { now.timeIntervalSince($0) } ?? 0
        return readings.map { pid, r in
            var rate = 0.0
            if span > 0, let before = last[pid], r.idleWakeups >= before {
                rate = Double(r.idleWakeups - before) / span
            }
            return EnergySample(pid: pid, power: r.power, wakeups: rate)
        }
    }
}

/// The Mac's power draw and battery level, minute by minute, for the last 7 to 28 days.
public final class PowerHistory {
    public struct Point: Codable, Equatable, Sendable {
        /// Minute start, seconds since 1970.
        public var t: Int
        public var watts: Double
        public var onBattery: Bool
        public var percent: Int
        /// Samples averaged into `watts`.
        public var n: Int
        /// On the charger but the battery still going down: the charger cannot keep up.
        /// nil in readings from before this was recorded.
        public var draining: Bool?
        /// The part of `watts` the battery gave: all of it on battery, the shortfall when the
        /// charger cannot keep up, 0 otherwise. nil in readings from before this was recorded.
        public var battery: Double?

        public init(t: Int, watts: Double, onBattery: Bool, percent: Int, n: Int, draining: Bool? = nil, battery: Double? = nil) {
            self.t = t; self.watts = watts; self.onBattery = onBattery; self.percent = percent; self.n = n; self.draining = draining
            self.battery = battery
        }
    }

    public private(set) var points: [Point] = []
    private let fileURL: URL?
    private let readOnly: Bool
    /// How far back readings go. A shorter setting drops the oldest at the next new minute.
    public var retain: TimeInterval
    private var lastSave: Date?

    public init(fileURL: URL?, retain: TimeInterval = 7 * 86_400, readOnly: Bool = false) {
        self.fileURL = fileURL
        self.retain = retain
        self.readOnly = readOnly
        if let url = fileURL, let data = try? Data(contentsOf: url),
           let p = try? JSONDecoder().decode([Point].self, from: data) {
            points = p
        }
    }

    public func record(_ s: BatteryStatus, at now: Date) {
        guard let w = s.watts else { return }
        let fromBattery = s.onBattery ? w : min(w, s.netDraw ?? 0)
        let minute = Int(now.timeIntervalSince1970) / 60 * 60
        if var last = points.last, last.t == minute {
            last.battery = ((last.battery ?? 0) * Double(last.n) + fromBattery) / Double(last.n + 1)
            last.watts = (last.watts * Double(last.n) + w) / Double(last.n + 1)
            last.n += 1
            last.onBattery = s.onBattery
            last.percent = s.percent
            if s.losingOnPower { last.draining = true }
            points[points.count - 1] = last
        } else {
            points.append(Point(t: minute, watts: w, onBattery: s.onBattery, percent: s.percent, n: 1, draining: s.losingOnPower ? true : nil,
                                battery: fromBattery))
            let cutoff = minute - Int(retain)
            if let i = points.firstIndex(where: { $0.t >= cutoff }), i > 0 { points.removeFirst(i) }
            if lastFolded != minute / 3600 {
                fold(before: minute - Int(HistoryRetention.minuteDetail), every: 600)
                lastFolded = minute / 3600
            }
        }
        // Every 15 minutes, and at quit (Model.saveAll).
        if lastSave.map({ now.timeIntervalSince($0) >= 900 }) ?? true {
            save(wait: false)
            lastSave = now
        }
    }

    private var lastFolded: Int?

    /// Older than `before`, one point per `every` seconds: the average watts, the last charge
    /// and plug state, draining if any minute was.
    public func fold(before: Int, every: Int = 600) {
        guard let first = points.first, first.t < before else { return }
        var out: [Point] = []
        out.reserveCapacity(points.count)
        for p in points {
            guard p.t < before, var last = out.last, last.t / every == p.t / every, last.t < before else {
                var q = p
                if p.t < before { q.t = p.t / every * every }
                out.append(q)
                continue
            }
            let a = Double(last.n), b = Double(p.n)
            if let x = last.battery, let y = p.battery { last.battery = (x * a + y * b) / (a + b) } else { last.battery = nil }
            last.watts = (last.watts * a + p.watts * b) / (a + b)
            last.n += p.n
            last.onBattery = p.onBattery
            last.percent = p.percent
            if p.draining == true { last.draining = true }
            out[out.count - 1] = last
        }
        points = out
    }

    /// One chart bar: the average draw over `bucket` seconds and the part of it the battery gave.
    public struct Bar: Equatable, Sendable {
        public let start: Int
        public let watts: Double
        public let fromBattery: Double
        /// Mostly on battery, rather than plugged in.
        public let onBattery: Bool
        /// The battery share was worked out from the charge going down, not measured.
        public let estimated: Bool
        public var fromCharger: Double { max(0, watts - fromBattery) }
    }

    /// Bars for the chart. Readings from before the battery share was recorded get it from
    /// how far the charge fell over the bar, given `capacityWh` (the battery's full energy):
    /// on the charger that is the only clue, since the old readings say only "draining".
    public static func bars(_ points: [Point], bucket: Int, capacityWh: Double?) -> [Bar] {
        let groups = Dictionary(grouping: points) { $0.t / bucket * bucket }
        var out: [Bar] = []
        var lastPercent: Int?
        for start in groups.keys.sorted() {
            let p = groups[start]!.sorted { $0.t < $1.t }
            let n = Double(p.reduce(0) { $0 + max($1.n, 1) })
            let watts = p.reduce(0.0) { $0 + $1.watts * Double(max($1.n, 1)) } / n
            let onBattery = p.filter(\.onBattery).count * 2 > p.count
            var battery = 0.0, estimated = false
            var unknown: [Point] = []
            for q in p {
                if let b = q.battery { battery += b * Double(max(q.n, 1)) }
                else if q.onBattery { battery += q.watts * Double(max(q.n, 1)) }
                else if q.draining == true { unknown.append(q) }
            }
            if !unknown.isEmpty {
                estimated = true
                let share = Double(unknown.reduce(0) { $0 + max($1.n, 1) })
                let avg = unknown.reduce(0.0) { $0 + $1.watts * Double(max($1.n, 1)) } / share
                if let cap = capacityWh, cap > 0 {
                    // The energy the charge fell by, spread over the whole bar.
                    let from = lastPercent ?? p.first!.percent
                    let drop = Double(max(0, from - p.last!.percent))
                    battery += min(avg * share / n, drop / 100 * cap / (Double(bucket) / 3600)) * n
                } else {
                    battery += avg * share
                }
            }
            lastPercent = p.last!.percent
            out.append(Bar(start: start, watts: watts, fromBattery: min(watts, battery / n), onBattery: onBattery, estimated: estimated))
        }
        return out
    }

    public func since(_ date: Date) -> [Point] {
        let t = Int(date.timeIntervalSince1970)
        return points.filter { $0.t >= t }
    }

    /// `wait: false` encodes and writes off the calling thread (the periodic saves).
    public func save(wait: Bool = true) {
        guard !readOnly, let url = fileURL else { return }
        Diagnostics.save(points, to: url, what: url.lastPathComponent, wait: wait)
    }
}

/// When the battery runs out, three ways: macOS's own estimate, the draw right now, and the
/// pace of the last hour. The headline is the last hour's pace when there is one, since the
/// draw swings from second to second and macOS's figure is often hours off after a busy spell.
public struct BatteryETA: Equatable, Sendable {
    public enum Basis: String, Sendable { case recentPace, currentDraw, macOS }
    public let minutes: Int
    public let basis: Basis
    public let macOS: Int?
    public let currentDraw: Int?
    public let recentPace: Int?

    public static func of(_ b: BatteryStatus, lastHour: [PowerHistory.Point]) -> BatteryETA? {
        guard b.onBattery, b.percent > 0 else { return nil }
        let current: Int? = {
            guard let e = b.energyLeft, let w = b.watts, w > 0.5 else { return nil }
            return Int(e / w * 60)
        }()
        // Needs 20 minutes on battery and a real drop, or a quiet spell reads as days.
        let recent: Int? = {
            let s = BatterySummary.from(lastHour)
            guard s.batteryMinutes >= 20, let d = s.drainPerHour, d >= 1 else { return nil }
            return Int(Double(b.percent) / d * 60)
        }()
        let mac = b.minutesToEmpty
        if let r = recent { return BatteryETA(minutes: r, basis: .recentPace, macOS: mac, currentDraw: current, recentPace: r) }
        if let m = mac { return BatteryETA(minutes: m, basis: .macOS, macOS: m, currentDraw: current, recentPace: nil) }
        if let c = current { return BatteryETA(minutes: c, basis: .currentDraw, macOS: nil, currentDraw: c, recentPace: nil) }
        return nil
    }
}

/// Usage on battery over a period: how long, how hard, and how fast the charge went.
public struct BatterySummary: Equatable, Sendable {
    /// Minutes with a reading, and of those, on battery.
    public let minutes: Int
    public let batteryMinutes: Int
    public let averageWatts: Double?
    public let averageBatteryWatts: Double?
    public let peakWatts: Double?
    /// Percent of charge used per hour on battery, from the level readings.
    public let drainPerHour: Double?

    public static func from(_ points: [PowerHistory.Point]) -> BatterySummary {
        let battery = points.filter(\.onBattery)
        func avg(_ p: [PowerHistory.Point]) -> Double? {
            p.isEmpty ? nil : p.reduce(0) { $0 + $1.watts } / Double(p.count)
        }
        // Drain: sum the drops between consecutive battery minutes; ignore charging gaps.
        var used = 0, span = 0
        for (a, b) in zip(battery, battery.dropFirst()) where b.t - a.t <= 300 {
            used += max(a.percent - b.percent, 0)
            span += b.t - a.t
        }
        return BatterySummary(minutes: points.count, batteryMinutes: battery.count,
                              averageWatts: avg(points), averageBatteryWatts: avg(battery),
                              peakWatts: points.map(\.watts).max(),
                              drainPerHour: span >= 600 ? Double(used) / Double(span) * 3600 : nil)
    }
}

/// The time chips' figures, from the last hour rather than one reading. A single reading swings
/// with every burst of work: a busy minute reads "If unplugged: 3 hrs", a quiet one "> 24 hrs",
/// and a dip on the charger flips it to "running out". Worked out again every 10 minutes, or at
/// once when the charger goes in or out.
public struct PowerOutlook: Equatable, Sendable {
    public static let refresh: TimeInterval = 600
    public let at: Date
    public let onBattery: Bool
    /// The whole Mac's average draw over the hour, in watts.
    public let averageWatts: Double?
    /// How long the charge would last unplugged, at the hour's average draw.
    public let minutesIfUnplugged: Int?
    /// Plugged in, yet the charge went down over the hour: minutes until empty at that pace.
    /// nil when it held or rose, with under 20 minutes on the charger, or past a day.
    public let minutesLeftOnPower: Int?

    public static func of(_ b: BatteryStatus, lastHour: [PowerHistory.Point], at now: Date) -> PowerOutlook {
        let avg = lastHour.isEmpty ? b.watts : lastHour.reduce(0) { $0 + $1.watts } / Double(lastHour.count)
        let unplugged: Int? = {
            guard let e = b.energyLeft, let w = avg, w > 0.5 else { return nil }
            return Int(e / w * 60)
        }()
        // The net change across the minutes on the charger, skipping gaps (asleep, unplugged).
        var net = 0, span = 0
        let plugged = lastHour.filter { !$0.onBattery }
        for (x, y) in zip(plugged, plugged.dropFirst()) where y.t - x.t <= 300 {
            net += y.percent - x.percent
            span += y.t - x.t
        }
        let onPower: Int? = {
            guard !b.onBattery, span >= 1200, net < 0, b.percent > 0 else { return nil }
            let perHour: Double = Double(-net) / Double(span) * 3600
            let m = Int(Double(b.percent) / perHour * 60)
            return m <= 24 * 60 ? m : nil
        }()
        return PowerOutlook(at: now, onBattery: b.onBattery, averageWatts: avg,
                            minutesIfUnplugged: unplugged, minutesLeftOnPower: onPower)
    }

    /// Due again: 10 minutes old, or the charger went in or out since.
    public func stale(_ b: BatteryStatus, at now: Date) -> Bool {
        b.onBattery != onBattery || now.timeIntervalSince(at) >= Self.refresh
    }
}

/// Warns once at 20 minutes of battery left and once more at 5. Starts over once the battery
/// is no longer going down, so the next run on battery warns again.
public struct LowBatteryWarning: Sendable {
    public static let levels = [20, 5]
    public private(set) var warned: Set<Int> = []

    public init() {}

    /// The level to warn at now, if any. A missing estimate changes nothing: macOS drops its
    /// figure for a while after the load changes.
    public mutating func update(minutesLeft: Int?, draining: Bool) -> Int? {
        guard draining else { warned = []; return nil }
        guard let m = minutesLeft, let level = Self.levels.filter({ m <= $0 && !warned.contains($0) }).min() else { return nil }
        // Dropping straight to 4 minutes gives the 5 minute warning only, not both.
        warned.formUnion(Self.levels.filter { $0 >= level })
        return level
    }
}
