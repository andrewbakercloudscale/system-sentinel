import Foundation

/// The apps that drew the most power over a period, in watt-hours and watts.
///
/// The Mac measures only its total draw. Each hour, the draw above the idle baseline is split
/// between apps by their share of that hour's Energy Impact (as the Energy by app card does
/// for a whole period), so an app busy at night and idle by day is charged at night's watts.
public enum PowerRanking {
    public struct Row: Equatable, Sendable {
        public let key: String
        public let name: String
        /// Estimated energy over the period.
        public let wattHours: Double
        /// `wattHours` over the hours the Mac was on and measured.
        public let averageWatts: Double
        /// The busiest hour's average.
        public let busiestHourWatts: Double
        /// The highest single reading, converted at that hour's watts per point of Energy Impact
        /// and capped at what the whole Mac drew above idle that hour.
        public let peakWatts: Double
        /// Share of all the energy apps were charged with over the period, 0 to 1.
        public let share: Double
    }

    /// `usage` is Energy Impact per app (hourly buckets); `power` the per-minute draw.
    public static func top(usage: DailyUsage, power: [PowerHistory.Point], at now: Date, hours: Int,
                           group: (String) -> String = { $0 }, name: (String) -> String? = { _ in nil },
                           limit: Int = 10) -> [Row] {
        let since = Int(now.timeIntervalSince1970) - hours * 3600
        // Each hour's measured draw above idle: energy, minutes measured and the highest minute.
        var drawn: [Int: (wh: Double, minutes: Double, maxW: Double)] = [:]
        for p in power where p.t >= since {
            let h = p.t / 3600 * 3600
            let above = max(p.watts - BatteryMath.baseline, 0)
            var d = drawn[h] ?? (0, 0, 0)
            d.wh += above / 60
            d.minutes += 1
            d.maxW = max(d.maxW, above)
            drawn[h] = d
        }
        let measuredHours = drawn.values.reduce(0) { $0 + $1.minutes } / 60
        guard measuredHours > 0 else { return [] }

        // Energy Impact per hour, all apps, and grouped per app.
        var total: [Int: Double] = [:]
        var perApp: [String: (name: String, hours: [Int: Double], peaks: [Int: Double])] = [:]
        for (key, e) in usage.entries {
            let g = group(key)
            var a = perApp[g] ?? (name(g) ?? e.name, [:], [:])
            for (h, v) in e.hours where h >= since / 3600 * 3600 && drawn[h] != nil {
                total[h, default: 0] += v
                a.hours[h, default: 0] += v
                a.peaks[h, default: 0] += e.peaks[h] ?? 0
            }
            perApp[g] = a
        }

        var rows: [Row] = []
        var all = 0.0
        for (key, a) in perApp {
            var wh = 0.0, busiest = 0.0, peak = 0.0
            for (h, v) in a.hours {
                guard let d = drawn[h], let t = total[h], t > 0, d.minutes > 0 else { continue }
                let appWh = d.wh * v / t
                wh += appWh
                let hourW = appWh / (d.minutes / 60)
                busiest = max(busiest, hourW)
                // The hour's mean watts per point of impact, applied to the app's highest reading.
                let seconds = usage.coverage[h] ?? 0
                if seconds > 0 {
                    let meanImpact = t / seconds * 100
                    let wattsPerImpact = meanImpact > 0 ? (d.wh / (d.minutes / 60)) / meanImpact : 0
                    peak = max(peak, min((a.peaks[h] ?? 0) * wattsPerImpact, d.maxW))
                }
            }
            all += wh
            guard wh > 0 else { continue }
            rows.append(Row(key: key, name: a.name, wattHours: wh, averageWatts: wh / measuredHours,
                            busiestHourWatts: busiest, peakWatts: max(peak, busiest), share: 0))
        }
        return rows.sorted { $0.wattHours > $1.wattHours }.prefix(limit).map {
            Row(key: $0.key, name: $0.name, wattHours: $0.wattHours, averageWatts: $0.averageWatts,
                busiestHourWatts: $0.busiestHourWatts, peakWatts: $0.peakWatts, share: all > 0 ? $0.wattHours / all : 0)
        }
    }
}

/// The apps that held the most memory over a period, from the memory timeline's per-minute
/// list of the largest apps.
public enum MemoryRanking {
    public struct Row: Equatable, Sendable {
        public let key: String
        public let name: String
        /// Over the readings the app was among the largest (the timeline keeps only those).
        public let averageBytes: UInt64
        public let peakBytes: UInt64
        /// Of the app's memory, what was out of RAM: compressed or in swap (macOS does not split
        /// the two per app). nil in timelines from before this was recorded.
        public let averageSwap: UInt64?
        public let peakSwap: UInt64?
        /// Share of the readings the app was listed in, 0 to 1.
        public let presence: Double
        /// Share of all memory-time of the listed apps, 0 to 1: what the list is sorted by.
        public let share: Double
    }

    public static func top(_ points: [MemoryHistory.Point], since: Int, limit: Int = 10) -> [Row] {
        let listed = points.filter { $0.t >= since && !$0.apps.isEmpty }
        guard !listed.isEmpty else { return [] }
        var acc: [String: (name: String, sum: Double, peak: UInt64, swapSum: Double, swapN: Int, swapPeak: UInt64, n: Int)] = [:]
        for p in listed {
            // One app can show twice in a reading under the same key; count it once, the larger.
            var seen: [String: MemoryHistory.App] = [:]
            for a in p.apps where (seen[a.key]?.bytes ?? 0) < a.bytes { seen[a.key] = a }
            for a in seen.values {
                var r = acc[a.key] ?? (a.name, 0, 0, 0, 0, 0, 0)
                r.sum += Double(a.bytes); r.peak = max(r.peak, a.bytes); r.n += 1
                if let o = a.outOfRAM { r.swapSum += Double(o); r.swapN += 1; r.swapPeak = max(r.swapPeak, o) }
                acc[a.key] = r
            }
        }
        let all = acc.values.reduce(0) { $0 + $1.sum }
        return acc.map { key, r in
            Row(key: key, name: r.name, averageBytes: UInt64(r.sum / Double(r.n)), peakBytes: r.peak,
                averageSwap: r.swapN > 0 ? UInt64(r.swapSum / Double(r.swapN)) : nil, peakSwap: r.swapN > 0 ? r.swapPeak : nil,
                presence: Double(r.n) / Double(listed.count), share: all > 0 ? r.sum / all : 0)
        }
        .sorted { $0.share != $1.share ? $0.share > $1.share : $0.key < $1.key }
        .prefix(limit).map { $0 }
    }
}
