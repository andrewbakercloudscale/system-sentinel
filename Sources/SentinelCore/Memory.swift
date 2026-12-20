import Foundation

/// Memory and swap, minute by minute, for the last 7 to 28 days (`HistoryRetention`), with the
/// apps holding the most.
public final class MemoryHistory {
    public struct App: Codable, Equatable, Sendable {
        /// Grouping key (an app bundle or a program path) and its display name.
        public var key: String
        public var name: String
        public var bytes: UInt64
        /// Of `bytes`, what is not in RAM: compressed, or written out to swap. macOS does not
        /// split the two per app. Optional so older timelines still load.
        public var outOfRAM: UInt64?

        public init(key: String, name: String, bytes: UInt64, outOfRAM: UInt64? = nil) {
            self.key = key
            self.name = name
            self.bytes = bytes
            self.outOfRAM = outOfRAM
        }
    }

    public struct Point: Codable, Equatable, Sendable {
        /// Minute start, seconds since 1970.
        public var t: Int
        /// Bytes used (app, wired and compressed), averaged over the minute.
        public var used: UInt64
        public var compressed: UInt64
        /// Swap in use at the minute's last reading.
        public var swap: UInt64
        /// The worst pressure seen in the minute (`MemoryStatus.Pressure.rawValue`).
        public var pressure: Int
        /// Bytes a second read back from swap and written to it, averaged over the minute.
        public var swapIn: Double
        public var swapOut: Double
        /// The largest apps at the minute's last reading.
        public var apps: [App]
        public var n: Int

        public init(t: Int, used: UInt64, compressed: UInt64, swap: UInt64, pressure: Int,
                    swapIn: Double = 0, swapOut: Double = 0, apps: [App] = [], n: Int = 1) {
            self.t = t
            self.used = used
            self.compressed = compressed
            self.swap = swap
            self.pressure = pressure
            self.swapIn = swapIn
            self.swapOut = swapOut
            self.apps = apps
            self.n = n
        }

        public var date: Date { Date(timeIntervalSince1970: Double(t)) }
    }

    public private(set) var points: [Point] = []
    private let fileURL: URL?
    private let readOnly: Bool
    /// How far back readings go. A shorter setting drops the oldest at the next new minute.
    public var retain: TimeInterval
    private var lastSave: Date?
    private var lastThinned: Int?
    private var lastCounters: (ins: UInt64, outs: UInt64, at: Date)?
    /// Apps kept per minute: enough for the top of the list and for spotting growth.
    public static let appsKept = 5

    public init(fileURL: URL?, retain: TimeInterval = 7 * 86_400, readOnly: Bool = false) {
        self.fileURL = fileURL
        self.retain = retain
        self.readOnly = readOnly
        if let url = fileURL, let data = try? Data(contentsOf: url),
           let p = try? JSONDecoder().decode([Point].self, from: data) {
            points = Self.dropImpossible(p)
        }
    }

    /// Older timelines recorded footprints with no cap (see `MemoryStatus.awayLimit`): an app
    /// larger than everything the Mac had in use plus swap is not a reading to chart or report.
    public static func dropImpossible(_ points: [Point]) -> [Point] {
        points.map { p in
            var q = p
            q.apps = p.apps.filter { $0.bytes <= p.used + p.swap }
            return q
        }
    }

