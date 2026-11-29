import SentinelCore
import SwiftUI

/// One row of a top 10 table: an app, its share bar and its figures, one per column.
struct TopTenRow: Identifiable {
    let key: String
    let name: String
    let share: Double
    let values: [String]
    /// Columns drawn red (a high peak).
    var hot: Set<Int> = []
    var tips: [Int: String] = [:]
    var id: String { key }
}

/// The ranked table the Energy, Processes, Memory and Overview tabs share: rank, icon, name
/// with a share bar, then right-aligned figures, over a chosen number of days.
struct TopTenTable: View {
    @ObservedObject var model: Model
    let title: String
    let symbol: String
    let tint: Color
    let columns: [(title: String, width: CGFloat)]
    let rows: [TopTenRow]
    let empty: String
    let footnote: String
    @Binding var range: String
    let options: [String]

    var body: some View {
        Card(title: title, symbol: symbol, tint: tint,
             trailing: AnyView(ChipPicker(options: options, selection: $range, color: tint))) {
            if rows.isEmpty {
                Text(empty).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 10) {
                    Text("App").frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 62)
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, c in
                        Text(c.title).frame(width: c.width, alignment: .trailing)
                    }
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                    HStack(spacing: 10) {
                        Text("\(i + 1)").font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 20, alignment: .trailing)
                        IconView(icon: IconCache.shared.icon(for: ProcessSample(pid: 0, uid: 501, cpu: 0, path: r.key)), size: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(r.name).font(.callout.weight(.medium)).lineLimit(1)
                                WhatIsIt(model: model, name: r.name, path: r.key)
                            }
                            ShareBar(share: r.share, color: tint)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(Array(columns.enumerated()), id: \.offset) { j, c in
                            Text(j < r.values.count ? r.values[j] : "")
                                .font(j == 0 ? .callout.weight(.semibold) : .callout).monospacedDigit()
                                .foregroundStyle(r.hot.contains(j) ? Theme.heat(90) : .primary)
                                .frame(width: c.width, alignment: .trailing)
                                .tip(r.tips[j] ?? "")
                        }
                    }
                }
            }
            Text(footnote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension Model {
    /// "24 hours", then each kept history length: the range choices of the top 10 tables.
    var topTenOptions: [String] {
        ["24 hours"] + HistoryRetention.choices.filter { $0 <= retentionDays }.map { "\($0) days" }
    }

    func topTenHours(_ range: String) -> Int {
        topTenOptions.contains(range) ? EnergyCard.hours(range) : 24 * min(7, retentionDays)
    }
}

/// "3h 12m" of one core (or of the whole graphics chip), from seconds.
private func busyTime(_ seconds: Double) -> String {
    if seconds < 59.5 { return seconds < 1 ? "<1s" : "\(Int(seconds.rounded()))s" }
    let m = Int((seconds / 60).rounded())
    return m < 60 ? "\(m)m" : "\(m / 60)h \(String(format: "%02d", m % 60))m"
}

/// "<0.1%" rather than "0.0%" for a figure too small to show.
private func smallPct(_ v: Double) -> String { v > 0 && v < 0.05 ? "<0.1%" : Fmt.pct(v) }

/// Energy › Top 10 power users.
struct TopPowerCard: View {
    @ObservedObject var model: Model
    @AppStorage("topPowerRange") private var range = "7 days"

    var body: some View {
        let rows = PowerRanking.top(usage: model.energyUsage, power: model.powerHistory.points, at: Date(),
                                    hours: model.topTenHours(range), group: Model.appKey, name: { Model.appName($0) })
        TopTenTable(model: model, title: "Top 10 power users", symbol: "bolt.badge.clock.fill", tint: Tab.battery.color,
                    columns: [("Energy", 78), ("Average", 66), ("Peak", 66)],
                    rows: rows.map { r in
                        TopTenRow(key: r.key, name: r.name, share: r.share,
                                  values: [Self.wh(r.wattHours), Self.w(r.averageWatts), Self.w(r.peakWatts)],
                                  hot: r.peakWatts >= 10 ? [2] : [],
                                  tips: [0: String(format: "%.0f%% of the energy apps drew over the period", r.share * 100),
                                         1: "Energy over the hours the Mac was on and measured",
                                         2: "Highest reading; its busiest hour averaged \(Self.w(r.busiestHourWatts))"])
                    },
                    empty: "No power history yet: it builds up as System Sentinel runs on a Mac that reports its draw.",
                    footnote: "Estimates: each hour, the Mac's measured draw above idle (\(String(format: "%.1f", BatteryMath.baseline)) W is left for the screen and idle chip) is split between apps by their share of Energy Impact. Average is over the hours the Mac was on; peak is the app's highest reading at that hour's watts.",
                    range: $range, options: model.topTenOptions)
    }

    static func wh(_ v: Double) -> String { v < 1 ? String(format: "%.0f mWh", v * 1000) : String(format: "%.1f Wh", v) }
    static func w(_ v: Double) -> String { v < 0.1 ? "<0.1 W" : String(format: "%.1f W", v) }
}

/// Processes › Top 10 CPU users.
struct TopCPUCard: View {
    @ObservedObject var model: Model
    @AppStorage("topCPURange") private var range = "7 days"

    var body: some View {
        let all = model.sentinel.dailyUsage.summaries(at: Date(), hours: model.topTenHours(range), group: Model.appKey, name: Model.appName)
        let total = all.reduce(0) { $0 + $1.coreSeconds }
        TopTenTable(model: model, title: "Top 10 CPU users", symbol: "cpu", tint: Tab.processes.color,
                    columns: [("CPU time", 78), ("Average", 66), ("Peak", 66)],
                    rows: all.prefix(10).map { r in
                        TopTenRow(key: r.key, name: r.name, share: total > 0 ? r.coreSeconds / total : 0,
                                  values: [busyTime(r.coreSeconds), Fmt.cpu(r.average), Fmt.cpu(r.peak)],
                                  hot: r.peak >= 400 ? [2] : [],
                                  tips: [0: String(format: "Time on one core, flat out: %.0f%% of all CPU work over the period", total > 0 ? r.coreSeconds / total * 100 : 0),
                                         1: "Over the time System Sentinel was running",
                                         2: r.peakHour.map { "Highest reading, \($0.formatted(.dateTime.weekday(.abbreviated).hour().minute()))" } ?? "Highest reading"])
                    },
                    empty: "No CPU history yet: it builds up as System Sentinel runs.",
                    footnote: "CPU time is the work done, as time on one core running flat out. Average and peak are shares of the whole Mac and all its \(Int(CPUScale.cores)) cores; average counts idle time, over the time System Sentinel was running.",
                    range: $range, options: model.topTenOptions)
    }
}

/// Overview › Top 10 graphics users.
struct TopGPUCard: View {
    @ObservedObject var model: Model
    @AppStorage("topGPURange") private var range = "7 days"

    var body: some View {
        let all = model.gpuUsage.summaries(at: Date(), hours: model.topTenHours(range), group: Model.appKey, name: Model.appName)
            .filter { $0.key != DailyUsage.gpuBusyKey }
        let total = all.reduce(0) { $0 + $1.coreSeconds }
        let hours = model.gpuUsage.sampled(at: Date(), hours: model.topTenHours(range)) / 3600
        TopTenTable(model: model, title: "Top 10 graphics users", symbol: "square.stack.3d.up.fill", tint: Tab.overview.color,
                    columns: [("GPU time", 78), ("Average", 66), ("Peak", 66)],
                    rows: all.prefix(10).map { r in
                        TopTenRow(key: r.key, name: r.name, share: total > 0 ? r.coreSeconds / total : 0,
                                  values: [busyTime(r.coreSeconds), smallPct(r.average), smallPct(r.peak)],
                                  hot: r.peak >= 80 ? [2] : [],
                                  tips: [0: "Time the whole graphics chip would take, flat out",
                                         1: "Over the time System Sentinel was running",
                                         2: r.peakHour.map { "Highest reading, \($0.formatted(.dateTime.weekday(.abbreviated).hour().minute()))" } ?? "Highest reading"])
                    },
                    empty: "No graphics history yet: it is kept from version 0.8.64 and builds up as System Sentinel runs.",
                    footnote: "GPU time is the work done, as time with the whole graphics chip flat out. Average and peak are shares of the graphics chip, where 100% is all of it."
                        + (hours < 24 * 6.5 ? String(format: " Kept since version 0.8.64: %.0f hours so far.", hours) : ""),
                    range: $range, options: model.topTenOptions)
    }
}

/// Memory › Top 10 memory users.
struct TopMemoryCard: View {
    @ObservedObject var model: Model
    @AppStorage("topMemoryRange") private var range = "7 days"

    var body: some View {
        let since = Int(Date().timeIntervalSince1970) - model.topTenHours(range) * 3600
        let rows = MemoryRanking.top(model.memoryHistory.points, since: since)
        let ram = ProcessInfo.processInfo.physicalMemory
        TopTenTable(model: model, title: "Top 10 memory users", symbol: "memorychip.fill", tint: Tab.memory.color,
                    columns: [("Average", 70), ("Peak", 70), ("Swap avg", 72), ("Swap peak", 76)],
                    rows: rows.map { r in
                        TopTenRow(key: r.key, name: r.name, share: r.share,
                                  values: [gb(r.averageBytes), gb(r.peakBytes), gb(r.averageSwap), gb(r.peakSwap)],
                                  hot: Set([r.peakBytes >= ram / 4 ? 1 : nil, (r.peakSwap ?? 0) >= 2 << 30 ? 3 : nil].compactMap { $0 }),
                                  tips: [0: String(format: "Among the largest apps %.0f%% of the time", r.presence * 100),
                                         1: "The most it held at once",
                                         2: "Out of RAM on average: compressed or written to swap",
                                         3: "The most it had out of RAM at once"])
                    },
                    empty: "No memory history yet: it builds up as System Sentinel runs.",
                    footnote: "Sorted by memory held over time. The timeline keeps the five largest apps each reading, so averages are over the readings an app was among them. Swap is the part of an app's memory out of RAM, compressed or in the swap file: macOS does not split the two per app.",
                    range: $range, options: model.topTenOptions)
    }

    private func gb(_ b: UInt64?) -> String { b.map { ReportDocument.bytes($0) } ?? "–" }
}
