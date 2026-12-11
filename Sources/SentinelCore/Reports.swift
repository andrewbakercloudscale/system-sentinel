import Foundation

/// One app's energy use: Activity Monitor's Energy Impact and idle wakeups, summed over its
/// processes.
public struct EnergyRow: Equatable, Sendable, Identifiable {
    public let key: String
    public let name: String
    /// Energy Impact now (roughly: 100 is one busy core, plus the cost of wakeups and GPU).
    public let power: Double
    /// Idle wakeups per second.
    public let wakeups: Double
    public let pids: [Int32]
    public var id: String { key }

    public init(key: String, name: String, power: Double, wakeups: Double, pids: [Int32]) {
        self.key = key
        self.name = name
        self.power = power
        self.wakeups = wakeups
        self.pids = pids
    }

    /// Folds per-process readings into one row per app, heaviest first.
    public static func group(_ samples: [EnergySample], processes: [ProcessSample],
                             key: (String) -> String, name: (String) -> String) -> [EnergyRow] {
        let paths = Dictionary(processes.map { ($0.pid, $0.path) }, uniquingKeysWith: { a, _ in a })
        var rows: [String: (power: Double, wakeups: Double, pids: [Int32])] = [:]
        for s in samples {
            guard let path = paths[s.pid] else { continue }
            let k = key(path)
            var r = rows[k] ?? (0, 0, [])
            r.power += s.power
            r.wakeups += s.wakeups
            r.pids.append(s.pid)
            rows[k] = r
        }
        return rows.map { EnergyRow(key: $0.key, name: name($0.key), power: $0.value.power, wakeups: $0.value.wakeups, pids: $0.value.pids.sorted()) }
            .filter { $0.power > 0 || $0.wakeups > 0 }
            .sorted { $0.power > $1.power }
    }
}

public enum BatteryMath {
    /// What the screen, memory and idle chip draw anyway: not attributable to any app.
    public static let baseline = 2.5

    /// An app's estimated share of the draw: its part of all Energy Impact, applied to the
    /// draw above the baseline.
    public static func appWatts(share: Double, totalWatts: Double) -> Double {
        max(totalWatts - baseline, 0) * min(max(share, 0), 1)
    }

    /// Extra minutes on battery if `appWatts` were not being drawn.
    public static func minutesGained(energyLeft: Double, watts: Double, appWatts: Double) -> Double {
        guard watts > 0, watts - appWatts > 0.5 else { return 0 }
        return (energyLeft / (watts - appWatts) - energyLeft / watts) * 60
    }

    /// Minutes of battery an app costs per hour of use: the share of an hour's charge it takes.
    public static func minutesPerHour(appWatts: Double, watts: Double) -> Double {
        guard watts > 0 else { return 0 }
        return appWatts / watts * 60
    }

    /// Watt-hours drawn above the baseline over per-minute points: the energy apps can be
    /// blamed for, to split by each app's share of Energy Impact.
    public static func appEnergy(_ points: [PowerHistory.Point]) -> Double {
        points.reduce(0) { $0 + max($1.watts - baseline, 0) / 60 }
    }
}

extension DailyUsage {
    /// The usual machine total, in percent of one core: the mean over hours with at least
    /// ten minutes sampled, leaving out the current and previous hour so "now" is compared
    /// with the past rather than with itself.
    public func typicalTotal(at now: Date, hours: Int = 24 * 7) -> Double? {
        let totals = totalHourly(at: now, hours: hours).dropLast(2)
        let cov = coverageHourly(at: now, hours: hours).dropLast(2)
        let used = zip(totals, cov).filter { $0.1 >= 600 }.map(\.0)
        return used.count >= 6 ? used.reduce(0, +) / Double(used.count) : nil
    }
}