    public func record(_ m: MemoryStatus, apps: [App], at now: Date) {
        // Swap traffic from the running counters; a gap (sleep) or a reset gives no rate.
        var swapIn = 0.0, swapOut = 0.0
        if let l = lastCounters, m.swapIns >= l.ins, m.swapOuts >= l.outs {
            let dt = now.timeIntervalSince(l.at)
            if dt >= 1, dt <= 120 {
                swapIn = Double(m.swapIns - l.ins) / dt
                swapOut = Double(m.swapOuts - l.outs) / dt
            }
        }
        lastCounters = (m.swapIns, m.swapOuts, now)
        let top = Array(apps.sorted { $0.bytes > $1.bytes }.prefix(Self.appsKept))

        let minute = Int(now.timeIntervalSince1970) / 60 * 60
        if var last = points.last, last.t == minute {
            let n = Double(last.n)
            last.used = UInt64((Double(last.used) * n + Double(m.used)) / (n + 1))
            last.compressed = UInt64((Double(last.compressed) * n + Double(m.compressed)) / (n + 1))
            last.swapIn = (last.swapIn * n + swapIn) / (n + 1)
            last.swapOut = (last.swapOut * n + swapOut) / (n + 1)
            last.swap = m.swapUsed
            last.pressure = max(last.pressure, m.pressure.rawValue)
            last.apps = top
            last.n += 1
            points[points.count - 1] = last
        } else {
            points.append(Point(t: minute, used: m.used, compressed: m.compressed, swap: m.swapUsed,
                                pressure: m.pressure.rawValue, swapIn: swapIn, swapOut: swapOut, apps: top))
            let cutoff = minute - Int(retain)
            if let i = points.firstIndex(where: { $0.t >= cutoff }), i > 0 { points.removeFirst(i) }
            if lastThinned != minute / 3600 {
                thin(before: minute - 86_400, every: 600)
                thin(before: minute - Int(HistoryRetention.fullDetail), every: 3600)
                fold(before: minute - Int(HistoryRetention.minuteDetail), every: 600)
                lastThinned = minute / 3600
            }
        }
        // Every 15 minutes, and at quit (Model.saveAll): the file is a few MB.
        if lastSave.map({ now.timeIntervalSince($0) >= 900 }) ?? true {
            save(wait: false)
            lastSave = now
        }
    }

    /// The app list is most of each minute's size. Older than `before`, keeps it on the first
    /// minute of each `every` seconds only: every 10 minutes after a day, every hour after 7
    /// days, so the file is not rewritten at 7 MB. Every minute's totals, swap and pressure stay.
    public func thin(before: Int, every: Int = 3600) {
        var block: Int?
        for i in points.indices {
            guard points[i].t < before else { break }
            guard !points[i].apps.isEmpty else { continue }
            let b = points[i].t / every
            if b == block { points[i].apps = [] } else { block = b }
        }
    }

    /// Older than `before`, one point per `every` seconds: averages of the minutes in it, the
    /// worst pressure, the last swap and app list. Keeps 90 days to a few MB.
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
            let a = Double(last.n), b = Double(p.n), n = a + b
            last.used = UInt64((Double(last.used) * a + Double(p.used) * b) / n)
            last.compressed = UInt64((Double(last.compressed) * a + Double(p.compressed) * b) / n)
            last.swapIn = (last.swapIn * a + p.swapIn * b) / n
            last.swapOut = (last.swapOut * a + p.swapOut * b) / n
            last.swap = p.swap
            last.pressure = max(last.pressure, p.pressure)
            if !p.apps.isEmpty { last.apps = p.apps }
            last.n += p.n
            out[out.count - 1] = last
        }
        points = out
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

/// How long the timelines are kept: 7 days unless Settings says 14 or 28. Only the minute by
/// minute CPU detail stays at 6 hours whatever the setting.
public enum HistoryRetention {
    public static let choices = [7, 14, 28, 90]
    public static let defaultDays = 90
    /// Memory keeps its per-minute app list this long; older minutes keep one an hour.
    public static let fullDetail: TimeInterval = 7 * 86_400
    /// Memory and power keep every minute this long; older readings are folded into 10 minutes.
    public static let minuteDetail: TimeInterval = 28 * 86_400
    /// Hourly by-app stores keep every app for a week; older hours keep the apps that did at
    /// least this share of the hour's work and fold the rest into "Other apps".
    public static let smallShare = 0.005

    public static func days(_ stored: Int) -> Int { choices.contains(stored) ? stored : defaultDays }

    /// Rough disk use, measured on a busy Mac: about 7 MB for the first week (CPU by app 2.3,
    /// memory 1.8, energy 1.3, power 0.7), 2.7 MB a week to 28 days (memory 1.4 and power 0.7
    /// a minute each, small apps folded) and 0.85 MB a week after (10 minute steps). Kept
    /// unfolded, 90 days would be about 75 MB.
    public static func megabytes(days: Int) -> Int {
        let toMonth = Double(min(max(days - 7, 0), 21)) / 7 * 2.7
        let after = Double(max(days - 28, 0)) / 7 * 0.85
        return Int((7 + toMonth + after).rounded())
    }
}

