import AppKit
import SentinelCore
import SwiftUI

/// The finished check as a PDF to send to anyone: a cover with the Mac, the network, the verdict
/// and every graph; then the findings, route tests and the connections behind each graph as real
/// tables. A4, with a running header and page numbers.
@MainActor
enum NetCheckPDF {
    struct ExportError: LocalizedError { var errorDescription: String? { "The PDF could not be drawn." } }

    static func fileName(_ store: NetWatchStore) -> String {
        let d = store.watch.started ?? Date()
        return "Network check \(Host.current().localizedName ?? "Mac") \(d.formatted(.iso8601.year().month().day())) \(d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))).pdf"
            .replacingOccurrences(of: ":", with: "")
    }

    // Print colours: fixed, so the PDF looks the same whatever the Mac's appearance.
    static let ink = Color(hex: "#0f172a")
    static let muted = Color(hex: "#475569")
    static let faint = Color(hex: "#94a3b8")
    static let rule = Color(hex: "#e2e8f0")
    static let band = Color(hex: "#f1f5f9")
    static let accent = Color(hex: "#1d4ed8")
    static let good = Color(hex: "#15803d")
    static let bad = Color(hex: "#b91c1c")

    static let page = CGSize(width: 595, height: 842)
    static let margin: CGFloat = 40
    static var contentWidth: CGFloat { page.width - margin * 2 }
    /// Space for blocks on a page, between the running header and the footer.
    static let bodyHeight: CGFloat = 842 - 40 - 40 - 34 - 30