extension Insights {
    /// Battery, energy and sleep observations, added to the CPU ones.
    static func power(_ i: InsightInput, at now: Date) -> [Insight] {
        var out: [Insight] = []
        let byPID = Dictionary(i.samples.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        func rel(_ pids: [Int32], about: String? = nil) -> [Insight.Related] {
            pids.compactMap { byPID[$0] }.sorted { $0.cpu > $1.cpu }.prefix(4)
                .map { Insight.Related(sample: $0, about: about ?? ProcessGuide.note(for: $0.name)?.headline, parent: i.parents[$0.pid]) }
        }
        let totalPower = i.energy.reduce(0) { $0 + $1.power }

        if let b = i.battery, b.present {
            // What the heaviest app costs on battery, in minutes.
            if b.onBattery, let w = b.watts, totalPower > 0, let top = i.energy.first, top.power / totalPower >= 0.2 {
                let appW = BatteryMath.appWatts(share: top.power / totalPower, totalWatts: w)
                let perHour = BatteryMath.minutesPerHour(appWatts: appW, watts: w)
                if appW >= 1, perHour >= 5 {
                    var x = Insight(id: "drain-\(top.key)", tone: perHour >= 20 ? .warning : .info, symbol: "battery.25percent",
                                    title: "\(top.name) costs about \(Int(perHour)) minutes of battery an hour",
                                    detail: String(format: "It is %.0f%% of all energy use right now, roughly %.1f W of the Mac's %.1f W.", top.power / totalPower * 100, appW, w))
                    if let e = b.energyLeft {
                        let gain = BatteryMath.minutesGained(energyLeft: e, watts: w, appWatts: appW)
                        if gain >= 10 { x.why = "At this rate, quitting it would add about \(Insights.duration(gain * 60)) to what is left. Estimated from its share of Energy Impact, after setting aside about \(String(format: "%.1f", BatteryMath.baseline)) W the screen and idle chip draw anyway." }
                    }
                    x.related = rel(top.pids)
                    x.fixes = quitFix(top.pids, top.name, byPID)
                    x.steps = ["Quit it, or close the windows or tabs you are not using.",
                               "Check its own settings for background refresh, animations or sync you can turn off.",
                               "The Battery tab ranks every app by energy."]
                    out.append(x)
                }
            }
            // Low Power Mode.
            if b.onBattery, !b.lowPowerMode, b.percent <= 30 {
                var x = Insight(id: "lpm", tone: b.percent <= 15 ? .warning : .info, symbol: "leaf",
                                title: "\(b.percent)% left: Low Power Mode would stretch it",
                                detail: "It lowers the chip's clock and pauses background work, usually adding 10 to 30% more time.")
                x.steps = ["System Settings > Battery > Low Power Mode: Only on Battery.", "Lower screen brightness: the display is often the biggest single draw."]
                x.fixes = [.lowPowerMode, .openSettings(.battery)]
                out.append(x)
            }
            // macOS background jobs that are better left for when the Mac is plugged in.
            let deferrable: [String: String] = ["backupd": "Time Machine", "mds_stores": "Spotlight", "mdworker_shared": "Spotlight",
                                                "mediaanalysisd": "Photos analysis", "photoanalysisd": "Photos analysis",
                                                "softwareupdated": "Software Update", "bird": "iCloud Drive", "cloudd": "iCloud"]
            if b.onBattery {
                let busy = i.samples.filter { deferrable[$0.name] != nil && $0.cpu >= 20 }
                if !busy.isEmpty {
                    let names = Array(Set(busy.compactMap { deferrable[$0.name] })).sorted()
                    var x = Insight(id: "bg-battery", tone: .info, symbol: "battery.100percent.bolt",
                                    title: "\(names.joined(separator: " and ")) running on battery",
                                    detail: "Background work that finishes sooner, and costs nothing, when the Mac is plugged in.")
                    x.related = rel(busy.map(\.pid))
                    x.steps = ["Plug in and leave it: these finish on their own.",
                               "Time Machine: System Settings > General > Time Machine > Options > Back up on battery power, off."]
                    if names.contains("Time Machine") { x.fixes = [.openSettings(.timeMachine)] }
                    out.append(x)
                }
            }
            // Health.
            if let c = b.condition, c != "Normal" {
                var x = Insight(id: "health", tone: .warning, symbol: "battery.0percent",
                                title: "macOS says: \(c)",
                                detail: "The battery \(b.health.map { "holds \(Int($0))% of its original charge" } ?? "is wearing")\(b.cycleCount.map { " after \($0) cycles" } ?? "").")
                x.why = "macOS shows Check Battery or Service Recommended when the battery holds noticeably less than new or reports a fault. It is safe to keep using; expect shorter runtime."
                x.steps = ["System Settings > Battery > Battery Health (the i button) for Apple's view.",
                           "Keep Optimised Battery Charging on so it sits at 80% when plugged in for long.",
                           "Apple replaces batteries under 80% within warranty or AppleCare."]
                if let p = i.healthProjection { x.steps.append("At the current rate of wear it reaches 80% around \(p.formatted(.dateTime.month(.wide).year())).") }
                x.fixes = [.openSettings(.battery)]
                out.append(x)
            } else if let h = b.health, h < 80 {
                out.append(Insight(id: "health", tone: .info, symbol: "battery.50percent",
                                   title: "Battery holds \(Int(h))% of its original charge",
                                   detail: "Below 80% Apple considers it consumed. Runtime is shorter than new."))
            }
        }

        // Sleep blockers held for over an hour.
        let long = i.blockers.filter { b in b.since.map { now.timeIntervalSince($0) >= 3600 } ?? false }
        if !long.isEmpty {
            let who = Array(Set(long.map { $0.onBehalfOf ?? $0.name })).sorted()
            let longest = long.compactMap(\.since).min().map { now.timeIntervalSince($0) } ?? 0
            var x = Insight(id: "blockers", tone: .warning, symbol: "moon.zzz.fill",
                            title: "\(long.count) \(long.count == 1 ? "thing is" : "things are") keeping your Mac awake",
                            detail: "\(who.joined(separator: ", ")) \(who.count == 1 ? "stops" : "stop") it sleeping, the longest for \(Insights.duration(longest)). An awake Mac drains its battery in hours instead of days.")
            x.why = "Apps ask macOS not to sleep while they work (a download, a call, a build). caffeinate does the same for command-line tools, and the request lasts until the tool exits: a forgotten terminal or an agent session left open keeps the Mac awake indefinitely, lid open, screen off."
            // The blockers themselves, so Kill is one click: killing caffeinate frees the Mac.
            x.related = long.prefix(6).compactMap { b in
                byPID[b.pid].map { s in
                    let held = b.since.map { Insights.duration(now.timeIntervalSince($0)) } ?? ""
                    return Insight.Related(sample: s, about: "\(b.kind.meaning)\(b.onBehalfOf.map { " for \($0)" } ?? "") for \(held)",
                                           parent: b.onBehalfOfPID.map { p in byPID[p].map { "\($0.displayName) (pid \(p))" } ?? "pid \(p)" } ?? i.parents[s.pid])
                }
            }
            x.steps = ["Finish or close the sessions named above if you are not using them.",
                       "Kill a caffeinate process to let the Mac sleep; the tool it served keeps running.",
                       "The Energy tab lists every sleep blocker and how long it has been held."]
            let caffeinate = long.filter { $0.name == "caffeinate" }.map(\.pid)
            if !caffeinate.isEmpty {
                x.fixes = [.kill(pids: caffeinate, label: caffeinate.count == 1 ? "Let the Mac sleep (stop caffeinate)" : "Let the Mac sleep (stop \(caffeinate.count) caffeinate)")]
            }
            out.append(x)
        }

        // Idle wakeups.
        if let w = i.energy.filter({ $0.wakeups >= 150 }).max(by: { $0.wakeups < $1.wakeups }) {
            var x = Insight(id: "wakeups-\(w.key)", tone: w.wakeups >= 500 ? .warning : .info, symbol: "alarm.fill",
                            title: "\(w.name) wakes the CPU \(Int(w.wakeups)) times a second",
                            detail: "Each wakeup stops the chip resting. Hundreds a second cost battery even at low CPU.")
            x.why = "Idle wakeups are timers firing: polling, animations, busy loops waiting for something. Activity Monitor's Energy tab counts them too. Under about 50 a second is normal for an active app."
            x.related = rel(w.pids)
            x.steps = ["Quit it when you are not using it.", "Look for animated content, live dashboards or polling plug-ins inside it.", "Update it: excessive wakeups are a common bug that vendors fix."]
            x.fixes = quitFix(w.pids, w.name, byPID)
            out.append(x)
        }

        // Compared with the usual.
        if let usual = i.typicalTotal, usual > 0, i.recordedMinutes >= 30, i.total60m >= 50, i.total60m >= 2 * usual {
            out.append(Insight(id: "vsusual", tone: .info, symbol: "chart.bar.doc.horizontal",
                               title: "The Mac is \(Fmt0.times(i.total60m / usual)) busier than usual this hour",
                               detail: "It has averaged \(fmtCores(i.total60m, cores: i.cores)) this hour. This week it normally averaged \(fmtCores(usual, cores: i.cores))."))
        }
        out += more(i, at: now, rel: rel, byPID: byPID)
        return out
    }

    static func quitFix(_ pids: [Int32], _ name: String, _ byPID: [Int32: ProcessSample]) -> [FixAction] {
        let mine = pids.compactMap { byPID[$0] }.filter { $0.pid != getpid() && Safety.canKillManually($0) }
        return mine.isEmpty ? [] : [.quit(pids: mine.map(\.pid), name: name)]
    }

    /// Memory, sleep, charging and apps above their usual.
    static func more(_ i: InsightInput, at now: Date, rel: ([Int32], String?) -> [Insight.Related],
                     byPID: [Int32: ProcessSample]) -> [Insight] {
        var out: [Insight] = []
        if let m = i.memory, m.pressure >= .warning {
            let heavy = i.samples.sorted { $0.rssKB > $1.rssKB }.prefix(4)
            var x = Insight(id: "memory", tone: m.pressure == .critical ? .critical : .warning, symbol: "memorychip.fill",
                            title: "Memory is \(m.pressure == .critical ? "critically short" : "tight"): \(ReportDocument.bytes(m.swapUsed)) in swap",
                            detail: "\(ReportDocument.bytes(m.used)) of \(ReportDocument.bytes(m.total)) in use. macOS is compressing memory and writing it to disk, which makes everything slower.")
            x.why = "When apps need more memory than the Mac has, macOS first compresses what is idle, then moves it to the swap file on disk. Swapping costs CPU and disk time and feels like a slow Mac, even when CPU figures look modest. The fix is to close what holds the most memory."
            x.related = heavy.map {
                var r = Insight.Related(sample: $0, about: ProcessGuide.note(for: $0.name)?.headline, parent: i.parents[$0.pid])
                r.memoryBytes = UInt64($0.rssKB) * 1024
                return r
            }
            x.steps = ["Quit the apps at the top of this list that you are not using.", "Close browser tabs: each one holds its own memory.", "Restarting clears swap that has built up over days."]
            if let top = heavy.first(where: { $0.pid != getpid() && Safety.canKillManually($0) }) {
                let name = AppIdentity.bundlePath(of: top.path) != nil ? AppIdentity.appName(of: top.path) : top.displayName
                x.fixes = [.quit(pids: [top.pid], name: name)]
            }
            out.append(x)
        }
        if let r = i.sleep, r.sleeps > 0 {
            if let l = r.lossPerHour, l >= 1.5 {
                var x = Insight(id: "sleepdrain", tone: .warning, symbol: "moon.stars.fill",
                                title: String(format: "Lost %.1f%% an hour while asleep", l),
                                detail: "\(r.chargeLost)% over \(Insights.duration(r.batteryAsleep)) asleep on battery, with \(r.darkWakes) dark wakes. A sleeping MacBook should lose about 1% an hour or less.")
                x.why = "Dark wakes are the Mac waking with the screen off to check mail, sync, run maintenance or answer the network. Each one costs a little; dozens a night add up."
                x.steps = ["System Settings > Battery > Options: turn off Wake for network access.",
                           "Quit apps that sync constantly before closing the lid.",
                           "Check Keeping your Mac awake on the Energy tab: something there may be stopping deep sleep."]
                x.fixes = [.openSettings(.battery)]
                out.append(x)
            } else if r.darkWakes >= 40 {
                let top = r.wakeCauses.first.map { " Mostly: \($0.cause)." } ?? ""
                var x = Insight(id: "darkwakes", tone: .info, symbol: "moon.stars.fill",
                                title: "Woke \(r.darkWakes) times while asleep",
                                detail: "Over the last 24 hours, with the screen off.\(top)")
                x.steps = ["System Settings > Battery > Options: turn off Wake for network access if you do not need it."]
                x.fixes = [.openSettings(.battery)]
                out.append(x)
            }
        }
        if let c = i.charge, c.sitsAtFull {
            var x = Insight(id: "charge", tone: .info, symbol: "battery.100percent.bolt",
                            title: "Plugged in at 100% for \(Int(c.fullShare * 100))% of the time",
                            detail: "Sitting full on the charger is what wears a battery fastest.")
            x.steps = ["System Settings > Battery > Charging: set a charge limit of 80% if your macOS offers one.",
                       "Otherwise keep Optimised Battery Charging on: it learns your routine and holds at 80%.",
                       "Unplug now and then and use the battery: it does not need to stay full."]
            x.fixes = [.openSettings(.battery)]
            out.append(x)
        }
        for u in i.unusual.prefix(2) {
            var x = Insight(id: "unusual-\(u.key)", tone: .warning, symbol: "exclamationmark.arrow.triangle.2.circlepath",
                            title: u.usual < 1 ? "\(u.name) is busy, and it is normally idle" : "\(u.name) is working \(Fmt0.times(u.ratio)) harder than usual",
                            detail: "It used \(Insights.fmtCores(u.now, cores: i.cores)) over the last 15 minutes. This week it normally used \(u.usual < 1 ? "almost nothing" : CPUScale.text(u.usual, cores: i.cores)).")
            x.why = "Compared with this app's own history rather than a fixed limit, so a normally light app working hard stands out even below the alert threshold. Often a stuck page, a sync loop or an update."
            x.related = rel(u.pids, nil)
            x.steps = ["Check what it is doing: a big sync, an export, a stuck window.", "Quit and reopen it if it should be idle."]
            x.fixes = quitFix(u.pids, u.name, byPID)
            out.append(x)
        }
        out += gpu(i, rel: rel, byPID: byPID)
        return out
    }
}

enum Fmt0 {
    static func pct(_ v: Double) -> String { v >= 10 ? "\(Int(v))%" : String(format: "%.1f%%", v) }
    /// "6 times", "2.5 times": whole numbers once the gap is big enough not to need a decimal.
    static func times(_ r: Double) -> String { r >= 3 ? "\(Int(r.rounded())) times" : String(format: "%.1f times", r) }
}

/// The day so far in a few sentences, for the Battery tab and the daily notification.
public enum DaySummary {
    public static func lines(daily: [DailyUsage.Summary], sampled: TimeInterval, totalHourly: [Double], hourStarts: [Date],
                             power: BatterySummary?, blockers: [SleepBlocker], cores: Double, at now: Date) -> [String] {
        var out: [String] = []
        let total = daily.reduce(0) { $0 + $1.coreSeconds }
        if sampled >= 600, total > 0 {
            out.append("Watched for \(Insights.duration(sampled)); your Mac averaged \(Insights.fmtCores(total / sampled * 100, cores: cores)) busy (\(Int(cores)) cores).")
            let top = daily.prefix(3).map { "\($0.name) \(Int($0.coreSeconds / total * 100))%" }
            out.append("Most CPU time: \(top.joined(separator: ", ")).")
        }
        if let (i, peak) = totalHourly.enumerated().max(by: { $0.element < $1.element }), peak > 0, hourStarts.indices.contains(i) {
            let day = Calendar.current.isDate(hourStarts[i], inSameDayAs: now) ? "" : "yesterday "
            out.append("Busiest hour: \(day)\(hourStarts[i].formatted(date: .omitted, time: .shortened)) at \(Insights.fmtCores(peak, cores: cores)).")
        }
        if let p = power, p.minutes >= 10 {
            if p.batteryMinutes >= 10 {
                var s = "On battery for \(Insights.duration(Double(p.batteryMinutes) * 60))"
                if let w = p.averageBatteryWatts { s += String(format: ", drawing %.1f W on average", w) }
                if let d = p.drainPerHour { s += String(format: ", using %.0f%% an hour", d) }
                out.append(s + ".")
            } else if let w = p.averageWatts {
                out.append(String(format: "Plugged in all day, drawing %.1f W on average", w) + (p.peakWatts.map { String(format: ", peak %.0f W.", $0) } ?? "."))
            }
        }
        let awake = blockers.filter { b in b.since.map { now.timeIntervalSince($0) >= 3600 } ?? false }
        if !awake.isEmpty {
            out.append("\(awake.count) sleep \(awake.count == 1 ? "blocker has" : "blockers have") kept the Mac awake for over an hour.")
        }
        return out
    }
}

/// The last 7 days: who used the CPU, the busiest day, battery and actions taken.
public struct WeeklyReport: Equatable, Sendable {
    public struct App: Equatable, Sendable {
        public let name: String
        /// Core-hours: one core flat out for an hour is 1.
        public let coreHours: Double
        public let share: Double
    }

