import Foundation

/// "Now" and "over the last day" grades for memory, CPU and graphics, with the programs behind
/// a bad grade. The header can say Normal while the Mac has struggled all afternoon: the
/// grade over time is what explains a slow Mac. Pure, so it is tested with made-up readings.
public enum HealthScore {
    public enum Grade: Int, Comparable, Sendable {
        case ok, strained, poor
        public static func < (a: Grade, b: Grade) -> Bool { a.rawValue < b.rawValue }
        public var label: String {
            switch self {
            case .ok: return "OK"
            case .strained: return "Strained"
            case .poor: return "Poor"
            }
        }
    }

    /// A program that held the most while things were bad.
    public struct Culprit: Equatable, Sendable, Identifiable {
        public var key: String
        public var name: String
        public var detail: String
        public var id: String { key }
        public init(key: String, name: String, detail: String) {
            self.key = key
            self.name = name
            self.detail = detail
        }
    }

    public struct Verdict: Equatable, Sendable {
        public var now: Grade
        public var nowText: String
        public var overall: Grade
        public var overallText: String
        /// "24 h", "6 h", "hour": what `overall` covers.
        public var span: String
        public var culprits: [Culprit]
        /// The worse of the two.
        public var worst: Grade { max(now, overall) }
    }

    // MARK: Memory

    /// `points`: the memory timeline; only the last `window` counts. `ram`: the Mac's memory.
    public static func memory(points: [MemoryHistory.Point], current m: MemoryStatus, at now: Date,
                              window: TimeInterval = 86_400) -> Verdict {
        let gb = ReportDocument.bytes
        let ram = max(m.total, 1)
        let start = Int(now.timeIntervalSince1970 - window)
        let recent = points.filter { $0.t >= start }

        // Now: pressure, swap being read back, and swap still held.
        let reading = MemoryAnalysis.traffic(recent, seconds: 300, at: now)
        var nowGrade = Grade.ok
        var nowText = "Pressure normal, \(gb(m.total > m.used ? m.total - m.used : 0)) available"
        if m.pressure == .critical {
            nowGrade = .poor; nowText = "Pressure critical: macOS is short of memory"
        } else if reading.minutes >= 3, reading.outOf >= MemoryAnalysis.thrashRate {
            nowGrade = .poor; nowText = String(format: "Reading back %.1f MB/s from swap: apps wait for the disk", reading.outOf / 1_048_576)
        } else if m.pressure == .warning {
            nowGrade = .strained; nowText = "Under pressure: macOS is compressing and swapping"
        } else if m.swapUsed >= ram / 4 {
            nowGrade = .strained; nowText = "Pressure normal, but \(gb(m.swapUsed)) is still in swap: slow when it is needed again"
        }

        // Over the window.
        let span = window >= 86_400 ? "24 h" : "\(Int(window / 3600)) h"
        guard recent.count >= 30 else {
            return Verdict(now: nowGrade, nowText: nowText, overall: nowGrade, overallText: "Not enough history yet", span: span, culprits: [])
        }
        let warn = recent.filter { $0.pressure == MemoryStatus.Pressure.warning.rawValue }.count
        let crit = recent.filter { $0.pressure >= MemoryStatus.Pressure.critical.rawValue }.count
        let thrash = recent.filter { $0.swapIn >= MemoryAnalysis.thrashRate }.count
        let peakSwap = recent.map(\.swap).max() ?? 0
        let spikes = MemoryAnalysis.spikes(recent, ram: ram, window: window, at: now)

        var overall = Grade.ok
        if crit >= 5 || thrash >= 15 || warn + crit >= 60 || peakSwap >= ram / 8 * 3 { overall = .poor }
        else if warn + crit >= 5 || thrash >= 3 || peakSwap >= ram / 8 || !spikes.isEmpty { overall = .strained }

        var parts: [String] = []
        if peakSwap >= MemoryAnalysis.swapNoise { parts.append("swap peaked at \(gb(peakSwap))") }
        if warn + crit > 0 { parts.append("under pressure for \(duration(warn + crit))") }
        if thrash > 0 { parts.append("slowed by swap for \(duration(thrash))") }
        if let s = spikes.first { parts.append("\(s.name) jumped to \(gb(s.peak))") }
        let overallText = parts.isEmpty ? "No pressure and almost no swap" : sentence(parts)

        // Who held the most while it was bad: minutes under pressure, slowed, or with a lot in swap.
        var culprits: [Culprit] = []
        do {
            let bad = recent.filter { $0.pressure >= MemoryStatus.Pressure.warning.rawValue || $0.swapIn >= MemoryAnalysis.thrashRate || $0.swap >= ram / 8 }
            let use = bad.count >= 5 ? bad : recent
            var sum: [String: (name: String, bytes: Double, away: Double, peak: UInt64)] = [:]
            for p in use {
                for a in p.apps {
                    var s = sum[a.key] ?? (a.name, 0, 0, 0)
                    s.bytes += Double(a.bytes)
                    s.away += Double(a.outOfRAM ?? 0)
                    s.peak = max(s.peak, a.bytes)
                    s.name = a.name
                    sum[a.key] = s
                }
            }
            let n = Double(max(use.count, 1))
            culprits = sum.filter { $0.value.bytes / n >= Double(512 << 20) }
                .sorted { $0.value.bytes > $1.value.bytes }
                .prefix(3)
                .map { key, s in
                    var d = "about \(gb(UInt64(s.bytes / n))) on average, \(gb(s.peak)) at most"
                    if s.away / n >= Double(256 << 20) { d += ", \(gb(UInt64(s.away / n))) of it compressed or in swap" }
                    return Culprit(key: key, name: s.name, detail: d)
                }
            // A spike that is not already listed comes first: it is the likeliest cause.
            if let s = spikes.first, !culprits.contains(where: { $0.key == s.key }) {
                culprits.insert(Culprit(key: s.key, name: s.name, detail: "jumped from \(gb(s.from)) to \(gb(s.peak)) in \(s.minutes) min"), at: 0)
                culprits = Array(culprits.prefix(3))
            }
        }
        return Verdict(now: nowGrade, nowText: nowText, overall: overall, overallText: overallText, span: span, culprits: culprits)
    }

