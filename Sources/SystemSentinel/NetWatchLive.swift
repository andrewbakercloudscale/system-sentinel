import AppKit
import Charts
import SentinelCore
import SwiftUI

/// While a network check runs (and after): what every reading saw, as figures with a small graph
/// each. Connections open, new, short-lived, cut off, attempts with no answer, data each way,
/// data resent, duplicate or out-of-order data, zero windows and round trips.
struct NetWatchLive: View {
    @ObservedObject var store: NetWatchStore
    /// For the PDF: a fixed three-column grid, no buttons or pop-ups.
    var printable = false
    @State private var shown: NetWatch.Metric?
    private var watch: NetWatch.Watch { store.watch }

    private struct Metric: Identifiable {
        let id: NetWatch.Metric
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
            Metric(id: .open, title: Self.title(.open), value: "\(t.open)", color: calm, points: count(\.open),
                   tip: Self.meaning(.open)),
            Metric(id: .new, title: Self.title(.new), value: "\(t.new)", color: calm, points: count(\.new),
                   tip: Self.meaning(.new)),
            Metric(id: .shortLived, title: Self.title(.shortLived), value: "\(t.shortLived)", color: t.shortLived > 20 ? warn : calm, points: count(\.shortLived),
                   tip: Self.meaning(.shortLived)),
            Metric(id: .cutOff, title: Self.title(.cutOff), value: "\(t.cutOff)", color: t.cutOff > 0 ? bad : calm, points: count(\.cutOff),
                   tip: Self.meaning(.cutOff)),
            Metric(id: .noAnswer, title: Self.title(.noAnswer), value: "\(t.noAnswer + t.connecting)", color: t.noAnswer + t.connecting > 0 ? bad : calm,
                   points: s.map { Double($0.noAnswer + $0.connecting) },
                   tip: Self.meaning(.noAnswer)),
            Metric(id: .bytesIn, title: Self.title(.bytesIn), value: Self.bytes(t.bytesIn), color: calm, points: rate(\.bytesIn),
                   tip: Self.meaning(.bytesIn)),
            Metric(id: .bytesOut, title: Self.title(.bytesOut), value: Self.bytes(t.bytesOut), color: calm, points: rate(\.bytesOut),
                   tip: Self.meaning(.bytesOut)),
            Metric(id: .resent, title: Self.title(.resent), value: Self.share(t.resent, of: t.bytesOut), color: Self.ratio(t.resent, t.bytesOut) > 0.02 ? bad : Self.ratio(t.resent, t.bytesOut) > 0.01 ? warn : calm,
                   points: rate(\.resent), tip: Self.meaning(.resent)),
            Metric(id: .duplicates, title: Self.title(.duplicates), value: Self.share(t.duplicates, of: t.bytesIn), color: Self.ratio(t.duplicates, t.bytesIn) > 0.02 ? warn : calm,
                   points: rate(\.duplicates), tip: Self.meaning(.duplicates)),
            Metric(id: .zeroWindow, title: Self.title(.zeroWindow), value: "\(t.zeroWindow)", color: t.zeroWindow > 0 ? warn : calm, points: count(\.zeroWindow),
                   tip: Self.meaning(.zeroWindow)),
            Metric(id: .rtt, title: Self.title(.rtt), value: t.rttMS.map { "\(Int($0)) ms" } ?? "–", color: (t.rttMS ?? 0) >= 400 ? bad : (t.rttMS ?? 0) >= 150 ? warn : calm,
                   points: s.map { $0.rttMS ?? 0 }, tip: Self.meaning(.rtt)),
            Metric(id: .fragments, title: Self.title(.fragments), value: Self.fragmentValue(t.fragments),
                   color: t.fragments.lost > 0 || t.fragments.tooBig > 0 ? bad : t.fragments.any > 0 ? warn : calm,
                   points: s.map { Double($0.fragments.any &+ $0.fragments.lost) }, tip: Self.meaning(.fragments)),
        ]
        if printable {
            // Four across, filling the page width.
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(Array(stride(from: 0, to: metrics.count, by: 4)), id: \.self) { i in
                    GridRow {
                        ForEach(metrics[i..<min(i + 4, metrics.count)]) { m in tileBody(m).frame(maxWidth: .infinity) }
                    }
                }
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
                ForEach(metrics) { m in tile(m) }
            }
        }
    }

    private func tile(_ m: Metric) -> some View {
        Button { shown = m.id } label: { tileBody(m) }
            .buttonStyle(.plain)
            // Only a click opens a table: never the keyboard (Space or Return with the tile focused).
            .focusable(false)
            // The tip goes on the button, not inside its label: its tap gesture inside the
            // label swallowed the click, so no tile opened.
            .tip(m.tip + ". Click for the connections behind it.")
            .popover(isPresented: Binding(get: { shown == m.id }, set: { if !$0 { shown = nil } }), arrowEdge: .bottom) {
                NetWatchDetails(store: store, metric: m.id, title: m.title, meaning: m.tip, color: m.color)
            }
    }

    private func tileBody(_ m: Metric) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(m.title).font(.callout).foregroundStyle(.secondary).lineLimit(printable ? 1 : nil).minimumScaleFactor(0.7)
                Spacer()
                if !printable { Image(systemName: "tablecells").font(.callout).foregroundStyle(Tab.network.color) }
            }
            Text(m.value).font(printable ? .headline : .title3.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7).monospacedDigit().foregroundStyle(m.color == Tab.network.color ? .primary : m.color)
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
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(shown == m.id ? 0.12 : 0.06)))
        .contentShape(Rectangle())
    }

    /// Each graph's name, also the heading of its table in the report.
    static func title(_ m: NetWatch.Metric) -> String {
        switch m {
        case .open: "Connections open"
        case .new: "New connections"
        case .shortLived: "Short-lived"
        case .cutOff: "Cut off (resets)"
        case .noAnswer: "No answer"
        case .bytesIn: "Data in"
        case .bytesOut: "Data out"
        case .resent: "Resent"
        case .duplicates: "Duplicate / out of order"
        case .zeroWindow: "Zero window"
        case .rtt: "Round trip"
        case .fragments: "Fragmentation"
        }
    }

    /// What each graph counts, for its tip and the report.
    static func meaning(_ m: NetWatch.Metric) -> String {
        switch m {
        case .open: "TCP connections open across every app, at each reading"
        case .new: "Connections opened during the check"
        case .shortLived: "Opened and gone within 2 seconds: many of them point to an app retrying, or a proxy or security tool refusing it"
        case .cutOff: "Connections that vanished while open, without the normal close: usually a reset from the server, a firewall, proxy or security tool"
        case .noAnswer: "Connection attempts (SYN) still waiting or given up with no reply: dropped by a firewall, or the server is down"
        case .bytesIn: "Received over TCP during the check; the graph is per second"
        case .bytesOut: "Sent over TCP during the check; the graph is per second"
        case .resent: "Data this Mac had to send again because it was lost on the way (retransmits). Under 1% is normal"
        case .duplicates: "Data that arrived twice or out of order: loss or reordering on the way in"
        case .zeroWindow: "Open connections whose other end takes no more data right now (most at once)"
        case .rtt: "The middle round trip time of the open connections, as the system measures it"
        case .fragments: "IP packets split into pieces, for the whole Mac: pieces received, pieces lost before the packet could be rebuilt, packets this Mac split, and packets too big to send unsplit. Lost pieces or too-big packets point to a packet size (MTU) problem, often a VPN or tunnel"
        }
    }

    static func bytes(_ b: UInt64) -> String { ReportDocument.bytes(b) }

    static func fragmentValue(_ f: NetWatch.Fragments) -> String {
        if f.any == 0 && f.lost == 0 { return "None" }
        var parts = ["\(f.received &+ f.made) split"]
        if f.lost > 0 { parts.append("\(f.lost) lost") }
        if f.tooBig > 0 { parts.append("\(f.tooBig) too big") }
        return parts.joined(separator: " · ")
    }
    static func ratio(_ a: UInt64, _ b: UInt64) -> Double { b == 0 ? 0 : Double(a) / Double(b) }
    static func share(_ a: UInt64, of b: UInt64) -> String {
        a == 0 ? "0" : "\(bytes(a)) · " + String(format: "%.1f%%", ratio(a, b) * 100)
    }
}

