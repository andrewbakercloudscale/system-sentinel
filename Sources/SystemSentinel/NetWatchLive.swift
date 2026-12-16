import Charts
import SentinelCore
import SwiftUI

/// While a network check runs (and after): what every reading saw, as figures with a small graph
/// each. Connections open, new, short-lived, cut off, attempts with no answer, data each way,
/// data resent, duplicate or out-of-order data, zero windows and round trips.
struct NetWatchLive: View {
    let watch: NetWatch.Watch

    private struct Metric: Identifiable {
        let id: String
        let title: String
        let value: String
        let color: Color
        let points: [Double]
        let tip: String
    }

    var body: some View {
        let s = watch.samples
        let t = watch.totals
        let rate: (KeyPath<NetWatch.Sample, UInt64>) -> [Double] = { k in s.map { Double($0[keyPath: k]) / Double(max($0.seconds, 1)) } }
        let count: (KeyPath<NetWatch.Sample, Int>) -> [Double] = { k in s.map { Double($0[keyPath: k]) } }
        let bad = Theme.heat(100), warn = Theme.heat(70), calm = Tab.network.color
        let metrics = [
            Metric(id: "open", title: "Connections open", value: "\(t.open)", color: calm, points: count(\.open),
                   tip: "TCP connections open across every app, at each reading"),
            Metric(id: "new", title: "New connections", value: "\(t.new)", color: calm, points: count(\.new),
                   tip: "Connections opened during the check"),
            Metric(id: "short", title: "Short-lived", value: "\(t.shortLived)", color: t.shortLived > 20 ? warn : calm, points: count(\.shortLived),
                   tip: "Opened and gone within 2 seconds: many of them point to an app retrying, or a proxy or security tool refusing it"),
            Metric(id: "cut", title: "Cut off (resets)", value: "\(t.cutOff)", color: t.cutOff > 0 ? bad : calm, points: count(\.cutOff),
                   tip: "Connections that vanished while open, without the normal close: usually a reset from the server, a firewall, proxy or security tool"),
            Metric(id: "noanswer", title: "No answer", value: "\(t.noAnswer + t.connecting)", color: t.noAnswer + t.connecting > 0 ? bad : calm,
                   points: s.map { Double($0.noAnswer + $0.connecting) },
                   tip: "Connection attempts (SYN) still waiting or given up with no reply: dropped by a firewall, or the server is down"),
            Metric(id: "in", title: "Data in", value: Self.bytes(t.bytesIn), color: calm, points: rate(\.bytesIn),
                   tip: "Received over TCP during the check; the graph is per second"),
            Metric(id: "out", title: "Data out", value: Self.bytes(t.bytesOut), color: calm, points: rate(\.bytesOut),
                   tip: "Sent over TCP during the check; the graph is per second"),
            Metric(id: "resent", title: "Resent", value: Self.share(t.resent, of: t.bytesOut), color: Self.ratio(t.resent, t.bytesOut) > 0.02 ? bad : Self.ratio(t.resent, t.bytesOut) > 0.01 ? warn : calm,
                   points: rate(\.resent), tip: "Data this Mac had to send again because it was lost on the way (retransmits). Under 1% is normal"),
            Metric(id: "dupe", title: "Duplicate / out of order", value: Self.share(t.duplicates, of: t.bytesIn), color: Self.ratio(t.duplicates, t.bytesIn) > 0.02 ? warn : calm,
                   points: rate(\.duplicates), tip: "Data that arrived twice or out of order: loss or reordering on the way in"),
            Metric(id: "zero", title: "Zero window", value: "\(t.zeroWindow)", color: t.zeroWindow > 0 ? warn : calm, points: count(\.zeroWindow),
                   tip: "Open connections whose other end takes no more data right now (most at once)"),
            Metric(id: "rtt", title: "Round trip", value: t.rttMS.map { "\(Int($0)) ms" } ?? "–", color: (t.rttMS ?? 0) >= 400 ? bad : (t.rttMS ?? 0) >= 150 ? warn : calm,
                   points: s.map { $0.rttMS ?? 0 }, tip: "The middle round trip time of the open connections, as the system measures it"),
        ]
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
            ForEach(metrics) { m in tile(m) }
        }
    }

    private func tile(_ m: Metric) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(m.title).font(.callout).foregroundStyle(.secondary)
            Text(m.value).font(.title3.weight(.bold)).monospacedDigit().foregroundStyle(m.color == Tab.network.color ? .primary : m.color)
            Chart(Array(m.points.enumerated()), id: \.offset) { p in
                AreaMark(x: .value("t", p.offset), y: .value("v", p.element))
                    .foregroundStyle(m.color.opacity(0.25))
                LineMark(x: .value("t", p.offset), y: .value("v", p.element))
                    .foregroundStyle(m.color)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            .chartXAxis(.hidden).chartYAxis(.hidden)
            .chartXScale(domain: 0...max(m.points.count - 1, 1))
            .frame(height: 30)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .tip(m.tip)
    }

    static func bytes(_ b: UInt64) -> String { ReportDocument.bytes(b) }
    static func ratio(_ a: UInt64, _ b: UInt64) -> Double { b == 0 ? 0 : Double(a) / Double(b) }
    static func share(_ a: UInt64, of b: UInt64) -> String {
        a == 0 ? "0" : "\(bytes(a)) · " + String(format: "%.1f%%", ratio(a, b) * 100)
    }
}
