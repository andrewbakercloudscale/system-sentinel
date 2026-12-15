import SentinelCore
import SwiftUI

/// The experience score of a fleet report, overall and per resource, scored the way the fleet
/// console scores it (ExperienceScore). Shown on Overview and in the fleet report window.
struct ExperienceCard: View {
    let report: FleetReport
    /// "the last 2 minute report" or "this window so far".
    let source: String

    var body: some View {
        let s = ExperienceScore(report)
        Card(title: "Experience score", symbol: "gauge.with.dots.needle.67percent", tint: Tab.overview.color,
             trailing: AnyView(Text("\(Int(s.overall.rounded()))")
                .font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Self.color(s.overall))
                .tip("Overall: 100 less the points lost to memory, processor, heat, Wi-Fi, network and name lookups. 85 and up is good, 70 to 84 fair, under 70 struggling."))) {
            HStack(spacing: 8) {
                tile("Memory", "memorychip.fill", s.memory, "Memory short: time at critical pressure and memory read back from swap.")
                tile("Processor", "cpu.fill", s.processor, "Processor flat out (95% of the time over 85% busy) and time running hot.")
                tile("Network", "network", s.network, "Wi-Fi signal, the router, the internet path beyond it, and name lookups (DNS).")
                tile("Storage", "internaldrive.fill", s.storage,
                     "Free space: 20% free or more scores 100, 2% scores 0. At most 50 when the disk will be full within 30 days.")
            }
            Text(Self.summary(s, source: source, report: report))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tile(_ name: String, _ symbol: String, _ score: Double?, _ tip: String) -> some View {
        let color = score.map(Self.color) ?? .secondary
        return HStack(spacing: 8) {
            SymbolTile(symbol: symbol, color: color, size: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(score.map { "\(Int($0.rounded()))" } ?? "–")
                    .font(.system(size: 18, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(color)
                Text(name).font(.callout.weight(.semibold))
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.09)))
        .tip(tip)
    }

    static func color(_ score: Double) -> Color {
        switch ExperienceScore.band(score) {
        case .good: return Color(hex: "#16a34a")
        case .warn: return Color(hex: "#d97706")
        case .bad: return Color(hex: "#dc2626")
        }
    }

    /// Where the numbers come from, and what cost the most points.
    static func summary(_ s: ExperienceScore, source: String, report: FleetReport) -> String {
        let causes: [(String, Double)] = [("memory", s.mem), ("processor", s.cpu), ("heat", s.heat), ("Wi-Fi signal", s.wifi),
                                          ("office network", s.lan), ("internet", s.net), ("name lookups", s.dns)]
        let when = "\(FleetView.time(report.from))–\(FleetView.time(report.to))"
        let worst = causes.filter { $0.1 >= 1 }.sorted { $0.1 > $1.1 }
        let why = worst.isEmpty ? "Nothing got in the way."
            : "Points lost: " + worst.prefix(3).map { "\($0.0) \(Int($0.1.rounded()))" }.joined(separator: ", ") + "."
        return "From \(source) (\(when)), scored as the fleet console scores it. \(why)"
    }
}

/// On Overview: the last full report while it is recent, otherwise the window so far.
struct OverviewExperience: View {
    @ObservedObject var model: Model
    @ObservedObject var store: FleetStore

    var body: some View {
        if let last = store.last, Date().timeIntervalSince(last.to) < 3 * Fleet.window {
            ExperienceCard(report: last, source: "the last 2 minute report")
        } else if let draft = store.draft(model) {
            ExperienceCard(report: draft, source: "this window so far")
        }
    }
}