/// The connections behind one graph: which app, which server, which port, and the figures that put it there.
struct NetWatchDetails: View {
    @ObservedObject var store: NetWatchStore
    let metric: NetWatch.Metric
    let title: String
    let meaning: String
    let color: Color
    @Environment(\.dismiss) private var dismiss
    private var f: NetTableFormat { NetTableFormat(store: store, metric: metric) }

    /// One row, with each column's value ready to sort by.
    private struct Line: Identifiable {
        let id: String
        let conn: NetWatch.Conn
        let isNew: Bool
        let rank: Int
        let app: String
        let figure: Double
        let server: String
        let owner: String
        let port: Int
        let localPort: Int
        let state: String
        let opened: Date
        let received: UInt64
        let sent: UInt64
        let rtt: Double
    }

    /// Most relevant first (the order the graph's list comes in) until a column is clicked.
    @State private var order = [KeyPathComparator(\Line.rank)]

    var body: some View {
        let conns = store.watch.details(metric)
                let lines = conns.prefix(500).enumerated().map { i, c in
            let isNew = f.isNew(c)
            return Line(id: c.first.key, conn: c, isNew: isNew, rank: i, app: f.app(c), figure: f.figureValue(c, isNew: isNew),
                        server: f.server(c), owner: f.owner(c), port: c.first.remotePort, localPort: c.first.localPort, state: f.state(c),
                        opened: isNew ? c.firstAt : .distantPast, received: c.received(new: isNew), sent: c.sent(new: isNew),
                        rtt: c.last.rttMS ?? c.worstRTT ?? -1)
        }.sorted(using: order)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title3.weight(.bold)).foregroundStyle(color == Tab.network.color ? .primary : color)
                Text("\(conns.count) connection\(conns.count == 1 ? "" : "s")").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if order.first?.keyPath != \Line.rank {
                    RowButton(title: "Most relevant first", symbol: "arrow.up.arrow.down", color: Theme.trends) { order = [KeyPathComparator(\Line.rank)] }
                }
                RowButton(title: "Copy table", symbol: "doc.on.doc", color: Tab.network.color) { copy(lines) }
                RowButton(title: "Close", symbol: "xmark", color: Theme.heat(100), filled: true) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .tip("Close this table (Esc)")
            }
            Text(meaning).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if metric == .fragments {
                let facts = NetTableFormat.fragmentFacts(store)
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                    ForEach(Array(facts.counts.enumerated()), id: \.offset) { _, kv in
                        GridRow { Text(kv.0).font(.callout); Text(kv.1).font(.callout.weight(.semibold)).monospacedDigit() }
                    }
                }
                .padding(.vertical, 6)
                ForEach(Array(facts.capture.enumerated()), id: \.offset) { _, l in Text(l).font(.callout).textSelection(.enabled) }
                Text("These counters are for the whole Mac, so there is no list of connections. The Network tab's Quality card also tests the largest packet that gets through in one piece every 3 minutes.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if lines.isEmpty {
                Text("No connections behind this graph yet.").font(.callout).padding(.vertical, 20)
            } else {
                Table(lines, sortOrder: $order) {
                    TableColumn("Application", value: \.app) { l in Text(l.app).help(f.program(l.conn)) }.width(min: 120, ideal: 170)
                    TableColumn(f.figureTitle, value: \.figure) { l in Text(f.figure(l.conn, isNew: l.isNew)).monospacedDigit().foregroundStyle(color == Tab.network.color ? .primary : color) }.width(min: 70, ideal: 90)
                    TableColumn("Server", value: \.server) { l in Text(l.server).textSelection(.enabled) }.width(min: 140, ideal: 240)
                    TableColumn("Network owner", value: \.owner) { l in Text(l.owner) }.width(min: 100, ideal: 170)
                    TableColumn("Port", value: \.port) { l in Text(f.port(l.conn)) }.width(min: 60, ideal: 90)
                    TableColumn("Local port", value: \.localPort) { l in Text("\(l.localPort)").monospacedDigit() }.width(min: 50, ideal: 70)
                    TableColumn("State", value: \.state) { l in Text(l.state) }.width(min: 70, ideal: 100)
                    TableColumn("Opened", value: \.opened) { l in Text(l.isNew ? NetTableFormat.clock.string(from: l.opened) : "before the check").monospacedDigit() }.width(min: 70, ideal: 100)
                    TableColumn("Data in / out", value: \.received) { l in Text("\(NetWatchLive.bytes(l.received)) / \(NetWatchLive.bytes(l.sent))").monospacedDigit() }.width(min: 90, ideal: 130)
                    TableColumn("Round trip", value: \.rtt) { l in Text(f.rtt(l.conn)).monospacedDigit() }.width(min: 60, ideal: 80)
                }
                .frame(minHeight: 260)
                if conns.count > lines.count { Text("Showing the first \(lines.count).").font(.callout).foregroundStyle(.secondary) }
            }
        }
        .padding(14)
        .frame(width: 1180, height: 520, alignment: .topLeading)
        .onAppear { store.explain(conns) }
    }

    private func copy(_ lines: [Line]) {
        var s = ["Application", "Program", f.figureTitle, "Server", "Server name", "Network owner", "Port", "Local port", "State", "Opened", "Data in", "Data out", "Round trip"].joined(separator: "\t") + "\n"
        for l in lines {
            let c = l.conn
            s += [f.app(c), f.program(c), f.figure(l.conn, isNew: l.isNew), c.first.remoteHost, store.names[c.first.remoteHost] ?? "", f.owner(c), f.port(c), "\(c.first.localPort)",
                  f.state(c), l.isNew ? NetTableFormat.clock.string(from: c.firstAt) : "before the check",
                  NetWatchLive.bytes(c.received(new: l.isNew)), NetWatchLive.bytes(c.sent(new: l.isNew)), f.rtt(c)].joined(separator: "\t") + "\n"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

/// How each column of a graph's table reads: shared by the table on screen and the report.
@MainActor
struct NetTableFormat {
    let store: NetWatchStore
    let metric: NetWatch.Metric

    func isNew(_ c: NetWatch.Conn) -> Bool { store.watch.started.map { c.firstAt > $0 } ?? false }
    func opened(_ c: NetWatch.Conn) -> String { isNew(c) ? Self.clock.string(from: c.firstAt) : "before the check" }

    static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    var figureTitle: String {
        switch metric {
        case .open, .new: "Lasted"
        case .shortLived: "Lasted"
        case .cutOff: "Cut off at"
        case .noAnswer: "Waited"
        case .bytesIn: "Received"
        case .bytesOut: "Sent"
        case .resent: "Resent"
        case .duplicates: "Duplicate"
        case .zeroWindow: "Zero window"
        case .rtt: "Worst trip"
        case .fragments: "Fragments"
        }
    }

    func figure(_ c: NetWatch.Conn, isNew: Bool) -> String {
        switch metric {
        case .open, .new, .shortLived: return Self.lasted(c.lastAt.timeIntervalSince(c.firstAt), ongoing: c.last.state != "Gone")
        case .cutOff: return Self.clock.string(from: c.lastAt)
        case .noAnswer: return "\(max(c.synSeconds, 1)) s"
        case .bytesIn: return NetWatchLive.bytes(c.received(new: isNew))
        case .bytesOut: return NetWatchLive.bytes(c.sent(new: isNew))
        case .resent: return NetWatchLive.bytes(c.resent) + (c.sent > 0 ? String(format: " · %.1f%%", Double(c.resent) / Double(c.sent) * 100) : "")
        case .duplicates: return NetWatchLive.bytes(c.duplicates)
        case .zeroWindow: return "\(c.zeroWindowSeconds) s"
        case .rtt: return c.worstRTT.map { "\(Int($0)) ms" } ?? "–"
        case .fragments: return "–"
        }
    }

    /// The figure column as a number, for sorting.
    func figureValue(_ c: NetWatch.Conn, isNew: Bool) -> Double {
        switch metric {
        case .open, .new, .shortLived: return c.lastAt.timeIntervalSince(c.firstAt)
        case .cutOff: return c.lastAt.timeIntervalSince1970
        case .noAnswer: return Double(c.synSeconds)
        case .bytesIn: return Double(c.received(new: isNew))
        case .bytesOut: return Double(c.sent(new: isNew))
        case .resent: return Double(c.resent)
        case .duplicates: return Double(c.duplicates)
        case .zeroWindow: return Double(c.zeroWindowSeconds)
        case .rtt: return c.worstRTT ?? 0
        case .fragments: return 0
        }
    }

    /// Fragmentation is counted for the whole Mac, not per connection: its "table" is the counts,
    /// then what the packet capture saw about packets too big for the path.
    static func fragmentFacts(_ store: NetWatchStore) -> (counts: [(String, String)], capture: [String]) {
        let f = store.watch.totals.fragments
        let counts = [("Fragments received", "\(f.received)"), ("Lost before the packet was rebuilt", "\(f.lost)"),
                      ("Packets this Mac split to send", "\(f.made)"), ("Too big to send unsplit (do-not-fragment)", "\(f.tooBig)")]
        var seen: [String] = []
        for flow in store.capture?.flows ?? [] {
            for i in flow.icmp where i.localizedCaseInsensitiveContains("frag") || i.localizedCaseInsensitiveContains("too big") {
                seen.append("\(flow.process) → \(flow.host): \(i)")
            }
        }
        let note = store.capturing ? (seen.isEmpty ? ["The packet capture saw no \"fragmentation needed\" or \"packet too big\" replies."] : seen)
                                   : ["A Full check also lists \"fragmentation needed\" and \"packet too big\" replies from the network, with the server they were about."]
        return (counts, note)
    }

    static func lasted(_ t: TimeInterval, ongoing: Bool) -> String {
        let s = Int(t.rounded())
        let v = s < 60 ? "\(s) s" : "\(s / 60) min \(s % 60) s"
        return ongoing ? v + "+" : v
    }

    func app(_ c: NetWatch.Conn) -> String {
        guard let p = store.programs[c.first.pid] else { return c.first.process }
        return p.app ?? p.program
    }

    func program(_ c: NetWatch.Conn) -> String {
        let p = store.programs[c.first.pid]
        return "\(p?.program ?? c.first.process), pid \(c.first.pid)"
    }

    func server(_ c: NetWatch.Conn) -> String {
        let h = c.first.remoteHost
        return store.names[h].map { "\(h)  \($0)" } ?? h
    }

    func owner(_ c: NetWatch.Conn) -> String {
        guard let o = store.owners[c.first.remoteHost] else { return DNSMap.isPrivate(c.first.remoteHost) ? "Local network" : "–" }
        return o.label + (o.country.isEmpty ? "" : " (\(o.country))")
    }

    func port(_ c: NetWatch.Conn) -> String {
        let p = c.first.remotePort
        return NetWatch.service(port: p).map { "\(p) \($0)" } ?? "\(p)"
    }

    func state(_ c: NetWatch.Conn) -> String {
        if c.vanishedOpen { return "Cut off" }
        if c.vanishedConnecting { return "No answer" }
        switch c.last.state {
        case "Gone": return "Closed"
        case "Established": return "Open"
        case "SynSent": return "Connecting"
        default: return c.last.state
        }
    }

    func rtt(_ c: NetWatch.Conn) -> String {
        guard let r = c.last.rttMS ?? c.worstRTT else { return "–" }
        return "\(Int(r)) ms"
    }

}

/// Every graph's table, as fixed-width text for the report (and so the PDF): all the
/// connections behind each graph, with the same columns as on screen.
@MainActor
enum NetTableText {
    static let heading = "CONNECTIONS BEHIND EACH GRAPH"

    static func all(_ store: NetWatchStore) -> String {
        var out = "\n\n\(heading)\n" + String(repeating: "=", count: heading.count) + "\n"
        out += "The same tables as clicking each graph in the app, most relevant first.\n"
        for m in NetWatch.Metric.allCases { out += "\n" + table(store, m) }
        return out
    }

    private static func cell(_ s: String, _ w: Int) -> String {
        let t = s.count > w ? String(s.prefix(w - 1)) + "…" : s
        return t.padding(toLength: w, withPad: " ", startingAt: 0)
    }

    static func table(_ store: NetWatchStore, _ m: NetWatch.Metric) -> String {
        let f = NetTableFormat(store: store, metric: m)
        let conns = store.watch.details(m)
        let title = "\(NetWatchLive.title(m)): \(conns.count) connection\(conns.count == 1 ? "" : "s")"
        if m == .fragments {
            let facts = NetTableFormat.fragmentFacts(store)
            let h = NetWatchLive.title(m) + " (whole Mac)"
            var out = h + "\n" + String(repeating: "-", count: h.count) + "\n" + NetWatchLive.meaning(m) + ".\n"
            for (k, v) in facts.counts { out += cell(k, 44) + " " + v + "\n" }
            for l in facts.capture { out += l + "\n" }
            return out
        }
        var out = title + "\n" + String(repeating: "-", count: title.count) + "\n" + NetWatchLive.meaning(m) + ".\n"
        guard !conns.isEmpty else { return out + "None.\n" }
        let widths = [24, 13, 44, 30, 11, 6, 10, 17, 21, 9]
        let head = ["Application", f.figureTitle, "Server", "Network owner", "Port", "Local", "State", "Opened", "Data in / out", "Round trip"]
        func row(_ cols: [String]) -> String {
            zip(cols, widths).map { cell($0, $1) }.joined(separator: " ").trimmingCharacters(in: .whitespaces) + "\n"
        }
        out += row(head)
        for c in conns.prefix(500) {
            let new = f.isNew(c)
            out += row([f.app(c), f.figure(c, isNew: new), f.server(c), f.owner(c), f.port(c), "\(c.first.localPort)", f.state(c),
                        f.opened(c), "\(NetWatchLive.bytes(c.received(new: new))) / \(NetWatchLive.bytes(c.sent(new: new)))", f.rtt(c)])
        }
        if conns.count > 500 { out += "… and \(conns.count - 500) more.\n" }
        return out
    }
}