    public let apps: [App]
    public let coreHours: Double
    public let hoursWatched: Double
    public let busiestDay: Date?
    public let busiestDayCoreHours: Double
    public let batteryHours: Double
    public let averageWatts: Double?
    public let flagged: Int
    public let killed: Int

    public static func build(usage: DailyUsage, power: [PowerHistory.Point], events: [HistoryEntry],
                             group: ((String) -> String)? = nil, name: ((String) -> String)? = nil,
                             at now: Date, calendar: Calendar = .current) -> WeeklyReport {
        let hours = 24 * 7
        let summaries = usage.summaries(at: now, hours: hours, group: group, name: name)
        let total = summaries.reduce(0) { $0 + $1.coreSeconds }
        let apps = summaries.prefix(5).map { App(name: $0.name, coreHours: $0.coreSeconds / 3600, share: total > 0 ? $0.coreSeconds / total * 100 : 0) }
        var perDay: [Date: Double] = [:]
        let starts = DailyUsage.hourStarts(at: now, hours: hours)
        for (h, (pct, cov)) in zip(starts, zip(usage.totalHourly(at: now, hours: hours), usage.coverageHourly(at: now, hours: hours))) {
            perDay[calendar.startOfDay(for: Date(timeIntervalSince1970: Double(h))), default: 0] += pct / 100 * cov / 3600
        }
        let busiest = perDay.filter { $0.value > 0 }.max { $0.value < $1.value }
        let weekAgo = now.addingTimeInterval(-7 * 86_400)
        let recent = events.filter { $0.date > weekAgo }
        let pts = power.filter { Double($0.t) > weekAgo.timeIntervalSince1970 }
        return WeeklyReport(
            apps: apps, coreHours: total / 3600, hoursWatched: usage.sampled(at: now, hours: hours) / 3600,
            busiestDay: busiest?.key, busiestDayCoreHours: busiest?.value ?? 0,
            batteryHours: Double(pts.filter(\.onBattery).count) / 60,
            averageWatts: pts.isEmpty ? nil : pts.reduce(0) { $0 + $1.watts } / Double(pts.count),
            flagged: recent.filter { $0.kind == .flagged }.count,
            killed: recent.filter { [.killed, .autoKilled].contains($0.kind) }.count)
    }