/// What the memory timeline says: swap growth, thrashing, idle swap, time under pressure and
/// apps that keep growing. Pure, so it is tested with made-up timelines.
public enum MemoryAnalysis {
    /// Below this, swap is noise: macOS keeps a little there even on an idle Mac.
    public static let swapNoise: UInt64 = 512 << 20
    /// Reading back from swap this fast, for minutes on end, is what a slow Mac feels like.
    public static let thrashRate: Double = 4 * 1_048_576

    public struct Summary: Equatable, Sendable {
        public var peakSwap: UInt64
        public var peakSwapAt: Date?
        public var peakUsed: UInt64
        /// Minutes under warning and critical pressure.
        public var warningMinutes: Int
        public var criticalMinutes: Int
        /// When the current stretch of swap began; nil when there is none, or it is older than the records.
        public var swapSince: Date?
        /// Swap was already in use at the first record.
        public var swapBeforeRecords: Bool
        public var minutes: Int
    }

    public static func summary(_ points: [MemoryHistory.Point]) -> Summary {
        let peak = points.max { $0.swap < $1.swap }
        var since: Date?
        var before = false
        if let last = points.last, last.swap >= swapNoise {
            if let i = points.lastIndex(where: { $0.swap < swapNoise }) {
                since = points.indices.contains(i + 1) ? points[i + 1].date : nil
            } else {
                before = true
            }
        }
        return Summary(peakSwap: peak?.swap ?? 0, peakSwapAt: peak.flatMap { $0.swap > 0 ? $0.date : nil },
                       peakUsed: points.map(\.used).max() ?? 0,
                       warningMinutes: points.filter { $0.pressure == MemoryStatus.Pressure.warning.rawValue }.count,
                       criticalMinutes: points.filter { $0.pressure >= MemoryStatus.Pressure.critical.rawValue }.count,
                       swapSince: since, swapBeforeRecords: before, minutes: points.count)
    }

    /// Swap at about `date`: the last reading at or before it, if no more than 10 minutes older.
    public static func swap(at date: Date, in points: [MemoryHistory.Point]) -> UInt64? {
        let t = Int(date.timeIntervalSince1970)
        guard let p = points.last(where: { $0.t <= t }), t - p.t <= 600 else { return nil }
        return p.swap
    }

    /// An app whose memory has climbed steadily: possibly a leak, possibly tabs piling up.
    public struct Growth: Equatable, Sendable {
        public var key: String
        public var name: String
        public var from: UInt64
        public var to: UInt64
        public var over: TimeInterval
    }

    /// Apps that grew by at least `minGrowth` and half again over the window, and are still
    /// near their high (a peak that has come back down is not a climb). Only apps in the latest
    /// minute count: one that has been quit gave its memory back.
    public static func growing(_ points: [MemoryHistory.Point], window: TimeInterval = 3 * 3600, at now: Date,
                               minGrowth: UInt64 = 1 << 30) -> [Growth] {
        let start = Int(now.timeIntervalSince1970 - window)
        let recent = points.filter { $0.t >= start }
        var series: [String: [(t: Int, bytes: UInt64, name: String)]] = [:]
        for p in recent {
            for a in p.apps { series[a.key, default: []].append((p.t, a.bytes, a.name)) }
        }
        let latest = recent.last?.t ?? 0
        var out: [Growth] = []
        for (key, s) in series where s.count >= 20 && s[s.count - 1].t >= latest - 120 {
            let span = s[s.count - 1].t - s[0].t
            guard span >= 1800 else { continue }
            // Averages of the first and last tenth, so one spike does not count as growth.
            let k = max(s.count / 10, 2)
            let first = s.prefix(k).reduce(0.0) { $0 + Double($1.bytes) } / Double(k)
            let last = s.suffix(k).reduce(0.0) { $0 + Double($1.bytes) } / Double(k)
            let peak = Double(s.map(\.bytes).max() ?? 0)
            guard last - first >= Double(minGrowth), last >= first * 1.5, last >= peak * 0.85 else { continue }
            out.append(Growth(key: key, name: s[s.count - 1].name, from: UInt64(first), to: UInt64(last), over: Double(span)))
        }
        return out.sorted { $0.to - $0.from > $1.to - $1.from }
    }

