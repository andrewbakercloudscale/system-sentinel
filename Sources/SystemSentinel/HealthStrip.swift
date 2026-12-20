import SentinelCore
import SwiftUI

extension Model {
    /// Memory, CPU and graphics: graded now and over time, with who is behind a bad grade.
    /// Worked out at most every 30 seconds: the memory part reads a day of minutes.
    func healthScores() -> (memory: HealthScore.Verdict?, cpu: HealthScore.Verdict, gpu: HealthScore.Verdict?) {
        memo.value("healthScores", ttl: 30) {
            let now = Date()
            let c = max(cores, 1)
            let mem = memory.map { HealthScore.memory(points: memoryHistory.points, current: $0, at: now) }

            let usage = sentinel.recentUsage
            let covered = usage.coverageHourly(at: now, hours: 6)
            let minutes = zip(usage.totalHourly(at: now, hours: 6), covered).map { v, cov in cov > 0 ? v / c : nil }
            let shares = usage.summaries(at: now, hours: 6, group: Model.appKey, name: Model.appName)
                .map { HealthScore.Share(key: $0.key, name: $0.name, average: $0.average / c) }
            let cpu = HealthScore.load(what: "CPU", minutes: minutes, nowPercent: machineLoad, shares: shares, span: "6 h")

            var gpuVerdict: HealthScore.Verdict?
            if let g = gpu {
                var byApp: [String: (name: String, share: Double)] = [:]
                for (pid, share) in gpuShares {
                    guard let s = sample(pid: pid) else { continue }
                    let key = Model.appKey(s.path)
                    byApp[key, default: (Model.appName(key), 0)].share += share
                }
                gpuVerdict = HealthScore.load(what: "graphics", minutes: gpuHistory.map { Optional($0.busy) }, nowPercent: g,
                                              shares: byApp.map { .init(key: $0.key, name: $0.value.name, average: $0.value.share) }, span: "hour")
            }
            return (mem, cpu, gpuVerdict)
        }
    }
}

/// At the top of Overview, Memory and Processes: is the Mac fine now, and has it been fine
/// over the day? "Pressure: Normal" alone hid an afternoon of swapping.
struct HealthStrip: View {
    @ObservedObject var model: Model

    var body: some View {
        let s = model.healthScores()
        VStack(spacing: 6) {
            if let m = s.memory { line("Memory", symbol: "memorychip.fill", m, tab: .memory) }
            line("CPU", symbol: "cpu.fill", s.cpu, tab: .processes)
            if let g = s.gpu { line("Graphics", symbol: "square.stack.3d.down.right.fill", g, tab: nil) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
        .id("health")
    }

    private func line(_ name: String, symbol: String, _ v: HealthScore.Verdict, tab: Tab?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Label(name, systemImage: symbol).font(.callout.weight(.bold)).foregroundStyle(Self.color(v.worst)).frame(width: 104, alignment: .leading)
                chip("Now", v.now)
                chip("Last \(v.span)", v.overall)
                Spacer(minLength: 0)
                if let tab, v.worst > .ok {
                    Button { model.goTab = tab.title } label: {
                        Label("See why", systemImage: "arrow.right.circle.fill").font(.callout.weight(.semibold)).foregroundStyle(Self.color(v.worst))
                    }
                    .buttonStyle(.plain)
                    .tip("Open \(tab.title)")
                }
            }
            Text("\(v.nowText). Last \(v.span): \(v.overallText.prefix(1).lowercased() + v.overallText.dropFirst()).")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !v.culprits.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(v.culprits) { c in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "arrow.turn.down.right").font(.callout).foregroundStyle(Self.color(v.worst))
                            Text(c.name).font(.callout.weight(.semibold))
                            Text(c.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        }
                    }
                }
            }
        }
    }

    private func chip(_ label: String, _ g: HealthScore.Grade) -> some View {
        Text("\(label): \(g.label)")
            .font(.callout.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Capsule().fill(Self.color(g).gradient))
            .fixedSize()
    }

    static func color(_ g: HealthScore.Grade) -> Color {
        switch g {
        case .ok: return Color(hex: "#15803d")
        case .strained: return Color(hex: "#d97706")
        case .poor: return Theme.heat(100)
        }
    }
}