    /// For the weekly notification.
    public var text: String {
        var parts: [String] = []
        if let top = apps.first { parts.append(String(format: "%@ used the most CPU (%.0f%%).", top.name, top.share)) }
        parts.append(String(format: "%.1f core-hours over %.0f hours watched.", coreHours, hoursWatched))
        if batteryHours >= 0.5 { parts.append(String(format: "%.1f h on battery", batteryHours) + (averageWatts.map { String(format: ", %.1f W average.", $0) } ?? ".")) }
        if flagged + killed > 0 { parts.append("\(flagged) flagged, \(killed) killed.") }
        return parts.joined(separator: " ")
    }
}

/// Red, amber or green for the menu bar icon, from the last minute's machine load.
public enum LoadRAG: String, Sendable {
    case green, amber, red

    /// `load` is 100 for every core busy. Something flagged is always red.
    public static func of(load: Double, flagged: Bool) -> LoadRAG {
        if flagged || load >= 70 { return .red }
        return load >= 40 ? .amber : .green
    }
}

/// The menu bar colour from every material risk, not just CPU: the worst one wins, and each
/// one that is not green says why.
public struct HealthRAG: Equatable, Sendable {
    public struct Reason: Equatable, Sendable {
        public let rag: LoadRAG
        public let symbol: String
        public let text: String
    }

