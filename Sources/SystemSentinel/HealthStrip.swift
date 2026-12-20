import SentinelCore
import SwiftUI

extension Model {
    /// Memory, CPU and graphics as scores out of 100 for `span`, with who is behind each.
    /// Worked out at most every 30 seconds per span: the longer spans read a month of minutes.
    func healthRings(_ span: HealthScore.Span) -> (memory: HealthScore.Ring?, cpu: HealthScore.Ring, gpu: HealthScore.Ring?) {
        memo.value("healthRings-\(span.rawValue)", ttl: 30) {
            let now = Date()
            let c = max(cores, 1)
            let mem = memory.map {
                HealthScore.memoryRing(points: memoryHistory.points, current: $0, span: span,
                                       nowApps: memoryApps.map { .init(key: $0.key, name: $0.name, bytes: $0.bytes, outOfRAM: $0.outOfRAM) },
                                       at: now)
            }

            // An hour counts when the app was running for at least 10 minutes of it.
            func hourly(_ values: [Double], _ coverage: [Double], scale: Double) -> [Double?] {
                zip(values, coverage).map { v, cov in cov >= 600 ? v / scale : nil }
            }
            let cpuShares: [HealthScore.Share]
            let cpuHourly: [Double?]
            if span == .now {
                cpuShares = sentinel.recentUsage.summaries(at: now, buckets: 5, group: Model.appKey, name: Model.appName)
                    .map { .init(key: $0.key, name: $0.name, average: $0.average / c) }
                cpuHourly = []
            } else {
                let u = sentinel.dailyUsage
                cpuShares = u.summaries(at: now, hours: span.hours, group: Model.appKey, name: Model.appName)
                    .map { .init(key: $0.key, name: $0.name, average: $0.average / c) }
                cpuHourly = hourly(u.totalHourly(at: now, hours: span.hours), u.coverageHourly(at: now, hours: span.hours), scale: c)
            }
            let cpu = HealthScore.loadRing(what: "CPU", span: span, nowPercent: machineLoad, hourly: cpuHourly, shares: cpuShares)

            var gpuRing: HealthScore.Ring?
            if let g = gpu {
                let shares: [HealthScore.Share]
                var gHourly: [Double?] = []
                if span == .now {
                    shares = gpuApps.map { .init(key: $0.key, name: $0.name, average: $0.cpu) }
                } else {
                    shares = gpuUsage.summaries(at: now, hours: span.hours, name: Model.appName)
                        .filter { $0.key != DailyUsage.gpuBusyKey }
                        .map { .init(key: $0.key, name: Model.memoryName($0.key), average: $0.average) }
                    gHourly = hourly(gpuUsage.hourly(for: DailyUsage.gpuBusyKey, at: now, hours: span.hours),
                                     gpuUsage.coverageHourly(at: now, hours: span.hours), scale: 1)
                }
                gpuRing = HealthScore.loadRing(what: "graphics", span: span, nowPercent: g, hourly: gHourly, shares: shares)
            }
            return (mem, cpu, gpuRing)
        }
    }
}

/// At the top of Overview, Memory and Processes: a score out of 100 for memory, CPU and
/// graphics, now or over 24 hours, 7 or 30 days. Click a ring for what is behind it.
/// "Pressure: Normal" alone hid an afternoon of swapping.
struct HealthStrip: View {
    @ObservedObject var model: Model
    @State private var span: HealthScore.Span = .now
    @State private var open: String?
    @State private var hover: String?
    @State private var showTabs = false

    private struct Item: Identifiable {
        let id: String
        let symbol: String
        let ring: HealthScore.Ring
        let tab: Tab?
    }

