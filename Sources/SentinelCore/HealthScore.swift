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
        if overall > .ok || nowGrade > .ok {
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
        if overall > .ok || nowGrade > .ok {
            culprits = shares.filter { $0.average >= 5 }.sorted { $0.average > $1.average }.prefix(3).map {
                Culprit(key: $0.key, name: $0.name, detail: "\(pct($0.average)) of the Mac's \(what) on average")
            }
        }
        return Verdict(now: nowGrade, nowText: nowText, overall: overall, overallText: sentence([text]), span: span, culprits: culprits)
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
