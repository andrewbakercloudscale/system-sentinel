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
            Metric(id: .open, title: "Connections open", value: "\(t.open)", color: calm, points: count(\.open),
                   tip: "TCP connections open across every app, at each reading"),
            Metric(id: .new, title: "New connections", value: "\(t.new)", color: calm, points: count(\.new),
                   tip: "Connections opened during the check"),
            Metric(id: .shortLived, title: "Short-lived", value: "\(t.shortLived)", color: t.shortLived > 20 ? warn : calm, points: count(\.shortLived),
                   tip: "Opened and gone within 2 seconds: many of them point to an app retrying, or a proxy or security tool refusing it"),
            Metric(id: .cutOff, title: "Cut off (resets)", value: "\(t.cutOff)", color: t.cutOff > 0 ? bad : calm, points: count(\.cutOff),
                   tip: "Connections that vanished while open, without the normal close: usually a reset from the server, a firewall, proxy or security tool"),
            Metric(id: .noAnswer, title: "No answer", value: "\(t.noAnswer + t.connecting)", color: t.noAnswer + t.connecting > 0 ? bad : calm,
                   points: s.map { Double($0.noAnswer + $0.connecting) },
                   tip: "Connection attempts (SYN) still waiting or given up with no reply: dropped by a firewall, or the server is down"),
            Metric(id: .bytesIn, title: "Data in", value: Self.bytes(t.bytesIn), color: calm, points: rate(\.bytesIn),
                   tip: "Received over TCP during the check; the graph is per second"),
            Metric(id: .bytesOut, title: "Data out", value: Self.bytes(t.bytesOut), color: calm, points: rate(\.bytesOut),
                   tip: "Sent over TCP during the check; the graph is per second"),
            Metric(id: .resent, title: "Resent", value: Self.share(t.resent, of: t.bytesOut), color: Self.ratio(t.resent, t.bytesOut) > 0.02 ? bad : Self.ratio(t.resent, t.bytesOut) > 0.01 ? warn : calm,
                   points: rate(\.resent), tip: "Data this Mac had to send again because it was lost on the way (retransmits). Under 1% is normal"),
            Metric(id: .duplicates, title: "Duplicate / out of order", value: Self.share(t.duplicates, of: t.bytesIn), color: Self.ratio(t.duplicates, t.bytesIn) > 0.02 ? warn : calm,
                   points: rate(\.duplicates), tip: "Data that arrived twice or out of order: loss or reordering on the way in"),
            Metric(id: .zeroWindow, title: "Zero window", value: "\(t.zeroWindow)", color: t.zeroWindow > 0 ? warn : calm, points: count(\.zeroWindow),
                   tip: "Open connections whose other end takes no more data right now (most at once)"),
            Metric(id: .rtt, title: "Round trip", value: t.rttMS.map { "\(Int($0)) ms" } ?? "–", color: (t.rttMS ?? 0) >= 400 ? bad : (t.rttMS ?? 0) >= 150 ? warn : calm,
                   points: s.map { $0.rttMS ?? 0 }, tip: "The middle round trip time of the open connections, as the system measures it"),
        ]
        if printable {
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(Array(stride(from: 0, to: metrics.count, by: 3)), id: \.self) { i in
                    GridRow {
                        ForEach(metrics[i..<min(i + 3, metrics.count)]) { m in tileBody(m) }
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
                Text(m.title).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if !printable { Image(systemName: "tablecells").font(.callout).foregroundStyle(Tab.network.color) }
            }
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
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(shown == m.id ? 0.12 : 0.06)))
        .contentShape(Rectangle())
    }

    static func bytes(_ b: UInt64) -> String { ReportDocument.bytes(b) }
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
        let started = store.watch.started
        let lines = conns.prefix(500).enumerated().map { i, c in
            let isNew = started.map { c.firstAt > $0 } ?? false
            return Line(id: c.first.key, conn: c, isNew: isNew, rank: i, app: app(c), figure: figureValue(c, isNew: isNew),
                        server: server(c), owner: owner(c), port: c.first.remotePort, localPort: c.first.localPort, state: state(c),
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
            if lines.isEmpty {
                Text("No connections behind this graph yet.").font(.callout).padding(.vertical, 20)
            } else {
                Table(lines, sortOrder: $order) {
                    TableColumn("Application", value: \.app) { l in Text(l.app).help(program(l.conn)) }.width(min: 120, ideal: 170)
                    TableColumn(figureTitle, value: \.figure) { l in Text(figure(l)).monospacedDigit().foregroundStyle(color == Tab.network.color ? .primary : color) }.width(min: 70, ideal: 90)
                    TableColumn("Server", value: \.server) { l in Text(l.server).textSelection(.enabled) }.width(min: 140, ideal: 240)
                    TableColumn("Network owner", value: \.owner) { l in Text(l.owner) }.width(min: 100, ideal: 170)
                    TableColumn("Port", value: \.port) { l in Text(port(l.conn)) }.width(min: 60, ideal: 90)
                    TableColumn("Local port", value: \.localPort) { l in Text("\(l.localPort)").monospacedDigit() }.width(min: 50, ideal: 70)
                    TableColumn("State", value: \.state) { l in Text(l.state) }.width(min: 70, ideal: 100)
                    TableColumn("Opened", value: \.opened) { l in Text(l.isNew ? Self.clock.string(from: l.opened) : "before the check").monospacedDigit() }.width(min: 70, ideal: 100)
                    TableColumn("Data in / out", value: \.received) { l in Text("\(NetWatchLive.bytes(l.received)) / \(NetWatchLive.bytes(l.sent))").monospacedDigit() }.width(min: 90, ideal: 130)
                    TableColumn("Round trip", value: \.rtt) { l in Text(rtt(l.conn)).monospacedDigit() }.width(min: 60, ideal: 80)
                }
                .frame(minHeight: 260)
                if conns.count > lines.count { Text("Showing the first \(lines.count).").font(.callout).foregroundStyle(.secondary) }
            }
        }
        .padding(14)
        .frame(width: 1180, height: 520)
        .onAppear { store.explain(conns) }
    }

    private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    private var figureTitle: String {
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
        }
    }

    private func figure(_ l: Line) -> String {
        let c = l.conn
        switch metric {
        case .open, .new, .shortLived: return Self.lasted(c.lastAt.timeIntervalSince(c.firstAt), ongoing: c.last.state != "Gone")
        case .cutOff: return Self.clock.string(from: c.lastAt)
        case .noAnswer: return "\(max(c.synSeconds, 1)) s"
        case .bytesIn: return NetWatchLive.bytes(c.received(new: l.isNew))
        case .bytesOut: return NetWatchLive.bytes(c.sent(new: l.isNew))
        case .resent: return NetWatchLive.bytes(c.resent) + (c.sent > 0 ? String(format: " · %.1f%%", Double(c.resent) / Double(c.sent) * 100) : "")
        case .duplicates: return NetWatchLive.bytes(c.duplicates)
        case .zeroWindow: return "\(c.zeroWindowSeconds) s"
        case .rtt: return c.worstRTT.map { "\(Int($0)) ms" } ?? "–"
        }
    }

    /// The figure column as a number, for sorting.
    private func figureValue(_ c: NetWatch.Conn, isNew: Bool) -> Double {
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
        }
    }

    private static func lasted(_ t: TimeInterval, ongoing: Bool) -> String {
        let s = Int(t.rounded())
        let v = s < 60 ? "\(s) s" : "\(s / 60) min \(s % 60) s"
        return ongoing ? v + "+" : v
    }

    private func app(_ c: NetWatch.Conn) -> String {
        guard let p = store.programs[c.first.pid] else { return c.first.process }
        return p.app ?? p.program
    }

    private func program(_ c: NetWatch.Conn) -> String {
        let p = store.programs[c.first.pid]
        return "\(p?.program ?? c.first.process), pid \(c.first.pid)"
    }

    private func server(_ c: NetWatch.Conn) -> String {
        let h = c.first.remoteHost
        return store.names[h].map { "\(h)  \($0)" } ?? h
    }

    private func owner(_ c: NetWatch.Conn) -> String {
        guard let o = store.owners[c.first.remoteHost] else { return DNSMap.isPrivate(c.first.remoteHost) ? "Local network" : "–" }
        return o.label + (o.country.isEmpty ? "" : " (\(o.country))")
    }

    private func port(_ c: NetWatch.Conn) -> String {
        let p = c.first.remotePort
        return NetWatch.service(port: p).map { "\(p) \($0)" } ?? "\(p)"
    }

    private func state(_ c: NetWatch.Conn) -> String {
        if c.vanishedOpen { return "Cut off" }
        if c.vanishedConnecting { return "No answer" }
        switch c.last.state {
        case "Gone": return "Closed"
        case "Established": return "Open"
        case "SynSent": return "Connecting"
        default: return c.last.state
        }
    }

    private func rtt(_ c: NetWatch.Conn) -> String {
        guard let r = c.last.rttMS ?? c.worstRTT else { return "–" }
        return "\(Int(r)) ms"
    }

    private func copy(_ lines: [Line]) {
        var s = ["Application", "Program", figureTitle, "Server", "Server name", "Network owner", "Port", "Local port", "State", "Opened", "Data in", "Data out", "Round trip"].joined(separator: "\t") + "\n"
        for l in lines {
            let c = l.conn
            s += [app(c), program(c), figure(l), c.first.remoteHost, store.names[c.first.remoteHost] ?? "", owner(c), port(c), "\(c.first.localPort)",
                  state(c), l.isNew ? Self.clock.string(from: c.firstAt) : "before the check",
                  NetWatchLive.bytes(c.received(new: l.isNew)), NetWatchLive.bytes(c.sent(new: l.isNew)), rtt(c)].joined(separator: "\t") + "\n"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

/// The finished check as a PDF to send to anyone: the figures and graphs on the first page,
/// then the full report, A4 pages.
@MainActor
enum NetCheckPDF {
    struct ExportError: LocalizedError { var errorDescription: String? { "The PDF could not be drawn." } }

    static func fileName(_ store: NetWatchStore) -> String {
        let d = store.watch.started ?? Date()
        return "Network check \(Host.current().localizedName ?? "Mac") \(d.formatted(.iso8601.year().month().day())) \(d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))).pdf"
            .replacingOccurrences(of: ":", with: "")
    }

    @MainActor
    static func write(_ store: NetWatchStore, to url: URL) throws {
        let lines = store.report.components(separatedBy: "\n")
        var pages: [AnyView] = [AnyView(FirstPage(store: store))]
        let perPage = 68
        var i = 0
        while i < lines.count {
            let chunk = Array(lines[i..<min(i + perPage, lines.count)])
            pages.append(AnyView(TextPage(lines: chunk, page: pages.count + 1)))
            i += perPage
        }
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw ExportError() }
        for p in pages {
            let r = ImageRenderer(content: p.frame(width: 595, height: 842, alignment: .topLeading).background(Color.white)
                .environment(\.colorScheme, .light))
            r.render { _, draw in
                ctx.beginPDFPage(nil)
                draw(ctx)
                ctx.endPDFPage()
            }
        }
        ctx.closePDF()
    }

    private struct FirstPage: View {
        let store: NetWatchStore
        var body: some View {
            let w = store.watch
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Network check").font(.system(size: 24, weight: .bold))
                    Text("\(Host.current().localizedName ?? "This Mac")  ·  \(store.capturing ? "Full (packet capture)" : "Light") check")
                        .font(.system(size: 12, weight: .semibold))
                    if let a = w.started, let b = w.ended {
                        Text("\(a.formatted(date: .abbreviated, time: .standard)) to \(b.formatted(date: .omitted, time: .standard)), \(w.conns.count) connections from \(w.appCount) apps")
                            .font(.system(size: 11))
                    }
                    if Managed.isManaged { Text(Managed.managedLabel).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(hex: "#7c3aed")) }
                }
                NetWatchLive(store: store, printable: true)
                let troubles = w.troubles
                Text(troubles.isEmpty ? "No connection problems seen." : "\(troubles.count) connection problem\(troubles.count == 1 ? "" : "s") found: details in the report on the next pages.")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(troubles.isEmpty ? Color(hex: "#16a34a") : Theme.heat(100))
                Spacer(minLength: 0)
                Text("Made by System Sentinel \(Model.appVersion)").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .foregroundStyle(.black)
            .padding(32)
        }
    }

    private struct TextPage: View {
        let lines: [String]
        let page: Int
        var body: some View {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                    Text(l.isEmpty ? " " : l).font(.system(size: 8.5, design: .monospaced)).lineLimit(1).truncationMode(.tail)
                        .fontWeight(l == l.uppercased() && l.contains(where: \.isLetter) ? .bold : .regular)
                }
                Spacer(minLength: 0)
                Text("Page \(page)").font(.system(size: 9)).foregroundStyle(.secondary)
            }
            .foregroundStyle(.black)
            .padding(32)
        }
    }
}