    var body: some View {
        let s = model.healthRings(span)
        let items = [s.memory.map { Item(id: "Memory", symbol: "memorychip.fill", ring: $0, tab: .memory) },
                     Item(id: "CPU", symbol: "cpu.fill", ring: s.cpu, tab: .processes),
                     s.gpu.map { Item(id: "Graphics", symbol: "square.stack.3d.down.right.fill", ring: $0, tab: nil) }]
            .compactMap { $0 }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Health Score").font(.headline)
                Spacer(minLength: 0)
                Picker("", selection: $span) {
                    ForEach(HealthScore.Span.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .tip("Score now, or over the last 24 hours, 7 days or 30 days")
            }
            HStack(spacing: 0) {
                ForEach(items) { item in
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { open = open == item.id ? nil : item.id }
                    } label: { ring(item) }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        hover = inside ? item.id : (hover == item.id ? nil : hover)
                        if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                    }
                    .frame(maxWidth: .infinity)
                    .tip(open == item.id ? "Hide the details" : "What is behind the \(item.id) score")
                }
            }
            if let id = open, let item = items.first(where: { $0.id == id }) {
                details(item)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
        .id("health")
    }

    private func ring(_ item: Item) -> some View {
        let r = item.ring
        let color = r.score == nil ? Color.secondary : Self.color(r.grade)
        return VStack(spacing: 6) {
            ZStack {
                Circle().stroke(color.opacity(0.22), lineWidth: 8)
                Circle().trim(from: 0, to: CGFloat(r.score ?? 0) / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(r.score.map(String.init) ?? "–")
                    .font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
            }
            .frame(width: 72, height: 72)
            HStack(spacing: 4) {
                Image(systemName: item.symbol)
                Text(item.id)
            }
            .font(.callout.weight(.semibold))
            .frame(height: 18)
            Text(r.score == nil ? "No data yet" : r.grade.label)
                .font(.callout.weight(.semibold)).foregroundStyle(color)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(color.opacity(hover == item.id ? 0.14 : open == item.id ? 0.08 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(color.opacity(hover == item.id ? 0.55 : 0), lineWidth: 1.5))
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.12), value: hover)
    }

    private func details(_ item: Item) -> some View {
        let r = item.ring
        let color = Self.color(r.grade)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(item.id), \(span == .now ? "now" : "last \(span.label)")\(r.score.map { ": \($0) of 100" } ?? "")")
                    .font(.callout.weight(.bold)).foregroundStyle(color)
                Spacer(minLength: 0)
                if let tab = item.tab {
                    Button { model.goTab = tab.title } label: {
                        Label("Open \(tab.title)", systemImage: "arrow.right.circle.fill").font(.callout.weight(.semibold)).foregroundStyle(color)
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(r.summary.hasSuffix(".") ? r.summary : r.summary + ".")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !r.culprits.isEmpty {
                Text(r.grade > .ok ? "Most of it:" : "Using the most:").font(.callout.weight(.semibold)).padding(.top, 2)
                ForEach(r.culprits) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "arrow.turn.down.right").font(.callout).foregroundStyle(color)
                        Text(c.name).font(.callout.weight(.semibold))
                        Text(c.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
            }
            if item.id == "Memory", ChromeTabs.isRunning, r.culprits.contains(where: { $0.name.contains("Chrome") }) || model.memoryApps.contains(where: { $0.name.contains("Chrome") && $0.bytes >= 1 << 30 }) {
                Button { withAnimation(.easeOut(duration: 0.15)) { showTabs.toggle() } } label: {
                    Label(showTabs ? "Hide Chrome's tabs" : "Which Chrome tabs?", systemImage: showTabs ? "chevron.up.circle.fill" : "rectangle.on.rectangle")
                        .font(.callout.weight(.semibold)).foregroundStyle(color)
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .tip("Every tab in every Chrome, the heavy ones first, with Show, Sleep and Close")
                if showTabs { ChromeHeavyTabs(model: model).padding(.top, 2) }
            }
            Text("Scores are out of 100: 80 and up is OK, 50 to 79 Strained, under 50 Poor.")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9).fill(Self.color(r.grade).opacity(0.08)))
    }

    static func color(_ g: HealthScore.Grade) -> Color {
        switch g {
        case .ok: return Color(light: "#15803d", dark: "#4ade80")
        case .strained: return Color(light: "#c2410c", dark: "#fb923c")
        case .poor: return Theme.heat(100)
        }
    }
}