    static func write(_ store: NetWatchStore, network: NetworkStore? = nil, title heading: String = "Network fault report", to url: URL) throws {
        let parsed = ReportParser.parse(store.report)
        // The summary and the short sections first (with the Network tab: findings at a glance, what
        // to do, Wi-Fi test, findings, DNS, speed, HTTPS); then the check's problems and routes;
        // the long connection tables last.
        var blocks: [AnyView] = network.map { NetworkHealthPDF.Content.blocks($0, check: store) } ?? []
        blocks += parsed.blocks.map { AnyView(BlockView(block: $0)) }
        blocks += contacts(store)
        blocks += glossary(store)
        blocks.append(AnyView(SectionHeading(title: "Connections behind each graph", note: "The same tables as clicking each graph in the app, most relevant first. Program names and terms are explained just above.")))
        for m in NetWatch.Metric.allCases { blocks += ConnTable.blocks(store, m) }

        // Pack the blocks into pages by their measured height.
        var pages: [[AnyView]] = [[]]
        var used: CGFloat = 0
        for b in blocks {
            let h = measure(b)
            if used + h > bodyHeight, !pages[pages.count - 1].isEmpty { pages.append([]); used = 0 }
            pages[pages.count - 1].append(b)
            used += h
        }
        let total = pages.count + 1
        let title = "\(heading) · \(Host.current().localizedName ?? "Mac")"
        var views: [AnyView] = [AnyView(Cover(store: store, info: parsed.info, total: total, heading: heading))]
        for (i, p) in pages.enumerated() {
            views.append(AnyView(Page(title: title, number: i + 2, total: total) {
                VStack(alignment: .leading, spacing: 0) { ForEach(Array(p.enumerated()), id: \.offset) { $0.element } }
            }))
        }

        var box = CGRect(origin: .zero, size: page)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw ExportError() }
        for v in views {
            let r = ImageRenderer(content: v.frame(width: page.width, height: page.height, alignment: .topLeading)
                .background(Color.white).environment(\.colorScheme, .light))
            r.render { _, draw in
                ctx.beginPDFPage(nil)
                draw(ctx)
                ctx.endPDFPage()
            }
        }
        ctx.closePDF()
    }

    /// "Who this Mac talked to": the map, what is worth a look, countries and networks, lists checked.
    static func contacts(_ store: NetWatchStore) -> [AnyView] {
        // A connection with no data counted yet reads "none", not "0 MB".
        func vol(_ b: UInt64) -> String { b == 0 ? "none" : ReportDocument.bytes(b) }
        let s = store.contacts
        let intel = ThreatIntelStore.shared
        var out: [AnyView] = [AnyView(SectionHeading(title: "Who this Mac talked to",
            note: "\(s.destinations.count) public addresses in \(s.countries.count) countries and \(s.networks.count) networks, \(ReportDocument.bytes(s.bytes)) moved. Country and owner from DB-IP Lite\(intel.geo.map { " " + $0.month } ?? ""), checked on this Mac against public threat lists: nothing was sent anywhere to be checked."))]
        out.append(AnyView(TrafficMap(summary: s, world: intel.world, printable: true).frame(width: contentWidth).padding(.bottom, 10)))
        if s.concerns.isEmpty {
            out.append(AnyView(Text("Nothing worth a look: no address on a threat list, no Tor relay, no country on the watch list.")
                .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(good).padding(.bottom, 8)))
        } else {
            for (i, d) in s.concerns.prefix(30).enumerated() {
                let who = d.pids.compactMap { p in store.programs[p].map { $0.app ?? $0.program } }
                let apps = (who.isEmpty ? d.processes : who).joined(separator: ", ")
                out.append(AnyView(BlockView(block: .problem(n: "\(i + 1)",
                    title: "\(apps)  →  \(store.names[d.ip].map { "\($0) (\(d.ip))" } ?? d.ip)",
                    points: d.reasons,
                    details: ["\(GeoIP.countryName(d.place?.country)) · \(d.place?.asn.map { "AS\($0) " } ?? "")\(d.place?.network ?? "unknown owner") · \(vol(d.bytes))"
                              + (d.ports.isEmpty ? "" : " · port \(d.ports.map(String.init).joined(separator: ", "))")] + d.threats.map(\.meaning)))))
            }
        }
        out.append(AnyView(PlainTable(head: ["Country", "Data", "Addresses", "Connections"],
            rows: s.countries.prefix(20).map { [$0.name + ($0.watched ? " (watched)" : ""), vol($0.bytes), "\($0.addresses)", "\($0.connections)"] }, numericFrom: 1).padding(.bottom, 8)))
        for start in stride(from: 0, to: min(s.networks.count, 40), by: 20) {
            out.append(AnyView(PlainTable(head: ["Network (AS)", "Owner", "Country", "Data", "Addresses"],
                rows: s.networks[start..<min(start + 20, s.networks.count, 40)].map { [$0.label, $0.name, $0.country ?? "--", vol($0.bytes), "\($0.addresses)"] },
                numericFrom: 3).padding(.bottom, 8)))
        }
        let lines = intel.listLines + ["Watched countries: " + intel.watchCountries.sorted().map { GeoIP.countryName($0) }.joined(separator: ", "),
            "A match is a lead, not proof, and a clean result is not a guarantee: lists miss new threats and cloud addresses change hands. This complements EDR and web filtering."]
        for l in lines { out.append(AnyView(BlockView(block: .bullet(l)))) }
        return out
    }

    /// Every program name in the report that people may not know ("nc", "2.1.347"), then the
    /// words in the tables, in plain English: just before the long tables that use them.
    static func glossary(_ store: NetWatchStore) -> [AnyView] {
        let f = NetTableFormat(store: store, metric: .open)
        let names = store.watch.troubles.map(\.process)
            + store.watch.conns.values.sorted { $0.firstAt < $1.firstAt }.flatMap { [f.app($0), $0.first.process] }
        let known = NetGlossary.programs(in: names)
        var out: [AnyView] = [AnyView(SectionHeading(title: "What the names and terms mean", note: "Programs and words used in this report, in plain English."))]
        if !known.isEmpty {
            out.append(AnyView(NetworkHealthPDF.HealthTable(table: InsightTable(title: "Programs", columns: ["Name in the report", "What it is"], rows: known.map { [$0.name, $0.meaning] }))))
        }
        let terms = NetGlossary.terms
        for start in stride(from: 0, to: terms.count, by: 10) {
            out.append(AnyView(NetworkHealthPDF.HealthTable(table: InsightTable(title: start == 0 ? "Terms" : "Terms (continued)", columns: ["Term", "Meaning"],
                rows: terms[start ..< min(start + 10, terms.count)].map { [$0.term, $0.meaning] }))))
        }
        return out
    }

    static func measure(_ v: AnyView) -> CGFloat {
        let host = NSHostingView(rootView: v.frame(width: contentWidth, alignment: .leading).environment(\.colorScheme, .light))
        return ceil(host.fittingSize.height)
    }

    // MARK: Page furniture

    struct Page<Content: View>: View {
        let title: String
        let number: Int
        let total: Int
        @ViewBuilder let content: Content
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("SYSTEM SENTINEL").font(.system(size: 7.5, weight: .bold)).tracking(1.2).foregroundStyle(NetCheckPDF.accent)
                    Spacer()
                    Text(title).font(.system(size: 8)).foregroundStyle(NetCheckPDF.muted)
                }
                Rectangle().fill(NetCheckPDF.rule).frame(height: 1).padding(.top, 6).padding(.bottom, 20)
                content
                Spacer(minLength: 0)
                Footer(number: number, total: total)
            }
            .padding(.horizontal, NetCheckPDF.margin).padding(.vertical, NetCheckPDF.margin)
        }
    }

    struct Footer: View {
        let number: Int
        let total: Int
        var body: some View {
            VStack(spacing: 6) {
                Rectangle().fill(NetCheckPDF.rule).frame(height: 1)
                HStack {
                    Text("Made by System Sentinel \(Model.appVersion) · \(Date().formatted(date: .abbreviated, time: .shortened))")
                    Spacer()
                    Text("Page \(number) of \(total)")
                }
                .font(.system(size: 8)).foregroundStyle(NetCheckPDF.muted)
            }
        }
    }

    // MARK: Cover

    private struct Cover: View {
        let store: NetWatchStore
        let info: [(String, String)]
        let total: Int
        var heading = "Network fault report"
        var body: some View {
            let w = store.watch
            let troubles = w.troubles
            VStack(alignment: .leading, spacing: 0) {
                // Title band
                VStack(alignment: .leading, spacing: 6) {
                    Text("SYSTEM SENTINEL").font(.system(size: 8.5, weight: .bold)).tracking(1.5).foregroundStyle(Color.white.opacity(0.75))
                    Text(heading).font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                    Text("\(Host.current().localizedName ?? "This Mac")  ·  \(store.capturing ? "Full check with packet capture" : "Light check")"
                         + (w.started.map { "  ·  " + $0.formatted(date: .long, time: .shortened) } ?? ""))
                        .font(.system(size: 10.5, weight: .medium)).foregroundStyle(Color.white.opacity(0.9))
                    if Managed.isManaged {
                        Text(Managed.managedLabel).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.18)))
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, NetCheckPDF.margin).padding(.top, 36).padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [Color(hex: "#1e3a8a"), Color(hex: "#1d4ed8")], startPoint: .leading, endPoint: .trailing))

                VStack(alignment: .leading, spacing: 16) {
                    // Verdict
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: troubles.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 20)).foregroundStyle(troubles.isEmpty ? NetCheckPDF.good : NetCheckPDF.bad)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(troubles.isEmpty ? "No connection problems seen"
                                 : "\(troubles.count) connection problem\(troubles.count == 1 ? "" : "s") found")
                                .font(.system(size: 13, weight: .bold)).foregroundStyle(NetCheckPDF.ink)
                            Text(troubles.isEmpty ? "Every connection watched behaved normally during the check."
                                 : "Each is listed on the following pages with the app, the server, who runs its network and what went wrong.")
                                .font(.system(size: 9.5)).foregroundStyle(NetCheckPDF.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill((troubles.isEmpty ? NetCheckPDF.good : NetCheckPDF.bad).opacity(0.07)))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(troubles.isEmpty ? NetCheckPDF.good : NetCheckPDF.bad).frame(width: 4)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                    // The Mac and its network
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(info.enumerated()), id: \.offset) { i, kv in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(kv.0).font(.system(size: 8.5, weight: .semibold)).foregroundStyle(NetCheckPDF.muted).frame(width: 82, alignment: .leading)
                                Text(kv.1).font(.system(size: 8.5)).foregroundStyle(NetCheckPDF.ink).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 4.5)
                            .background(i % 2 == 0 ? NetCheckPDF.band : Color.white)
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(NetCheckPDF.rule))
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                    Text("DURING THE CHECK").font(.system(size: 8.5, weight: .bold)).tracking(1).foregroundStyle(NetCheckPDF.accent)
                    NetWatchLive(store: store, printable: true)
                        .frame(width: NetCheckPDF.contentWidth, alignment: .topLeading)
                    Spacer(minLength: 0)
                    Footer(number: 1, total: total)
                }
                .padding(.horizontal, NetCheckPDF.margin).padding(.top, 20).padding(.bottom, NetCheckPDF.margin)
            }
        }
    }

    // MARK: Report blocks

    struct SectionHeading: View {
        let title: String
        var note: String?
        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .bold)).foregroundStyle(NetCheckPDF.ink)
                Rectangle().fill(NetCheckPDF.accent).frame(width: 36, height: 2.5)
                if let note { Text(note).font(.system(size: 8.5)).foregroundStyle(NetCheckPDF.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 2) }
            }
            .padding(.top, 14).padding(.bottom, 10)
        }
    }

    private struct BlockView: View {
        let block: ReportParser.Block
        var body: some View {
            switch block {
            case .heading(let t, let note):
                SectionHeading(title: t, note: note)
            case .subheading(let t):
                Text(t).font(.system(size: 10, weight: .semibold)).foregroundStyle(NetCheckPDF.ink).padding(.top, 8).padding(.bottom, 5)
            case .paragraph(let t):
                Text(t).font(.system(size: 9)).foregroundStyle(NetCheckPDF.ink).fixedSize(horizontal: false, vertical: true).padding(.bottom, 5)
            case .bullet(let t):
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle().fill(NetCheckPDF.accent).frame(width: 3.5, height: 3.5).offset(y: -2)
                    Text(t).font(.system(size: 9)).foregroundStyle(NetCheckPDF.ink).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 4).padding(.bottom, 4)
            case .problem(let n, let title, let points, let details):
                HStack(alignment: .top, spacing: 10) {
                    Text(n).font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20).background(Circle().fill(NetCheckPDF.bad))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(NetCheckPDF.ink).fixedSize(horizontal: false, vertical: true)
                        ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                            Text(p).font(.system(size: 8.5, weight: .medium)).foregroundStyle(NetCheckPDF.bad).fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(Array(details.enumerated()), id: \.offset) { _, d in
                            Text(d).font(.system(size: 8)).foregroundStyle(NetCheckPDF.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 5).fill(NetCheckPDF.band))
                .padding(.bottom, 6)
            case .table(let head, let rows):
                PlainTable(head: head, rows: rows, numericFrom: 1).padding(.bottom, 6)
            }
        }
    }

    /// A ruled table with a shaded header and striped rows; columns after `numericFrom` right-aligned.
    private struct PlainTable: View {
        let head: [String]
        let rows: [[String]]
        var numericFrom = 1
        var body: some View {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow { ForEach(Array(head.enumerated()), id: \.offset) { i, h in cell(h, i, header: true) } }
                    .background(NetCheckPDF.ink)
                ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                    GridRow { ForEach(Array(row.enumerated()), id: \.offset) { i, v in cell(v, i, header: false) } }
                        .background(r % 2 == 1 ? NetCheckPDF.band : Color.white)
                }
            }
            .overlay(Rectangle().stroke(NetCheckPDF.rule))
        }
        private func cell(_ s: String, _ i: Int, header: Bool) -> some View {
            Text(s).font(.system(size: 8, weight: header ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(header ? Color.white : NetCheckPDF.ink)
                .lineLimit(1)
                .padding(.horizontal, 6).padding(.vertical, 3.5)
                .frame(maxWidth: .infinity, alignment: i >= numericFrom && i != 1 ? .trailing : .leading)
        }
    }

    // MARK: Connection tables

    @MainActor
    private enum ConnTable {
        // Application, figure, server, owner, port, state, opened, in / out, round trip.
        static let widths: [CGFloat] = [74, 38, 102, 74, 48, 36, 42, 66, 35]

        /// A heading block, then the rows in chunks small enough to break across pages.
        static func blocks(_ store: NetWatchStore, _ m: NetWatch.Metric) -> [AnyView] {
            if m == .fragments {
                let facts = NetTableFormat.fragmentFacts(store)
                return [AnyView(
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Fragmentation (whole Mac)").font(.system(size: 11, weight: .bold)).foregroundStyle(NetCheckPDF.ink)
                        Text(NetWatchLive.meaning(m) + ".").font(.system(size: 8)).foregroundStyle(NetCheckPDF.muted).fixedSize(horizontal: false, vertical: true)
                        PlainTable(head: ["Counter", "During the check"], rows: facts.counts.map { [$0.0, $0.1] }, numericFrom: 1).padding(.top, 4)
                        ForEach(Array(facts.capture.enumerated()), id: \.offset) { _, l in
                            Text(l).font(.system(size: 8)).foregroundStyle(NetCheckPDF.ink).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 12).padding(.bottom, 6)
                )]
            }
            let f = NetTableFormat(store: store, metric: m)
            let conns = Array(store.watch.details(m).prefix(500))
            var out: [AnyView] = [AnyView(
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(NetWatchLive.title(m)).font(.system(size: 11, weight: .bold)).foregroundStyle(NetCheckPDF.ink)
                        Text("\(store.watch.details(m).count) connection\(store.watch.details(m).count == 1 ? "" : "s")")
                            .font(.system(size: 8.5)).foregroundStyle(NetCheckPDF.muted)
                    }
                    Text(NetWatchLive.meaning(m) + ".").font(.system(size: 8)).foregroundStyle(NetCheckPDF.muted).fixedSize(horizontal: false, vertical: true)
                    if conns.isEmpty {
                        Text("None during this check.").font(.system(size: 8.5).italic()).foregroundStyle(NetCheckPDF.faint).padding(.top, 2)
                    }
                }
                .padding(.top, 12).padding(.bottom, 6)
            )]
            guard !conns.isEmpty else { return out }
            let head = ["Application", f.figureTitle, "Server", "Network owner", "Port", "State", "Opened", "In / out", "Trip"]
            let rows: [[String]] = conns.map { c in
                let new = f.isNew(c)
                return [f.app(c), f.figure(c, isNew: new), f.server(c), f.owner(c), f.port(c), f.state(c), f.isNew(c) ? f.opened(c) : "before",
                        "\(short(c.received(new: new))) / \(short(c.sent(new: new)))", f.rtt(c)]
            }
            let chunk = 10
            for start in stride(from: 0, to: rows.count, by: chunk) {
                let part = Array(rows[start..<min(start + chunk, rows.count)])
                out.append(AnyView(Rows(head: head, rows: part, first: start)))
            }
            return out
        }

        private static func short(_ b: UInt64) -> String { NetWatchLive.bytes(b).replacingOccurrences(of: " bytes", with: " B") }

        /// Part of a table; each part repeats the header so a page never starts with bare rows.
        private struct Rows: View {
            let head: [String]
            let rows: [[String]]
            let first: Int
            var body: some View {
                VStack(spacing: 0) {
                    line(head, header: true).background(NetCheckPDF.ink)
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                        line(r, header: false).background((first + i) % 2 == 1 ? NetCheckPDF.band : Color.white)
                    }
                }
                .overlay(Rectangle().stroke(NetCheckPDF.rule))
                .padding(.bottom, 2)
            }
            private func line(_ cols: [String], header: Bool) -> some View {
                HStack(spacing: 0) {
                    ForEach(Array(cols.enumerated()), id: \.offset) { i, v in
                        let w = ConnTable.widths[i]
                        Text(v.isEmpty ? " " : v)
                            .font(.system(size: 6.8, weight: header ? .semibold : (i == 0 ? .medium : .regular))).monospacedDigit()
                            .foregroundStyle(header ? Color.white : NetCheckPDF.ink)
                            .lineLimit(1).truncationMode(.tail)
                            .padding(.horizontal, 3.5).padding(.vertical, 3)
                            .frame(minWidth: w == 0 ? nil : w, maxWidth: w == 0 ? .infinity : w, alignment: .leading)
                    }
                }
            }
        }
    }
}