    public struct Signals: Sendable {
        /// 100 for every core busy, over the last minute.
        public var load: Double = 0
        public var flagged = 0
        /// `MemoryStatus.Pressure.rawValue`: 0 normal, 1 warning, 2 critical.
        public var pressure = 0
        /// Graphics chip busy, 0 to 100, averaged over the last minute. Nil where unreadable.
        public var gpu: Double?
        public var swapBytes: UInt64 = 0
        /// `DiskSpace.Level.rawValue`.
        public var disk = 0
        public var diskFree: UInt64 = 0
        /// ProcessInfo.ThermalState raw value.
        public var thermal = 0
        public var battery: Double?
        public var onBattery = false
        /// Plugged in, but the battery is still going down (the charger cannot keep up).
        public var losingOnPower = false
        /// Checkup findings marked as problems (FileVault off, repeated panics…).
        public var checkupProblems = 0
        public init() {}
    }

    public let rag: LoadRAG
    public let reasons: [Reason]

    public static func of(_ s: Signals) -> HealthRAG {
        var r: [Reason] = []
        if s.flagged > 0 { r.append(.init(rag: .red, symbol: "exclamationmark.triangle.fill", text: "\(s.flagged) runaway process\(s.flagged == 1 ? "" : "es")")) }
        if s.load >= 70 { r.append(.init(rag: .red, symbol: "cpu", text: "CPU \(Int(s.load))%")) }
        else if s.load >= 40 { r.append(.init(rag: .amber, symbol: "cpu", text: "CPU \(Int(s.load))%")) }
        if let g = s.gpu, g >= 90 { r.append(.init(rag: .red, symbol: "square.stack.3d.up.fill", text: "GPU \(Int(g))%")) }
        else if let g = s.gpu, g >= 60 { r.append(.init(rag: .amber, symbol: "square.stack.3d.up.fill", text: "GPU \(Int(g))%")) }
        if s.pressure >= 2 { r.append(.init(rag: .red, symbol: "memorychip", text: "Memory pressure critical")) }
        else if s.pressure == 1 { r.append(.init(rag: .amber, symbol: "memorychip", text: "Memory under pressure")) }
        // Memory follows macOS's own pressure: Normal is green, however much sits in swap
        // (swap that sits still is harmless; the Memory tab still shows it).
        if s.disk >= 2 { r.append(.init(rag: .red, symbol: "internaldrive", text: "disk almost full, \(ReportDocument.bytes(s.diskFree)) free")) }
        else if s.disk == 1 { r.append(.init(rag: .amber, symbol: "internaldrive", text: "disk low, \(ReportDocument.bytes(s.diskFree)) free")) }
        if s.thermal >= 3 { r.append(.init(rag: .red, symbol: "thermometer.high", text: "Mac is very hot")) }
        else if s.thermal == 2 { r.append(.init(rag: .amber, symbol: "thermometer.medium", text: "Mac is hot")) }
        if let b = s.battery {
            let symbol = b <= 10 ? "battery.0percent" : "battery.25percent"
            if s.onBattery {
                if b <= 10 { r.append(.init(rag: .red, symbol: symbol, text: "battery \(Int(b))%")) }
                else if b <= 20 { r.append(.init(rag: .amber, symbol: symbol, text: "battery \(Int(b))%")) }
            } else if s.losingOnPower {
                // Plugged in and still draining: as bad as being unplugged, worse when low.
                if b <= 20 { r.append(.init(rag: .red, symbol: symbol, text: "battery \(Int(b))%, charger not keeping up")) }
                else { r.append(.init(rag: .amber, symbol: symbol, text: "battery \(Int(b))%, charger not keeping up")) }
            } else if b <= 20 {
                // Charging, but almost empty: not all clear until it has some charge in it.
                r.append(.init(rag: .amber, symbol: symbol, text: "battery \(Int(b))%, charging"))
            }
        }
        if s.checkupProblems > 0 { r.append(.init(rag: .amber, symbol: "stethoscope", text: "\(s.checkupProblems) checkup problem\(s.checkupProblems == 1 ? "" : "s")")) }
        let sorted = r.enumerated().sorted { ($0.element.rag == .red ? 0 : 1, $0.offset) < ($1.element.rag == .red ? 0 : 1, $1.offset) }.map(\.element)
        return HealthRAG(rag: sorted.first?.rag ?? .green, reasons: sorted)
    }
}
