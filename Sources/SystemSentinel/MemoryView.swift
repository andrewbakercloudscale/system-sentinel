import Charts
import SentinelCore
import SwiftUI

/// Memory and swap: how tight it is now, what happened over the last week, who holds the
/// most and who keeps growing.
struct MemoryView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 10) {
            if let m = model.memory {
                MemoryHero(memory: m, swapSince: model.memo.value("swapSince", ttl: 30) { MemoryAnalysis.summary(model.memoryHistory.points).swapSince })
                CleanUp(model: model, memory: m)
                if ChromeTabsCard.shown(model) { ChromeTabsCard(model: model) }
                InsightList(model: model, only: model.insights.filter { $0.id == "memory" } + model.memoryInsights,
                            title: "Memory insights")
                MemoryTimeline(model: model)
                LargestApps(model: model)
                TopMemoryCard(model: model)
                Breakdown(memory: m, model: model)
                MemoryGuide()
            } else {
                Card(title: "Memory", symbol: "memorychip.fill", tint: Tab.memory.color) {
                    Text("Reading memory…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private func gb(_ b: UInt64) -> String { ReportDocument.bytes(b) }
private func pressureColor(_ p: MemoryStatus.Pressure) -> Color {
    switch p {
    case .normal: return Tab.memory.color
    case .warning: return Color(hex: "#d97706")
    case .critical: return Theme.heat(100)
    }
}

// MARK: Hero

private struct MemoryHero: View {
    let memory: MemoryStatus
    let swapSince: Date?

    var body: some View {
        let m = memory
        let share = Double(m.used) / Double(max(m.total, 1))
        HStack(alignment: .center, spacing: 16) {
            Gauge(value: min(share, 1), in: 0...1) {
                EmptyView()
            } currentValueLabel: {
                Text("\(Int(share * 100))%").font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(.white)
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(.white)
            .scaleEffect(1.35)
            .frame(width: 74, height: 74)

            VStack(alignment: .leading, spacing: 4) {
                // macOS can report Normal pressure while a big share of RAM sits in swap. Calling that "Normal" hides the strain.
                let swapHeavy = m.pressure == .normal && m.swapUsed >= m.total / 4
                Text(swapHeavy ? "Memory: Strained, heavy swap" : "Pressure: \(m.pressure.label)").font(.title3.weight(.bold)).foregroundStyle(.white)
                if swapHeavy {
                    Text("macOS says pressure is Normal, but \(gb(m.swapUsed)) is out in swap").font(.callout).foregroundStyle(.white.opacity(0.9))
                }
                Text("\(gb(m.used)) of \(gb(m.total)) in use, \(gb(m.total > m.used ? m.total - m.used : 0)) available")
                    .font(.callout).foregroundStyle(.white.opacity(0.9))
                if let since = swapSince, m.swapUsed >= MemoryAnalysis.swapNoise {
                    Text("Swapping since \(since.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
                        .font(.callout).foregroundStyle(.white.opacity(0.9))
                }
            }
            Spacer()
            VStack(spacing: 2) {
                Text(gb(m.swapUsed)).font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(.white).monospacedDigit()
                Text("in swap").font(.caption).foregroundStyle(.white.opacity(0.85))
            }
            .tip("Swap is memory macOS moved out to the disk because RAM ran short. It is slower than RAM, and only a restart empties it")
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)))
    }

    private var colors: [Color] {
        // The colour is the pressure: green Normal, amber Warning, red Critical.
        // Normal pressure with a quarter of RAM in swap is not fine: amber, as the grade says.
        let swapHeavy = memory.swapUsed >= memory.total / 4
        switch memory.pressure {
        case .normal where swapHeavy: return [Color(hex: "#b45309"), Color(hex: "#c2410c")]
        case .normal: return [Color(hex: "#15803d"), Color(hex: "#0f766e")]
        case .warning: return [Color(hex: "#b45309"), Color(hex: "#c2410c")]
        case .critical: return [Color(hex: "#b91c1c"), Color(hex: "#9f1239")]
        }
    }
}

// MARK: Timeline

private struct MemoryTimeline: View {
    @ObservedObject var model: Model
    @AppStorage("memoryRange") private var range = "6 hours"
    /// The swap bar clicked, to show who moved in or out of RAM then.
    @State private var picked: Date?

    struct Bucket: Identifiable {
        let start: Date
        let used: Double
        let swap: Double
        let pressure: Int
        /// MB a second.
        let swapIn: Double
        let swapOut: Double
        var id: Date { start }
    }

    static let ranges: [(String, TimeInterval, Int)] = [("1 hour", 3600, 60), ("6 hours", 6 * 3600, 300),
                                                       ("24 hours", 86_400, 900), ("7 days", 7 * 86_400, 3600),
                                                       ("14 days", 14 * 86_400, 3 * 3600), ("28 days", 28 * 86_400, 6 * 3600),
                                                       ("90 days", 90 * 86_400, 86_400)]

    var body: some View {
        let offered = Self.ranges.filter { $0.1 <= Double(model.retentionDays) * 86_400 }
        let (_, span, bucket) = offered.first { $0.0 == range } ?? offered[1]
        let now = Date()
        // The history is per minute: rebuilding it on each redraw copied megabytes.
        let (buckets, s) = model.memo.value("memChart-\(Int(span))-\(bucket)", ttl: 20) {
            let points = model.memoryHistory.since(now.addingTimeInterval(-span))
            return (Self.buckets(points, size: bucket), MemoryAnalysis.summary(points))
        }
        let total = Double(model.memory?.total ?? 0) / 1_073_741_824
        Card(title: "Memory and swap over time", symbol: "chart.xyaxis.line", tint: Tab.memory.color,
             trailing: AnyView(ChipPicker(options: offered.map(\.0), selection: $range, color: Tab.memory.color))) {
            HStack(spacing: 8) {
                StatTile(symbol: "externaldrive.fill", color: Theme.swap, value: gb(s.peakSwap),
                         label: s.peakSwapAt.map { "peak swap, \($0.formatted(.dateTime.weekday(.abbreviated).hour().minute()))" } ?? "peak swap")
                StatTile(symbol: "memorychip", color: Tab.memory.color, value: gb(s.peakUsed), label: "peak in use")
                StatTile(symbol: "gauge.with.dots.needle.67percent", color: s.warningMinutes + s.criticalMinutes > 0 ? Theme.heat(80) : Tab.battery.color,
                         value: Insights.duration(Double(s.warningMinutes + s.criticalMinutes) * 60), label: "under pressure")
            }
            if buckets.count < 2 {
                Text("Collecting: the timeline fills in as System Sentinel runs. Readings are kept for \(model.retentionDays) days.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60)
            } else {
                let unit: Calendar.Component = bucket >= 3600 ? .hour : .minute
                Chart {
                    ForEach(buckets.filter { $0.pressure >= MemoryStatus.Pressure.warning.rawValue }) { b in
                        RectangleMark(xStart: .value("Start", b.start), xEnd: .value("End", b.start.addingTimeInterval(Double(bucket))))
                            .foregroundStyle((b.pressure >= MemoryStatus.Pressure.critical.rawValue ? Theme.heat(100) : Color(hex: "#d97706")).opacity(0.26))
                    }
                    ForEach(buckets) { b in
                        AreaMark(x: .value("Time", b.start, unit: unit), y: .value("GB", b.used), series: .value("Series", "In use"), stacking: .unstacked)
                            .foregroundStyle(Tab.memory.color.opacity(0.18))
                        LineMark(x: .value("Time", b.start, unit: unit), y: .value("GB", b.used), series: .value("Series", "In use"))
                            .foregroundStyle(Tab.memory.color)
                        AreaMark(x: .value("Time", b.start, unit: unit), y: .value("GB", b.swap), series: .value("Series", "Swap"), stacking: .unstacked)
                            .foregroundStyle(Theme.swap.opacity(0.4))
                        LineMark(x: .value("Time", b.start, unit: unit), y: .value("GB", b.swap), series: .value("Series", "Swap"))
                            .foregroundStyle(Theme.swap)
                            .lineStyle(StrokeStyle(lineWidth: 2.5))
                    }
                    if total > 0 {
                        RuleMark(y: .value("RAM", total)).foregroundStyle(Color.primary.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .annotation(position: .top, alignment: .leading) {
                                Text("\(Int(total.rounded())) GB RAM").font(.caption2).foregroundStyle(.secondary)
                            }
                    }
                }
                .chartXScale(domain: now.addingTimeInterval(-span)...now)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel { if let g = v.as(Double.self) { Text("\(Int(g)) GB") } }.font(.system(size: 9))
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                        AxisValueLabel(format: span > 7 * 86_400 ? .dateTime.day().month(.abbreviated) : span > 86_400 ? .dateTime.weekday(.abbreviated) : .dateTime.hour().minute()).font(.system(size: 9))
                    }
                }
                .frame(height: 140)
                // A solid strip under the chart: pressure at a glance, where the tint behind
                // the lines is easy to miss.
                let pressured = buckets.filter { $0.pressure >= MemoryStatus.Pressure.warning.rawValue }
                if !pressured.isEmpty {
                    VStack(spacing: 0) {
                        Chart(pressured) { b in
                            RectangleMark(xStart: .value("Start", b.start), xEnd: .value("End", b.start.addingTimeInterval(Double(bucket))),
                                          yStart: .value("y", 0), yEnd: .value("y", 1))
                                .foregroundStyle(b.pressure >= MemoryStatus.Pressure.critical.rawValue ? Theme.heat(100) : Color(hex: "#f59e0b"))
                        }
                        .chartXScale(domain: now.addingTimeInterval(-span)...now)
                        .chartYScale(domain: 0...1)
                        .chartXAxis(.hidden)
                        // An invisible axis label as wide as the main chart's, so both plots line up.
                        .chartYAxis {
                            AxisMarks(position: .leading, values: [0.5]) { _ in
                                AxisValueLabel { Text("\(Int(total.rounded(.up)) + 8) GB").opacity(0) }.font(.system(size: 9))
                            }
                        }
                        .chartPlotStyle { $0.background(Color.primary.opacity(0.06)) }
                        .frame(height: 12)
                    }
                    .tip("Amber: macOS reported memory under pressure. Red: critical.")
                }
                HStack(spacing: 12) {
                    legend(Tab.memory.color, "In use")
                    legend(Theme.swap, "Swap on disk")
                    legend(Color(hex: "#f59e0b"), "Under pressure (bar under the chart)")
                    legend(Theme.heat(100), "Critical")
                }

                Text("SWAP ACTIVITY").sectionLabel().padding(.top, 4)
                Chart {
                    if let picked {
                        RectangleMark(xStart: .value("Start", picked), xEnd: .value("End", picked.addingTimeInterval(Double(bucket))))
                            .foregroundStyle(Color.primary.opacity(0.1))
                    }
                    // Each bar spans its whole bucket, less a small gap: a bar one time unit wide
                    // was a hairline when the bucket was 5 minutes or more.
                    ForEach(buckets) { b in
                        let gap = Double(bucket) * 0.12
                        let x0 = b.start.addingTimeInterval(gap), x1 = b.start.addingTimeInterval(Double(bucket) - gap)
                        RectangleMark(xStart: .value("Start", x0), xEnd: .value("End", x1),
                                      yStart: .value("MB/s", 0), yEnd: .value("MB/s", b.swapOut))
                            .foregroundStyle(by: .value("Direction", "Written to swap"))
                        RectangleMark(xStart: .value("Start", x0), xEnd: .value("End", x1),
                                      yStart: .value("MB/s", 0), yEnd: .value("MB/s", -b.swapIn))
                            .foregroundStyle(by: .value("Direction", "Read back from swap"))
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { g in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onTapGesture { loc in
                                guard let plot = proxy.plotFrame else { return }
                                let x = loc.x - g[plot].origin.x
                                guard let d: Date = proxy.value(atX: x) else { return }
                                let start = Date(timeIntervalSince1970: Double(Int(d.timeIntervalSince1970) / bucket * bucket))
                                picked = picked == start ? nil : start
                            }
                            .onContinuousHover { phase in
                                if case .active = phase { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                            }
                    }
                }
                .chartForegroundStyleScale(["Written to swap": Color(hex: "#7c3aed"), "Read back from swap": Color(hex: "#dc2626")])
                .chartXScale(domain: now.addingTimeInterval(-span)...now)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel { if let x = v.as(Double.self) { Text(Fmt.tick(abs(x), " MB/s")) } }.font(.system(size: 9))
                    }
                }
                .chartXAxis(.hidden)
                .chartLegend(position: .bottom, spacing: 4)
                .frame(height: 80)
                if let picked {
                    SwapMoment(start: picked, size: bucket, bucket: buckets.first { $0.start == picked },
                               moved: MemoryAnalysis.moved(model.memoryHistory.since(picked), from: Int(picked.timeIntervalSince1970),
                                                           to: Int(picked.timeIntervalSince1970) + bucket)) { self.picked = nil }
                }
            }
            Text("Swap that sits still is harmless. Bars below the line are memory read back from disk: that is the part that makes a Mac feel slow. Click a bar to see which apps moved in or out of RAM then.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 10)
            Text(t).font(.caption).foregroundStyle(.secondary)
        }
    }

    static func buckets(_ points: [MemoryHistory.Point], size: Int) -> [Bucket] {
        let groups = Dictionary(grouping: points) { $0.t / size * size }
        let g = 1_073_741_824.0, mb = 1_048_576.0
        return groups.map { start, p in
            let n = Double(p.count)
            return Bucket(start: Date(timeIntervalSince1970: Double(start)),
                          used: p.reduce(0) { $0 + Double($1.used) } / n / g,
                          swap: Double(p.map(\.swap).max() ?? 0) / g,
                          pressure: p.map(\.pressure).max() ?? 0,
                          swapIn: p.reduce(0) { $0 + $1.swapIn } / n / mb,
                          swapOut: p.reduce(0) { $0 + $1.swapOut } / n / mb)
        }
        .sorted { $0.start < $1.start }
    }
}

/// Who moved out of RAM, or back in, around a clicked swap bar.
private struct SwapMoment: View {
    let start: Date
    let size: Int
    let bucket: MemoryTimeline.Bucket?
    let moved: [MemoryAnalysis.Moved]
    let close: () -> Void

    var body: some View {
        let end = start.addingTimeInterval(Double(size))
        let fmt: Date.FormatStyle = size >= 3600 ? .dateTime.weekday(.abbreviated).hour().minute() : .dateTime.hour().minute()
        let out = moved.filter { $0.delta > 0 }, back = moved.filter { $0.delta < 0 }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(start.formatted(fmt)) to \(end.formatted(.dateTime.hour().minute()))").font(.callout.weight(.semibold))
                if let b = bucket {
                    Text(String(format: "%.1f MB/s written, %.1f MB/s read back", b.swapOut, b.swapIn))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: close) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
            }
            if moved.isEmpty {
                Text("None of the largest apps moved 64 MB or more in or out of RAM then. Smaller apps and macOS itself are not tracked per minute.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !out.isEmpty { group("Pushed out of RAM", symbol: "arrow.down.to.line", color: Color(hex: "#d97706"), out) }
            if !back.isEmpty { group("Back into RAM, or quit", symbol: "arrow.up.to.line", color: Theme.heat(100), back) }
            if !moved.isEmpty {
                Text("macOS counts swap for the whole Mac only, so this is each app's memory outside RAM: compressed and swapped together.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.04)))
    }

    private func group(_ title: String, symbol: String, color: Color, _ items: [MemoryAnalysis.Moved]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(color)
            ForEach(items, id: \.key) { m in
                HStack {
                    Text(m.name).font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(gb(UInt64(m.delta.magnitude))).font(.callout.weight(.semibold)).monospacedDigit()
                }
            }
        }
    }
}

// MARK: Largest apps

private struct LargestApps: View {
    @ObservedObject var model: Model

    @AppStorage("memorySort") private var sort = "Total"

    var body: some View {
        let all = sort == "Total" ? model.memoryApps : model.memoryApps.sorted { $0.outOfRAM > $1.outOfRAM }
        let apps = Array(all.prefix(8))
        let total = model.memory?.total ?? 1
        let hourAgo = Self.bytesAgo(model.memoryHistory.points, seconds: 3600)
        Card(title: "Memory by app", symbol: "square.stack.3d.up.fill", tint: Tab.memory.color,
             trailing: AnyView(ChipPicker(options: ["Total", "Compressed or in swap"], selection: $sort, color: Tab.memory.color))) {
            HStack(spacing: 12) {
                legend(Tab.memory.color, "In RAM")
                legend(Color(hex: "#d97706"), "Compressed or in swap")
            }
            if apps.isEmpty {
                Text("Reading…").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(apps) { a in
                row(a, total: total, before: hourAgo[a.key])
            }
            Text("Memory as Activity Monitor counts it, added up across each app's processes; bars are a share of the Mac's \(gb(total)). macOS reports swap for the whole Mac only, so each app's compressed and swapped memory is shown together. System services may show less than they hold.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func row(_ a: Model.MemoryApp, total: UInt64, before: UInt64?) -> some View {
        let inRAM = a.bytes > a.outOfRAM ? a.bytes - a.outOfRAM : 0
        let vm = Model.isVM(a.key)
        let host = vm ? model.vmHost() : nil
        HStack(alignment: .top, spacing: 10) {
            IconView(icon: IconCache.shared.icon(for: host?.sample ?? a.sample), size: 26)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(a.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    WhatIsIt(model: model, name: a.name, path: (host?.sample ?? a.sample).path)
                    if a.pids.count > 1 {
                        Text("\(a.pids.count) processes").font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    }
                    if let before, a.bytes > before, a.bytes - before >= 256 << 20 {
                        Pill(text: "+\(gb(a.bytes - before)) in 1 h", symbol: "arrow.up.right", color: Color(hex: "#d97706"))
                    }
                    if let rule = model.memoryRules.rules[model.ruleTarget(a).key] {
                        Pill(text: rule.label, symbol: "bolt.fill", color: Theme.heat(100))
                    }
                    Spacer(minLength: 4)
                    Text(gb(a.bytes)).font(.callout.weight(.bold)).monospacedDigit()
                }
                GeometryReader { g in
                    let w = g.size.width
                    HStack(spacing: 0) {
                        Rectangle().fill(Tab.memory.color.gradient).frame(width: w * Double(inRAM) / Double(max(total, 1)))
                        Rectangle().fill(Color(hex: "#d97706").gradient).frame(width: w * Double(a.outOfRAM) / Double(max(total, 1)))
                        Spacer(minLength: 0)
                    }
                    .frame(width: w)
                    .background(Color.primary.opacity(0.07))
                    .clipShape(Capsule())
                }
                .frame(height: 6)
                HStack(spacing: 10) {
                    Label("\(gb(inRAM)) in RAM", systemImage: "memorychip").foregroundStyle(Tab.memory.color)
                    Label("\(gb(a.outOfRAM)) compressed or in swap", systemImage: "externaldrive.fill").foregroundStyle(Color(hex: "#d97706"))
                    if let t = model.started(a.pids) {
                        Label("running \(Self.age(t))", systemImage: "clock").foregroundStyle(.secondary)
                    }
                }
                .font(.caption.weight(.medium))
                Text(model.memoryAbout(a)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if a.pids.count > 1, !Model.isVM(a.key) { WhatIsRunning(model: model, app: a) }
            }
            quitButton(a, host: host)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.03)))
    }

    @ViewBuilder
    private func quitButton(_ a: Model.MemoryApp, host: Model.MemoryApp?) -> some View {
        // A virtual machine is quit through the app that runs it, which shuts it down cleanly.
        let target = host ?? a
        let canQuit = target.sample.pid != getpid() && Safety.canKillManually(target.sample)
        let canForce = a.sample.pid != getpid() && a.sample.pid > 1 && (canQuit || Model.isVM(a.key))
        VStack(alignment: .trailing, spacing: 5) {
            if canQuit {
                pill("Quit", symbol: "xmark.circle.fill", fill: Theme.heat(100)) {
                    model.confirmAndPerform(.quit(pids: target.pids, name: target.name))
                }
                .tip("Ask \(target.name) to quit, so it can save first, and give its memory back")
            }
            if canForce {
                Button { model.confirmForceQuit(pids: a.pids, name: a.name, vm: Model.isVM(a.key)) } label: {
                    Label("Force Quit", systemImage: "bolt.circle.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(Theme.heat(100))
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .overlay(Capsule().strokeBorder(Theme.heat(100), lineWidth: 1.2))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .tip("Stop all \(a.pids.count) of its processes at once, without saving")
            }
            if canQuit {
                ruleMenu(a, target: target)
            }
            if !Model.isVM(a.key) {
                pill("Dig in", symbol: "magnifyingglass", fill: Tab.memory.color) { DigWindow.show(model, app: a) }
                    .tip("What kind of memory \(a.name) holds, what it most likely means, and what to do")
            }
            if !canQuit, !canForce {
                Text("part of macOS").font(.caption).foregroundStyle(.secondary).fixedSize()
                    .tip("Not offered for quitting: the Mac depends on it")
            }
        }
    }

    private func ruleMenu(_ a: Model.MemoryApp, target: Model.MemoryApp) -> some View {
        let current = model.memoryRules.rules[target.key]
        return Menu {
            Section("Quit \(target.name) by itself when it holds over") {
                ForEach(MemoryRule.choices, id: \.self) { limit in
                    Button("\(limit >> 30) GB\(current?.limit == limit ? " (current)" : "")") { model.confirmMemoryRule(limit, for: a) }
                }
            }
            if current != nil {
                Button("No rule") {
                    Confirm.ask("Remove the auto-quit rule for \(target.name)?", "System Sentinel stops quitting it by itself when it grows.",
                                symbol: "bolt.slash.fill", tint: Tab.memory.color, points: ["It can grow as large as it likes again; you are still told about it."],
                                undo: "Pick a limit again in this menu.", button: "Remove rule") { model.setMemoryRule(nil, for: a) }
                }
            }
        } label: {
            Label(current == nil ? "Rule" : "Rule set", systemImage: "slider.horizontal.3")
                .font(.caption.weight(.semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .tip("Quit \(target.name) automatically when it holds too much memory while you are not using it")
    }

    private func pill(_ title: String, symbol: String, fill: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(fill.gradient))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 10)
            Text(t).font(.caption).foregroundStyle(.secondary)
        }
    }

    static func age(_ start: Date) -> String { MemoryLargestAge.age(start) }

    /// Each app's memory about `seconds` ago, from the timeline's top apps.
    static func bytesAgo(_ points: [MemoryHistory.Point], seconds: TimeInterval) -> [String: UInt64] {
        let t = Int(Date().timeIntervalSince1970 - seconds)
        guard let p = points.last(where: { $0.t <= t }), t - p.t <= 600 else { return [:] }
        return Dictionary(p.apps.map { ($0.key, $0.bytes) }, uniquingKeysWith: { a, _ in a })
    }
}

// MARK: Clean up

/// What can actually be done about memory from here, and what each one really frees.
private struct CleanUp: View {
    @ObservedObject var model: Model
    let memory: MemoryStatus

    /// Plain words for helpers whose names say nothing to most people, said before what quitting frees.
    static func whatItIs(_ name: String, copies: Int) -> String {
        if name == LoadFamily.simulators {
            return "Pretend iPhones and iPads that Xcode, or an AI coding session, started to run or test an app. Each one holds several GB and keeps running, unseen, until shut down. Shutting them down is safe: one starts again when an app is next run in it. "
        }
        let n = name.lowercased()
        guard n.hasSuffix("-mcp") || n.hasPrefix("mcp-") || n.contains("-mcp-") || n.hasSuffix(" mcp") else { return "" }
        let what = n.contains("chrome") || n.contains("browser") || n.contains("playwright") || n.contains("puppeteer")
            ? " It is not Chrome itself, so quitting Chrome leaves it running." : ""
        let many = copies > 2 ? " It has \(copies) processes now, a few for each session." : ""
        return "A helper (MCP server) that an AI coding tool such as Claude Code or Cursor starts for each open session, so the AI can use a tool.\(what) It runs until that session closes.\(many) Quitting it is safe: only that tool stops working in those sessions until they restart. "
    }

    var body: some View {
        let m = memory
        let up = MemoryStatus.uptime()
        Card(title: "Free up memory", symbol: "wand.and.stars", tint: Tab.memory.color) {
            if let top = model.memoryApps.max(by: { $0.outOfRAM < $1.outOfRAM }), top.outOfRAM >= 256 << 20 {
                let t = model.ruleTarget(top)
                let sims = t.name == LoadFamily.simulators
                let canQuit = sims || (t.sample.pid != getpid() && Safety.canKillManually(t.sample))
                action(symbol: sims ? "iphone.slash" : "xmark.app.fill", title: sims ? "Shut down the iOS simulators" : "Quit \(t.name)",
                       amount: gb(model.ruleBytes(t)), amountNote: top.outOfRAM >= 1 << 30 ? "\(gb(top.outOfRAM)) of it compressed or in swap" : "to free",
                       text: CleanUp.whatItIs(t.name, copies: top.pids.count) + "The most of any app outside RAM. Quitting an app frees its part of swap; only a restart empties all of it\(model.canRestart(t.pids) ? "; Restart quits it and opens it again" : ""). The rest are under Memory by app.",
                       extra: top.pids.count > 1 && !Model.isVM(top.key) ? AnyView(WhatIsRunning(model: model, app: top)) : nil,
                       button: canQuit ? AnyView(HStack(spacing: 6) {
                           if model.canRestart(t.pids) {
                               button("Restart", symbol: "arrow.clockwise", color: Tab.memory.color) {
                                   model.confirmAndPerform(.restart(pids: t.pids, name: t.name))
                               }
                           }
                           button(sims ? "Shut Down" : "Quit", symbol: "xmark.circle.fill", color: Theme.heat(100)) {
                               model.confirmAndPerform(.quit(pids: t.pids, name: t.name))
                           }
                       }) : nil)
            } else {
                action(symbol: "xmark.app.fill", title: "Quit what you are not using",
                       text: "The only thing that frees app memory and swap while the Mac runs. Use the Quit buttons under Memory by app, largest first.",
                       button: nil)
            }
            action(symbol: "doc.on.doc.fill", title: "Free cached files (purge)", amount: gb(m.cached), amountNote: "cached",
                   text: "Drops \(gb(m.cached)) of cached files from memory. Asks for your password. It does not empty swap (macOS has no command for that), and macOS refills the cache as you work, so it rarely makes the Mac faster.",
                   button: AnyView(button(model.purging ? "Purging…" : "Purge", symbol: "arrow.3.trianglepath", color: Color(hex: "#d97706")) { model.purgeCaches() }
                    .disabled(model.purging)))
            action(symbol: "restart.circle.fill", title: "Restart to clear swap", amount: gb(m.swapUsed), amountNote: "in swap",
                   text: "Empties all of swap at once; quitting apps only frees their part. \(up.map { "This Mac has been up \(Fmt.days($0)) with \(gb(m.swapUsed)) in swap." } ?? "")",
                   button: AnyView(button("Restart…", symbol: "restart", color: Tab.processes.color) { model.askToRestart() }
                    .tip("Opens macOS's own Restart dialog: nothing restarts until you confirm")))
        }
    }

    /// `amount` sits beside the title, big, so the size is seen before the words: "9.9 GB".
    private func action(symbol: String, title: String, amount: String? = nil, amountNote: String? = nil, text: String, extra: AnyView? = nil, button: AnyView?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            SymbolTile(symbol: symbol, color: Tab.memory.color, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                // One Text, so a narrow window wraps it instead of pushing the card wider.
                (Text(title).font(.callout.weight(.semibold))
                 + Text(amount.map { "  " + $0 } ?? "").font(.title3.weight(.bold)).foregroundColor(Tab.memory.color)
                 + Text(amountNote.map { "  " + $0 } ?? "").font(.callout).foregroundColor(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                Text(metrics: text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let extra { extra }
            }
            Spacer(minLength: 6)
            if let button { button }
        }
    }

    private func button(_ title: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(color.gradient))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

// MARK: What is running

/// Opens up an app's processes by what they run and where, each with its own Stop, so
/// "Python, 29 processes" becomes the three scripts behind it.
private struct WhatIsRunning: View {
    @ObservedObject var model: Model
    let app: Model.MemoryApp
    @State private var jobs: [ProcessDetail.Job]?
    @State private var devices: [Model.SimDevice]?

    /// One booted simulator: its total, and its own Shut Down.
    private func deviceRow(_ d: Model.SimDevice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(d.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                Text([d.runtime, "\(d.pids.count) processes", d.outOfRAM >= 1 << 20 ? "\(gb(d.outOfRAM)) compressed or in swap" : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Text(gb(d.bytes)).font(.callout.weight(.bold)).monospacedDigit()
            if let udid = d.udid {
                outline("Shut Down", color: Theme.heat(100)) {
                    Confirm.ask("Shut down \(d.name)?", "A pretend \(d.name) that Xcode, or an AI coding session, started to test an app.",
                                symbol: "iphone.slash", tint: Theme.heat(100),
                                points: ["Frees about \(gb(d.bytes)), \(gb(d.outOfRAM)) of it in swap.", "Apps running in it stop; anything unsaved in them is lost."],
                                undo: "Run the app from Xcode, or open it in the Simulator app, to start it again.", button: "Shut Down", destructive: true) {
                        model.shutDownSimulator(udid, name: d.name)
                        devices = devices?.filter { $0.udid != udid }
                    }
                }
                .tip("Shut down only this simulator. Asks first")
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.04)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    if app.name == LoadFamily.simulators { devices = devices == nil ? model.simulatorDevices(app.pids) : nil }
                    else { jobs = jobs == nil ? model.jobs(app.pids) : nil }
                }
            } label: {
                let open = jobs != nil || devices != nil
                Label(open ? "Hide" : "What is running?", systemImage: open ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(Tab.memory.color)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let devices {
                ForEach(devices) { d in deviceRow(d) }
            }
            if let jobs {
                ForEach(jobs.prefix(10)) { j in row(j) }
                if jobs.count > 10 {
                    Text("and \(jobs.count - 10) smaller ones").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.top, 4)
    }

    private func row(_ j: ProcessDetail.Job) -> some View {
        let stoppable = j.pids.filter { pid in pid != getpid() && (model.sample(pid: pid).map(Safety.canKillManually) ?? false) }
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(j.what).font(.caption.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text([j.folder.isEmpty ? nil : j.folder,
                      j.pids.count > 1 ? "\(j.pids.count) processes" : "pid \(j.pids[0])",
                      j.outOfRAM >= 1 << 20 ? "\(gb(j.outOfRAM)) compressed or in swap" : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                    .textSelection(.enabled)
                // A Chrome that another program started for itself (an AI agent's browser): its
                // tabs are not in your windows, and quitting that program closes it.
                if j.what.contains("Chrome"), !app.name.contains("Chrome") {
                    Text("A Chrome that \(app.name) started for itself, not your own Chrome. Quitting \(app.name) closes it.")
                        .font(.caption).foregroundStyle(Color(hex: "#d97706")).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            Text(gb(j.bytes)).font(.caption.weight(.bold)).monospacedDigit()
            if let path = j.pids.lazy.compactMap({ model.sample(pid: $0)?.path }).first {
                WhatIsIt(model: model, name: j.what, path: path)
            }
            if j.what.contains("Chrome") {
                if app.name.contains("Chrome") {
                    outline("Which tabs?", color: Tab.memory.color) {
                        model.focus = "chrome-tabs"
                        Task { await ChromeTabsStore.shared.read(model) }
                    }
                    .tip("Read Chrome's Task Manager for the tabs and add-ons in these processes, each with Close")
                }
            } else if let label = model.launchLabel(j.pids) {
                outline("Disable…", color: Theme.heat(100)) { confirmDisable(label, j) }
                    .tip("Stop this background job and keep it from starting again at login. Asks first")
            }
            if !stoppable.isEmpty {
                Button { model.confirmAndPerform(.kill(pids: stoppable, label: "Stop \(j.what)")) } label: {
                    Text(stoppable.count > 1 && j.what.contains("Renderer") ? "Stop all \(stoppable.count)" : "Stop").font(.caption.weight(.semibold)).foregroundStyle(Theme.heat(100))
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .overlay(Capsule().strokeBorder(Theme.heat(100), lineWidth: 1.2))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .tip(j.what.contains("Renderer") ? "Stops all \(stoppable.count) renderers: every tab they draw crashes. Use Which tabs? to close one tab. Asks first." : "Stop only this, not the rest of \(app.name). Asks first.")
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.04)))
    }

    private func outline(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(color)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .overlay(Capsule().strokeBorder(color, lineWidth: 1.2))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    /// Background jobs only (launch agents): turned off with launchctl, and back on the same way.
    private func confirmDisable(_ label: String, _ j: ProcessDetail.Job) {
        Confirm.ask("Disable \(j.what)?", "A background job (\(label)) that launchd starts at login and restarts if it stops.",
                    symbol: "pause.circle.fill", tint: Theme.heat(100),
                    points: ["It stops now and does not start again at login.", "The app that installed it may stop working fully, or turn it back on."],
                    undo: "To turn it back on, run in Terminal: launchctl enable gui/\(getuid())/\(label)", button: "Disable", destructive: true) {
            model.disableLaunchJob(label, name: j.what)
        }
    }
}

// MARK: Breakdown

private struct Breakdown: View {
    let memory: MemoryStatus
    @ObservedObject var model: Model
    @State private var open: Int?

    var body: some View {
        let m = memory
        let parts: [(String, UInt64, Color, String)] = [
            ("App memory", m.app, Tab.memory.color, "what apps are using"),
            ("Wired", m.wired, Color(hex: "#6366f1"), "the system's own, never moved"),
            ("Compressed", m.compressed, Color(hex: "#d97706"), "idle memory squeezed to fit"),
            ("Cached files", m.cached, Tab.battery.color, "dropped instantly when needed"),
            ("Free", m.free, Color.secondary, "not used at all"),
        ]
        let total = Double(max(m.total, 1))
        let last = model.memoryHistory.points.last
        Card(title: "Where the memory is", symbol: "chart.bar.fill", tint: Tab.memory.color) {
            GeometryReader { g in
                HStack(spacing: 1) {
                    ForEach(parts, id: \.0) { p in
                        Rectangle().fill(p.2.gradient).frame(width: max(g.size.width * Double(p.1) / total - 1, 0))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .frame(height: 14)
            VStack(spacing: 4) {
                ForEach(parts, id: \.0) { p in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(p.2).frame(width: 10, height: 10)
                        Text(p.0).font(.callout).frame(width: 110, alignment: .leading)
                        Text(p.3).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(gb(p.1)).font(.callout.weight(.semibold)).monospacedDigit()
                    }
                }
            }
            HStack(spacing: 8) {
                let ratio = m.compressed > 0 ? Double(m.compressedOriginal) / Double(m.compressed) : 0
                tileButton(0, StatTile(symbol: "arrow.down.right.and.arrow.up.left", color: Color(hex: "#d97706"),
                         value: ratio >= 1 ? String(format: "%.1f×", ratio) : "–",
                         label: ratio >= 1 ? "\(gb(m.compressedOriginal)) squeezed into \(gb(m.compressed))" : "compression",
                         explains: true, open: open == 0))
                tileButton(1, StatTile(symbol: "square.and.arrow.down.fill", color: Color(hex: "#d97706"),
                         value: last.map { String(format: "%.1f MB/s", $0.swapOut / 1_048_576) } ?? "–", label: "written to swap now",
                         explains: true, open: open == 1))
                tileButton(2, StatTile(symbol: "square.and.arrow.up.fill", color: Theme.heat(100),
                         value: last.map { String(format: "%.1f MB/s", $0.swapIn / 1_048_576) } ?? "–", label: "read back from swap now",
                         explains: true, open: open == 2))
            }
            // Click a number to read what it means, in plain words with this Mac's own figures.
            Group {
                switch open {
                case 0: Text(LocalizedStringKey(compressionText(m)))
                case 1: Text("**Written to swap:** when memory runs short even after squeezing, macOS moves memory apps are not using to a swap file on the SSD to make room. A burst now and then is fine. Steady writing means apps need more memory than this Mac has: quit a large app you are not using.")
                case 2: Text("**Read back from swap:** memory an app needs again, being fetched back from the SSD. This is the slow part: the app waits for the disk. A little now and then is fine. If it stays above about 10 MB/s, the Mac feels slow: quit a large app you are not using.")
                default: Text("Click a number above to see what it means.").foregroundStyle(.secondary)
                }
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func tileButton(_ i: Int, _ tile: StatTile) -> some View {
        Button { open = open == i ? nil : i } label: { tile }
            .buttonStyle(.plain)
            .help(open == i ? "Hide the explanation" : "What does this mean?")
    }

    private func compressionText(_ m: MemoryStatus) -> String {
        guard m.compressed > 0, m.compressedOriginal >= m.compressed else {
            return "**Compression:** nothing is compressed right now, so there was room for everything."
        }
        let ratio = Double(m.compressedOriginal) / Double(m.compressed)
        return "**\(String(format: "%.1f×", ratio)) compression:** apps had \(gb(m.compressedOriginal)) of memory they were not touching, so macOS squeezed it down to \(gb(m.compressed)), which frees \(gb(m.compressedOriginal - m.compressed)) for other work. That is normal and costs a little processor time. Only when squeezing is not enough does the Mac start using swap."
    }
}

// MARK: Guide

private struct MemoryGuide: View {
    var body: some View {
        Card(title: "How Mac memory works", symbol: "book.fill", tint: Tab.memory.color) {
            VStack(alignment: .leading, spacing: 8) {
                row("gauge.with.dots.needle.50percent", "Pressure is what matters",
                    "macOS keeps memory busy on purpose, so a full-looking bar is normal. Pressure says whether apps get what they ask for.")
                row("arrow.down.right.and.arrow.up.left", "Compression comes first",
                    "When memory runs short, macOS squeezes memory apps are not touching. That costs a little CPU and is usually unnoticeable.")
                row("externaldrive.fill", "Then swap",
                    "If squeezing is not enough, idle memory is written to a swap file on the SSD. Swap that just sits there is harmless; it empties on restart.")
                row("arrow.triangle.2.circlepath", "Reading swap back is the slow part",
                    "When apps need swapped memory back again and again (thrashing), everything waits on the disk. The fix is fewer large apps open at once.")
            }
        }
    }

    private func row(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            SymbolTile(symbol: symbol, color: Tab.memory.color, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(metrics: text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

enum MemoryLargestAge {
    static func age(_ start: Date) -> String {
        let d = Date().timeIntervalSince(start)
        if d >= 86_400 { return "\(Int(d / 86_400))d \(Int(d.truncatingRemainder(dividingBy: 86_400) / 3600))h" }
        return Insights.duration(d)
    }
}