/// Reads the plain-text report back into parts the PDF can lay out: the facts at the top, then
/// headings, numbered problems, bullets, route tables and paragraphs.
enum ReportParser {
    enum Block {
        case heading(String, note: String?)
        case subheading(String)
        case paragraph(String)
        case bullet(String)
        case problem(n: String, title: String, points: [String], details: [String])
        case table(head: [String], rows: [[String]])
    }

    static func parse(_ report: String) -> (info: [(String, String)], blocks: [Block]) {
        var lines = report.components(separatedBy: "\n")
        // The long tables and "Who this Mac talked to" have their own pages, drawn from the data.
        if let cut = lines.firstIndex(where: { $0 == "CONNECTIONS BEHIND EACH GRAPH" || $0 == Contacts.heading }) { lines = Array(lines[..<cut]) }
        var info: [(String, String)] = []
        var blocks: [Block] = []
        var i = 0
        if i < lines.count, isHeading(lines[i]) { i += 1 }   // the report's own title: the cover has it
        // The facts before the first section: "Key: value".
        while i < lines.count, !isHeading(lines[i]) {
            let l = lines[i]
            if let r = l.range(of: ": "), !l.hasPrefix(" ") { info.append((String(l[..<r.lowerBound]), String(l[r.upperBound...]))) }
            else if !l.trimmingCharacters(in: .whitespaces).isEmpty { blocks.append(.paragraph(l)) }
            i += 1
        }
        while i < lines.count {
            let l = lines[i]
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.allSatisfy({ $0 == "=" || $0 == "-" }) { i += 1; continue }
            if isHeading(l) {
                let (h, note) = splitHeading(l)
                blocks.append(.heading(h, note: note)); i += 1; continue
            }
            // A numbered problem and the indented lines under it.
            if let m = l.range(of: #"^\d+\. "#, options: .regularExpression) {
                let n = String(l[..<m.upperBound]).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                var points: [String] = [], details: [String] = []
                i += 1
                while i < lines.count, lines[i].hasPrefix("   ") {
                    let s = lines[i].trimmingCharacters(in: .whitespaces)
                    if s.hasPrefix("- ") { points.append(String(s.dropFirst(2))) } else { details.append(s) }
                    i += 1
                }
                blocks.append(.problem(n: n, title: String(l[m.upperBound...]).replacingOccurrences(of: " -> ", with: "  →  "), points: points, details: details))
                continue
            }
            // A route test table: "#  Host  Loss% ..." then numbered hops.
            if t.hasPrefix("#") && t.contains("Host") {
                let head = t.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
                var rows: [[String]] = []
                i += 1
                while i < lines.count, let first = lines[i].trimmingCharacters(in: .whitespaces).first, first.isNumber {
                    var cols = lines[i].split(separator: " ", omittingEmptySubsequences: true).map(String.init)
                    // A host with spaces in it: fold the extra words back into the host column.
                    while cols.count > max(head.count, 2) { cols[1] += " " + cols.remove(at: 2) }
                    rows.append(cols)
                    i += 1
                }
                blocks.append(.table(head: head, rows: rows)); continue
            }
            if t.hasPrefix("- ") { blocks.append(.bullet(String(t.dropFirst(2)))); i += 1; continue }
            if t.hasPrefix("Route test to ") { blocks.append(.subheading(t)); i += 1; continue }
            blocks.append(.paragraph(t)); i += 1
        }
        return (info, blocks)
    }

    /// "CONNECTION PROBLEMS (from the system's counters)": capitals before any bracket.
    static func isHeading(_ l: String) -> Bool {
        let head = l.components(separatedBy: " (").first ?? l
        return head.count > 3 && !l.hasPrefix(" ") && !l.hasPrefix("-") && head == head.uppercased() && head.contains(where: \.isLetter)
    }

    static func splitHeading(_ l: String) -> (String, String?) {
        let parts = l.components(separatedBy: " (")
        let h = parts[0].lowercased().capitalizedFirst
        guard parts.count > 1 else { return (h, nil) }
        var note = parts.dropFirst().joined(separator: " (")
        if note.hasSuffix(")") { note.removeLast() }
        return (h, note.capitalizedFirst)
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