    /// One program that shot up within minutes to a size the Mac cannot hold: the kind that
    /// brings up macOS's "Your system has run out of application memory" while RAM still
    /// looks fine (macOS compresses it, then runs out of room to keep it).
    public struct Spike: Equatable, Sendable {
        public var key: String
        public var name: String
        public var from: UInt64
        public var peak: UInt64
        public var at: Int
        public var minutes: Int
        /// Still in the latest minute, holding at least half its peak.
        public var running: Bool
    }

    /// Spikes in `points` within `window`: an app that grew by `minGrowth` within 10 minutes
    /// to at least half the Mac's RAM. Largest first.
    public static func spikes(_ points: [MemoryHistory.Point], ram: UInt64, window: TimeInterval = 86_400, at now: Date,
                              minGrowth: UInt64 = 4 << 30) -> [Spike] {
        let start = Int(now.timeIntervalSince1970 - window)
        let recent = points.filter { $0.t >= start }
        guard let last = recent.last else { return [] }
        var series: [String: [(t: Int, bytes: UInt64, name: String)]] = [:]
        for p in recent { for a in p.apps { series[a.key, default: []].append((p.t, a.bytes, a.name)) } }
        var out: [Spike] = []
        for (key, s) in series {
            guard let top = s.max(by: { $0.bytes < $1.bytes }), top.bytes >= max(ram / 2, minGrowth) else { continue }
            // Its size 10 minutes before the peak: the lowest reading then, or nothing if it
            // was not among the largest apps (it started within those minutes).
            let before = s.filter { $0.t >= top.t - 600 && $0.t < top.t }
            let low = before.map(\.bytes).min() ?? 0
            let since = before.first?.t ?? top.t - 60
            guard top.bytes - low >= minGrowth else { continue }
            let now = last.apps.first { $0.key == key }?.bytes ?? 0
            out.append(Spike(key: key, name: top.name, from: low, peak: top.bytes, at: top.t,
                             minutes: max((top.t - since) / 60, 1), running: now >= top.bytes / 2))
        }
        return out.sorted { $0.peak > $1.peak }
    }

    /// Average swap traffic over the last `seconds`, in bytes a second, from minutes with readings.
    public static func traffic(_ points: [MemoryHistory.Point], seconds: TimeInterval, at now: Date) -> (into: Double, outOf: Double, minutes: Int) {
        let start = Int(now.timeIntervalSince1970 - seconds)
        let recent = points.filter { $0.t >= start }
        guard !recent.isEmpty else { return (0, 0, 0) }
        let n = Double(recent.count)
        return (recent.reduce(0) { $0 + $1.swapOut } / n, recent.reduce(0) { $0 + $1.swapIn } / n, recent.count)
    }

    /// The app most often at the top while memory was under pressure.
    public static func usualSuspect(_ points: [MemoryHistory.Point]) -> String? {
        var count: [String: Int] = [:]
        for p in points where p.pressure >= MemoryStatus.Pressure.warning.rawValue {
            if let a = p.apps.first { count[a.name, default: 0] += 1 }
        }
        return count.max { $0.value < $1.value }?.key
    }