    // MARK: CPU and graphics

    /// One program's share over the window, in percent of the whole Mac.
    public struct Share: Equatable, Sendable {
        public var key: String
        public var name: String
        public var average: Double
        public init(key: String, name: String, average: Double) {
            self.key = key
            self.name = name
            self.average = average
        }
    }

    /// `minutes`: percent of the whole Mac in use, per reading (nil where nothing was read).
    /// `nowPercent`: right now. `what`: "CPU" or "Graphics". `span`: "6 h", "hour".
    public static func load(what: String, minutes: [Double?], nowPercent: Double?, shares: [Share], span: String) -> Verdict {
        let pct: (Double) -> String = { "\(Int($0.rounded()))%" }
        var nowGrade = Grade.ok
        var nowText = nowPercent.map { "\(pct($0)) busy" } ?? "Not read yet"
        if let n = nowPercent {
            if n >= 80 { nowGrade = .poor; nowText = "\(pct(n)) busy: close to flat out" }
            else if n >= 50 { nowGrade = .strained; nowText = "\(pct(n)) busy" }
        }
        let read = minutes.compactMap { $0 }
        guard read.count >= 30 else {
            return Verdict(now: nowGrade, nowText: nowText, overall: nowGrade, overallText: "Not enough history yet", span: span, culprits: [])
        }
        let avg = read.reduce(0, +) / Double(read.count)
        let busy = read.filter { $0 >= 70 }.count
        let share = Double(busy) / Double(read.count)
        var overall = Grade.ok
        if share >= 0.2 || avg >= 50 { overall = .poor } else if share >= 0.05 || avg >= 25 { overall = .strained }
        var text = "average \(pct(avg))"
        if busy > 0 { text += ", over 70% for \(duration(busy))" }

        var culprits: [Culprit] = []
        do {
            culprits = shares.filter { $0.average >= 2 }.sorted { $0.average > $1.average }.prefix(3).map {
                Culprit(key: $0.key, name: $0.name, detail: "\(pct($0.average)) of the Mac's \(what) on average")
            }
        }
        return Verdict(now: nowGrade, nowText: nowText, overall: overall, overallText: sentence([text]), span: span, culprits: culprits)
    }

    // MARK: Scores out of 100

    /// The time the score covers, picked above the rings.
    public enum Span: Int, CaseIterable, Identifiable, Sendable {
        case now, day, week, month
        public var id: Int { rawValue }
        public var label: String { ["Now", "24 h", "7 days", "30 days"][rawValue] }
        public var hours: Int { [0, 24, 24 * 7, 24 * 30][rawValue] }
        public var seconds: TimeInterval { Double(hours) * 3600 }
    }

    /// One ring: a score out of 100 (100 is fine), its grade, a line on what it is made of, and
    /// the programs behind it. `score` is nil when there is not enough history for the span.
    public struct Ring: Equatable, Sendable {
        public var score: Int?
        public var grade: Grade
        public var summary: String
        public var culprits: [Culprit]
    }

    /// 80 and up is OK, 50 to 79 Strained, under 50 Poor.
    public static func grade(_ score: Int) -> Grade { score >= 80 ? .ok : score >= 50 ? .strained : .poor }

    /// One minute of memory, out of 100: swap held costs up to 30 points (from a sixteenth of
    /// RAM to half of it); pressure caps it at 50, critical at 20, reading back from swap at 25.
    public static func memoryScore(pressure: Int, swap: UInt64, swapIn: Double, ram: UInt64) -> Double {
        let lo = Double(ram) / 16, hi = Double(ram) / 2
        var s = 100 - 30 * min(max((Double(swap) - lo) / (hi - lo), 0), 1)
        if pressure >= MemoryStatus.Pressure.warning.rawValue { s = min(s, 50) }
        if pressure >= MemoryStatus.Pressure.critical.rawValue { s = min(s, 20) }
        if swapIn >= MemoryAnalysis.thrashRate { s = min(s, 25) }
        return s
    }