    /// `apps`: every app now, with what each holds outside RAM.
    public static func insights(points: [MemoryHistory.Point], current m: MemoryStatus, uptime: TimeInterval?,
                                apps: [MemoryHistory.App] = [], at now: Date) -> [Insight] {
        var out: [Insight] = []
        let gb = ReportDocument.bytes
        let mbs: (Double) -> String = { String(format: "%.1f MB/s", $0 / 1_048_576) }

        // Thrashing: memory read back from disk minute after minute.
        let last10 = traffic(points, seconds: 600, at: now)
        if last10.minutes >= 5, last10.outOf >= thrashRate {
            var x = Insight(id: "mem-thrash", tone: .critical, symbol: "arrow.triangle.2.circlepath",
                            title: "Swapping hard: \(mbs(last10.outOf)) back from disk",
                            detail: "For the last \(last10.minutes) minutes macOS has been reading memory back from the swap file as fast as it writes it out. This is what makes a Mac stutter.")
            x.why = "Swap only hurts when it is in use. Memory written to disk and left there costs nothing; memory that apps keep needing back has to be read from the SSD, which is hundreds of times slower than RAM. When that happens continuously (thrashing), every app waits."
            x.steps = ["Quit the largest app you are not using right now (see Largest apps on this tab).",
                       "Close browser tabs and windows you do not need.",
                       "If it keeps happening, this Mac needs more memory than it has for what you run at once."]
            out.append(x)
        }

        // Swap growing fast.
        let hourAgo = swap(at: now.addingTimeInterval(-3600), in: points)
        if let before = hourAgo, m.swapUsed > before, m.swapUsed - before >= 1 << 30 {
            let grew = m.swapUsed - before
            var x = Insight(id: "mem-swapgrow", tone: .warning, symbol: "chart.line.uptrend.xyaxis",
                            title: "Swap grew \(gb(grew)) in the last hour",
                            detail: "From \(gb(before)) to \(gb(m.swapUsed)). Apps are asking for more memory than the Mac has free.")
            if let top = points.last?.apps.first { x.detail += " Largest now: \(top.name) at \(gb(top.bytes))." }
            x.why = "macOS moves memory to the swap file when apps need more than is free. Steady growth means something keeps asking for more: often a browser with many tabs, a virtual machine, or an app with a memory leak."
            x.steps = ["Check Largest apps and Growing apps on this tab.", "Quit or restart whatever is climbing."]
            out.append(x)
        }

        // A program that shot past what the Mac can hold, even if it has ended since.
        for sp in spikes(points, ram: m.total, at: now).prefix(2) {
            let f = DateFormatter()
            f.dateFormat = Calendar.current.isDate(Date(timeIntervalSince1970: Double(sp.at)), inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
            let when = f.string(from: Date(timeIntervalSince1970: Double(sp.at)))
            let over = sp.peak > m.total
            var x = Insight(id: "mem-spike-\(sp.key)", tone: sp.running && over ? .critical : .warning, symbol: "bolt.trianglebadge.exclamationmark.fill",
                            title: "\(sp.name) shot up to \(gb(sp.peak)) at \(when)",
                            detail: "\(sp.from > 0 ? "From \(gb(sp.from))" : "From almost nothing") to \(gb(sp.peak)) in \(sp.minutes == 1 ? "a minute" : "\(sp.minutes) minutes")\(over ? ", more than this Mac's \(gb(m.total)) of RAM" : ""). \(sp.running ? "It is still running." : "It has ended since, and its memory came back.")")
            x.why = "macOS keeps a program like this going by compressing its memory and writing it to swap, so RAM can look fine while it happens. When there is no room left to hold it, macOS shows \"Your system has run out of application memory\" and lists your open apps, which are usually not the cause: programs started from Terminal, scripts and tests are not in that list."
            x.steps = sp.running
                ? ["Quit \(sp.name) now, before macOS starts closing apps for you.", "If it is your own script or test, it is keeping data it never lets go of: a list, cache or buffer that only grows."]
                : ["Nothing to do now. If you run \(sp.name) again, watch it: it is keeping data it never lets go of.", "System Sentinel now warns while it happens (Settings, Alerts, Memory runaway)."]
            out.append(x)
        }

        // Apps climbing steadily.
        for g in growing(points, at: now).prefix(2) {
            var x = Insight(id: "mem-grow-\(g.key)", tone: .warning, symbol: "arrow.up.forward.app.fill",
                            title: "\(g.name) grew from \(gb(g.from)) to \(gb(g.to))",
                            detail: "A steady climb over \(Insights.duration(g.over)), still near its high.")
            x.why = "An app that keeps growing without coming back down is either collecting work (tabs, documents, cached data) or leaking memory: holding on to memory it no longer uses. Quitting and reopening it gives all of it back."
            x.steps = ["Save your work in \(g.name), then quit and reopen it.",
                       "If it climbs again every day, check for an update: leaks are bugs and get fixed."]
            out.append(x)
        }

        // Pressure over the last day.
        let day = points.filter { $0.t >= Int(now.timeIntervalSince1970) - 86_400 }
        let sDay = summary(day)
        let pressured = sDay.warningMinutes + sDay.criticalMinutes
        if pressured >= 30 {
            var x = Insight(id: "mem-pressure24", tone: sDay.criticalMinutes >= 30 ? .critical : .warning, symbol: "gauge.with.dots.needle.67percent",
                            title: "Short of memory for \(Insights.duration(Double(pressured) * 60)) in the last day",
                            detail: "Memory was under pressure or critical for \(pressured) of \(day.count) minutes recorded.")
            if let who = usualSuspect(day) { x.detail += " \(who) was the largest app most of that time." }
            x.why = "Memory pressure is macOS's own judgement of whether apps are getting the memory they ask for. Under pressure or critical means it is compressing and swapping to keep up."
            x.steps = ["Keep fewer large apps open at once, starting with the one named above.",
                       "Browsers: fewer tabs, or a tab-suspending extension."]
            out.append(x)
        }

        // Swap left over: big, but idle.
        let last30 = traffic(points, seconds: 1800, at: now)
        if m.swapUsed >= 1 << 30, m.pressure == .normal, last30.minutes >= 10, last30.outOf < 512 * 1024, !out.contains(where: { $0.tone >= .warning }) {
            var x = Insight(id: "mem-swapidle", tone: .info, symbol: "externaldrive.fill",
                            title: "\(gb(m.swapUsed)) in swap, but it is idle",
                            detail: "Memory pressure is normal and nothing has been read back from swap in the last 30 minutes. It takes disk space, not speed.")
            x.why = "Earlier, apps needed more memory than was free, so macOS moved idle memory to the swap file. Nothing needs it back, so it simply sits there. macOS does not shrink swap while the Mac runs; it empties on restart."
            if let up = uptime, up >= 3 * 86_400 {
                x.detail += " The Mac has been up \(Int(up / 86_400)) days."
                x.steps = ["Nothing urgent. Restart when convenient to clear it."]
            }
            out.append(x)
        } else if m.swapUsed >= 3 << 30, let up = uptime, up >= 3 * 86_400 {
            var x = Insight(id: "mem-uptime", tone: .info, symbol: "restart.circle.fill",
                            title: "Up \(Int(up / 86_400)) days with \(gb(m.swapUsed)) in swap",
                            detail: "Quitting an app frees its part of swap; only a restart empties all of it.")
            x.steps = ["Restart when convenient: it clears swap and memory that apps have leaked."]
            out.append(x)
        }

        // Whose memory is in swap: macOS gives no per-app swap figure, but each app's memory
        // outside RAM (compressed or swapped) names who the swap belongs to.
        if m.swapUsed >= 1 << 30, let top = apps.max(by: { ($0.outOfRAM ?? 0) < ($1.outOfRAM ?? 0) }),
           let away = top.outOfRAM, away >= 1 << 30 {
            let others = apps.filter { $0.key != top.key && ($0.outOfRAM ?? 0) >= 256 << 20 }
                .sorted { ($0.outOfRAM ?? 0) > ($1.outOfRAM ?? 0) }.prefix(2)
            var x = Insight(id: "mem-swapowner", tone: m.pressure >= .warning ? .warning : .info, symbol: "person.crop.circle.badge.questionmark",
                            title: "\(top.name) holds \(gb(away)) outside RAM",
                            detail: "Of its \(gb(top.bytes)), only \(gb(top.bytes > away ? top.bytes - away : 0)) is in RAM; the rest is compressed or in swap. It is the largest share of the Mac's \(gb(m.swapUsed)) of swap.")
            if !others.isEmpty {
                x.detail += " Next: " + others.map { "\($0.name) \(gb($0.outOfRAM ?? 0))" }.joined(separator: ", ") + "."
            }
            x.why = "macOS reports swap for the whole Mac, not per app. What it does report per app is how much of its memory is not in RAM, which is memory macOS compressed or wrote to swap because the app was not using it. Quitting the app frees all of it, swap included."
            x.steps = ["If you are not using \(top.name), quit it: its swap is freed at once.",
                       "If you are, nothing is wrong: macOS swapped out the parts it was not touching."]
            out.append(x)
        }

        if out.isEmpty, m.pressure == .normal, m.swapUsed < swapNoise {
            let headroom = m.total > m.used ? m.total - m.used : 0
            out.append(Insight(id: "mem-ok", tone: .good, symbol: "checkmark.seal.fill",
                               title: "Memory is healthy",
                               detail: "Pressure is normal, \(gb(headroom)) is available and swap is barely used."))
        }
        return out
    }
}