    /// One reading of load (percent of the whole Mac), out of 100: full marks to 30% busy,
    /// then down to 20 at flat out.
    public static func loadScore(_ percent: Double) -> Double {
        percent <= 30 ? 100 : max(100 - (percent - 30) / 70 * 80, 20)
    }

    /// Many readings to one score: the worst tenth counts for more than the average, so an
    /// afternoon of swapping shows in a day that was otherwise fine.
    public static func combine(_ scores: [Double]) -> Int? {
        guard !scores.isEmpty else { return nil }
        let mean = scores.reduce(0, +) / Double(scores.count)
        let worst = scores.sorted().prefix(max(scores.count / 10, 1))
        let low = worst.reduce(0, +) / Double(worst.count)
        return Int((0.4 * mean + 0.6 * low).rounded())
    }

    /// Memory now or over `span`. `nowApps`: the largest apps this moment, for Now.
    public static func memoryRing(points: [MemoryHistory.Point], current m: MemoryStatus, span: Span,
                                  nowApps: [MemoryHistory.App] = [], at now: Date) -> Ring {
        let gb = ReportDocument.bytes
        let ram = max(m.total, 1)
        if span == .now {
            let v = memory(points: points, current: m, at: now, window: 3600)
            let reading = MemoryAnalysis.traffic(points, seconds: 300, at: now)
            let score = Int(memoryScore(pressure: m.pressure.rawValue, swap: m.swapUsed,
                                        swapIn: reading.minutes >= 3 ? reading.outOf : 0, ram: ram).rounded())
            let apps = nowApps.filter { $0.bytes >= 512 << 20 }.sorted { $0.bytes > $1.bytes }.prefix(3).map { a in
                Culprit(key: a.key, name: a.name, detail: gb(a.bytes) + ((a.outOfRAM ?? 0) >= 256 << 20 ? ", \(gb(a.outOfRAM ?? 0)) of it compressed or in swap" : ""))
            }
            return Ring(score: score, grade: grade(score), summary: v.nowText, culprits: apps)
        }
        let start = Int(now.timeIntervalSince1970 - span.seconds)
        let recent = points.filter { $0.t >= start }
        let v = memory(points: points, current: m, at: now, window: span.seconds)
        guard recent.count >= 30, var score = combine(recent.map {
            memoryScore(pressure: $0.pressure, swap: $0.swap, swapIn: $0.swapIn, ram: ram)
        }) else {
            return Ring(score: nil, grade: .ok, summary: "Not enough history yet", culprits: [])
        }
        // A program that shot up past what the Mac holds is never an OK day. Over a week or a
        // month one such burst is named in the summary but does not decide the grade: otherwise a
        // single afternoon of simulators kept 30 days Strained while memory was fine the rest.
        if span == .day, !MemoryAnalysis.spikes(recent, ram: ram, window: span.seconds, at: now).isEmpty { score = min(score, 79) }
        return Ring(score: score, grade: grade(score), summary: v.overallText, culprits: v.culprits)
    }

    /// CPU or graphics over `span`, from hourly readings (percent of the whole Mac, nil where
    /// the app was not running), or right now from `nowPercent`.
    public static func loadRing(what: String, span: Span, nowPercent: Double?, hourly: [Double?], shares: [Share]) -> Ring {
        let pct: (Double) -> String = { "\(Int($0.rounded()))%" }
        let top = shares.filter { $0.average >= 2 }.sorted { $0.average > $1.average }.prefix(3).map {
            Culprit(key: $0.key, name: $0.name, detail: "\(pct($0.average)) of the Mac's \(what)\(span == .now ? "" : " on average")")
        }
        if span == .now {
            guard let n = nowPercent else { return Ring(score: nil, grade: .ok, summary: "Not read yet", culprits: []) }
            let score = Int(loadScore(n).rounded())
            return Ring(score: score, grade: grade(score), summary: n >= 80 ? "\(pct(n)) busy: close to flat out" : "\(pct(n)) busy", culprits: top)
        }
        let read = hourly.compactMap { $0 }
        guard read.count >= 3, let score = combine(read.map(loadScore)) else {
            return Ring(score: nil, grade: .ok, summary: "Not enough history yet", culprits: [])
        }
        let avg = read.reduce(0, +) / Double(read.count)
        let busiest = read.max() ?? 0
        var text = "Average \(pct(avg)), busiest hour \(pct(busiest))"
        let hot = read.filter { $0 >= 70 }.count
        if hot > 0 { text += ", \(hot) hour\(hot == 1 ? "" : "s") over 70%" }
        return Ring(score: score, grade: grade(score), summary: text, culprits: top)
    }

    // MARK: Words

    static func duration(_ n: Int) -> String {
        n < 60 ? "\(n) min" : n % 60 == 0 ? "\(n / 60) h" : "\(n / 60) h \(n % 60) min"
    }

    static func sentence(_ parts: [String]) -> String {
        let s = parts.joined(separator: ", ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}
