import SentinelCore
import SwiftUI

/// Where the traffic went, on a world map: a circle per country, as big as the data moved
/// there, coloured by kind (normal, watched country, Tor relay, threat list); a dashed ring for
/// connection attempts that got no answer. Drawn here, from data in the app: no map service.
struct TrafficMap: View {
    let summary: Contacts.Summary
    let world: WorldMap?
    /// For the PDF: fixed colours, no hover.
    var printable = false
    @State private var hover: String?

    static func color(_ k: Contacts.MapKind) -> Color {
        switch k {
        // Five hues far apart (green, gold, purple, red, grey), so no two read as the same.
        case .normal: Color(hex: "#16a34a")
        case .watchedCountry: Color(hex: "#eab308")
        case .tor: Color(hex: "#9333ea")
        case .threat: Color(hex: "#dc2626")
        }
    }
    static let failedRing = Color(hex: "#6b7280")
    static let ocean = Color(hex: "#b9d7e3")
    static let land = Color(hex: "#f3f1ea")
    static let coast = Color(hex: "#cfcabd")

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            legend
            map
            notes
        }
    }

    // MARK: Legend

    private var legend: some View {
        let kinds = Contacts.MapKind.allCases
        var by: [Contacts.MapKind: (bytes: UInt64, addresses: Int)] = [:]
        for c in summary.countries { for (k, v) in c.byKind { var x = by[k] ?? (0, 0); x.bytes &+= v.bytes; x.addresses += v.addresses; by[k] = x } }
        let failed = summary.destinations.reduce(0) { $0 + $1.failed }
        return FlowLayout(spacing: 6) {
            ForEach(kinds, id: \.self) { k in
                let v = by[k] ?? (0, 0)
                chip(color: Self.color(k), dashed: false, text: k.title, value: v.addresses == 0 ? "none" : "\(v.addresses) addr · \(ReportDocument.bytes(v.bytes))",
                     dim: v.addresses == 0)
            }
            chip(color: Self.failedRing, dashed: true, text: "No answer", value: failed == 0 ? "none" : "\(failed) attempt\(failed == 1 ? "" : "s")", dim: failed == 0)
        }
    }

    private func chip(color: Color, dashed: Bool, text: String, value: String, dim: Bool) -> some View {
        HStack(spacing: 6) {
            ZStack {
                if dashed { Circle().strokeBorder(color, style: StrokeStyle(lineWidth: 2, dash: [3, 2])) }
                else { Circle().fill(color.opacity(0.75)); Circle().strokeBorder(color, lineWidth: 1.5) }
            }
            .frame(width: printable ? 10 : 13, height: printable ? 10 : 13)
            Group {
                Text(text).font(printable ? .system(size: 8.5, weight: .semibold) : .callout.weight(.semibold))
            }
            .opacity(dim ? 0.6 : 1)   // the dot keeps its full colour, so the key stays readable when empty
            Text(value).font(printable ? .system(size: 8.5) : .callout).foregroundStyle(printable ? NetCheckPDF.muted : .secondary).monospacedDigit()
        }
        .foregroundStyle(printable ? NetCheckPDF.ink : .primary)
        .padding(.horizontal, 9).padding(.vertical, printable ? 3 : 5)
        .background(Capsule().strokeBorder(printable ? NetCheckPDF.rule : Color.secondary.opacity(0.35)))
    }

    // MARK: Map

    private struct Bubble {
        let code: String
        let x: Double, y: Double
        let rings: [(kind: Contacts.MapKind, r: Double)]
        let failedR: Double?
        let country: Contacts.Country
    }

    private func bubbles(width w: Double, height h: Double) -> [Bubble] {
        guard let world else { return [] }
        let scale = w / 700
        let minR = 3.5 * scale, maxR = 30 * scale
        let maxBytes = Double(max(summary.countries.flatMap { $0.byKind.values.map(\.bytes) }.max() ?? 1, 1))
        let maxFailed = Double(max(summary.countries.map(\.failed).max() ?? 1, 1))
        return summary.countries.compactMap { c in
            guard let code = c.code, let p = world.places[code] else { return nil }
            let pt = WorldMap.point(lon: p.lon, lat: p.lat, width: w, height: h)
            let rings = c.byKind.map { k, v in (kind: k, r: minR + (maxR - minR) * (Double(v.bytes) / maxBytes).squareRoot()) }
                .sorted { $0.r > $1.r }
            let failedR = c.failed > 0 ? minR + 2 * scale + (maxR * 0.7 - minR) * (Double(c.failed) / maxFailed).squareRoot() : nil
            return Bubble(code: code, x: pt.x, y: pt.y, rings: rings, failedR: failedR, country: c)
        }
        .sorted { ($0.rings.first?.r ?? 0) > ($1.rings.first?.r ?? 0) }
    }

    private var map: some View {
        // A clear shape fixes the height from the width, so the map keeps its size in scroll
        // views and in the snapshot, where a bare GeometryReader would get no height.
        MapBox(ratio: 360 / (WorldMap.north - WorldMap.south)) {
            Color.clear
        }
            .overlay(GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let list = bubbles(width: w, height: h)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Self.ocean))
                    // Equator and the prime meridian, as on a printed map.
                    var grid = Path()
                    let eq = WorldMap.point(lon: 0, lat: 0, width: w, height: h)
                    grid.move(to: CGPoint(x: 0, y: eq.y)); grid.addLine(to: CGPoint(x: w, y: eq.y))
                    grid.move(to: CGPoint(x: eq.x, y: 0)); grid.addLine(to: CGPoint(x: eq.x, y: h))
                    ctx.stroke(grid, with: .color(.white.opacity(0.7)), lineWidth: 0.8)
                    if let world {
                        var land = Path()
                        for ring in world.land {
                            for (i, p) in ring.enumerated() {
                                let q = WorldMap.point(lon: p.lon, lat: p.lat, width: w, height: h)
                                if i == 0 { land.move(to: CGPoint(x: q.x, y: q.y)) } else { land.addLine(to: CGPoint(x: q.x, y: q.y)) }
                            }
                            land.closeSubpath()
                        }
                        ctx.fill(land, with: .color(Self.land))
                        ctx.stroke(land, with: .color(Self.coast), lineWidth: 0.6)
                    }
                    for b in list {
                        for ring in b.rings {
                            let rect = CGRect(x: b.x - ring.r, y: b.y - ring.r, width: ring.r * 2, height: ring.r * 2)
                            let c = Self.color(ring.kind)
                            ctx.fill(Path(ellipseIn: rect), with: .color(c.opacity(ring.kind == .normal ? 0.45 : 0.7)))
                            ctx.stroke(Path(ellipseIn: rect), with: .color(c), lineWidth: 1.6)
                        }
                        if let r = b.failedR {
                            let rect = CGRect(x: b.x - r, y: b.y - r, width: r * 2, height: r * 2)
                            ctx.stroke(Path(ellipseIn: rect), with: .color(Self.failedRing), style: StrokeStyle(lineWidth: 1.6, dash: [4, 3]))
                        }
                    }
                }
                if !printable, let code = hover, let b = list.first(where: { $0.code == code }) {
                    tip(b.country)
                        .position(x: min(max(b.x, 120), w - 120), y: b.y > h / 2 ? b.y - 46 : b.y + 46)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard !printable else { return }
                switch phase {
                case .active(let p):
                    hover = list.filter { b in
                        let r = max(b.rings.first?.r ?? 0, b.failedR ?? 0, 8)
                        return hypot(b.x - p.x, b.y - p.y) <= r
                    }.min { hypot($0.x - p.x, $0.y - p.y) < hypot($1.x - p.x, $1.y - p.y) }?.code
                case .ended: hover = nil
                }
            }
        })
        .clipShape(RoundedRectangle(cornerRadius: printable ? 4 : 10))
        .overlay(RoundedRectangle(cornerRadius: printable ? 4 : 10).stroke(printable ? NetCheckPDF.rule : Color.secondary.opacity(0.3)))
    }

    private func tip(_ c: Contacts.Country) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(c.name + (c.watched ? " (watched country)" : "")).font(.callout.weight(.bold))
            Text("\(ReportDocument.bytes(c.bytes)) · \(c.addresses) address\(c.addresses == 1 ? "" : "es")" + (c.failed > 0 ? " · \(c.failed) no answer" : ""))
                .font(.callout).monospacedDigit()
            ForEach(c.byKind.keys.sorted().filter { $0 != .normal }, id: \.self) { k in
                Text("\(k.title): \(c.byKind[k]?.addresses ?? 0) address\((c.byKind[k]?.addresses ?? 0) == 1 ? "" : "es")")
                    .font(.callout.weight(.semibold)).foregroundStyle(Self.color(k))
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)).shadow(radius: 3))
        .fixedSize()
    }

    // MARK: Notes

    private var notes: some View {
        let unmapped = summary.countries.filter { c in c.code.map { world?.places[$0] == nil } ?? true }.reduce(0) { $0 + $1.addresses }
        let font: Font = printable ? .system(size: 8.5) : .callout
        return VStack(alignment: .leading, spacing: 3) {
            Text("Filled circle: data moved to that country, bigger for more. Dashed ring: connection attempts that got no answer.\(printable ? "" : " Point at a circle for the country's figures.")")
            if unmapped > 0 {
                Text("\(unmapped) of \(summary.destinations.count) addresses are not on the map: no country is known for them.")
            }
        }
        .font(font).foregroundStyle(printable ? NetCheckPDF.muted : .secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The map, then what is worth a look, then the countries and networks by data: the Network
/// tab's always-on card and the bottom of the network check both show it.
struct ContactsPanel: View {
    let summary: Contacts.Summary
    @ObservedObject var intel = ThreatIntelStore.shared
    var names: [String: String] = [:]
    /// The program's full name and app, where known.
    var programs: [Int32: (app: String?, program: String)] = [:]
    var rows = 8
    /// False under the network check: the Traffic map card already draws the map on the same tab.
    var showMap = true
    /// Rows opened to list their addresses: "c:ZA", "n:16509".
    @State private var open: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showMap { TrafficMap(summary: summary, world: intel.world) }
            concerns
            VStack(alignment: .leading, spacing: 12) {
                table("Countries", symbol: "flag.fill", tint: Color(hex: "#0891b2"), summary.countries.prefix(rows).map { c in
                    Row(key: "c:\(c.code ?? "?")", lead: Self.flag(c.code), name: c.name + (c.watched ? " (watched)" : ""), bytes: c.bytes, addresses: c.addresses,
                        alert: c.watched ? TrafficMap.color(.watchedCountry) : nil,
                        members: summary.destinations.filter { $0.place?.country == c.code })
                })
                table("Networks (AS numbers)", symbol: "server.rack", tint: Color(hex: "#6366f1"), summary.networks.prefix(rows).map { n in
                    Row(key: "n:\(n.asn.map(String.init) ?? "?")", lead: n.label, name: n.name, bytes: n.bytes, addresses: n.addresses,
                        alert: n.flagged > 0 ? TrafficMap.color(.threat) : nil,
                        members: summary.destinations.filter { $0.place?.asn == n.asn })
                })
            }
            sources
        }
    }

    @ViewBuilder
    private var concerns: some View {
        if summary.concerns.isEmpty {
            Label(summary.destinations.isEmpty ? "No traffic to public addresses yet."
                  : "Nothing worth a look: none of the \(summary.destinations.count) addresses is on a threat list, a Tor relay or in a watched country.",
                  systemImage: summary.destinations.isEmpty ? "hourglass" : "checkmark.shield.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(summary.destinations.isEmpty ? Color.secondary : Theme.heat(0))
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Label("\(summary.concerns.count) address\(summary.concerns.count == 1 ? "" : "es") worth a look", systemImage: "exclamationmark.shield.fill")
                    .font(.callout.weight(.bold)).foregroundStyle(summary.concerns.contains(where: \.serious) ? Theme.heat(100) : Color(hex: "#d97706"))
                ForEach(summary.concerns.prefix(12)) { d in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Circle().fill(TrafficMap.color(Contacts.MapKind(d))).frame(width: 9, height: 9)
                            Text(apps(d)).font(.callout.weight(.semibold))
                            Image(systemName: "arrow.right").font(.callout.weight(.bold)).foregroundStyle(.secondary)
                            Text(label(d.ip)).font(.callout.monospaced()).textSelection(.enabled)
                        }
                        Text(d.reasons.joined(separator: " · ")).font(.callout.weight(.semibold)).foregroundStyle(TrafficMap.color(Contacts.MapKind(d)))
                        Text("\(GeoIP.countryName(d.place?.country)) · \(d.place?.asn.map { "AS\($0) " } ?? "")\(d.place?.network ?? "unknown owner") · \(ReportDocument.bytes(d.bytes))"
                             + (d.ports.isEmpty ? "" : " · port \(d.ports.map(String.init).joined(separator: ", "))") + (d.failed > 0 ? " · \(d.failed) no answer" : ""))
                            .font(.callout).foregroundStyle(.secondary)
                        ForEach(d.threats, id: \.self) { k in
                            Text(k.meaning).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(TrafficMap.color(Contacts.MapKind(d)).opacity(0.08)))
                }
                if summary.concerns.count > 12 { Text("…and \(summary.concerns.count - 12) more in the report").font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    private func apps(_ d: Contacts.Destination) -> String {
        let named = d.pids.compactMap { p in programs[p].map { $0.app ?? $0.program } }
        return Array(NSOrderedSet(array: named.isEmpty ? d.processes : named)).compactMap { $0 as? String }.prefix(3).joined(separator: ", ")
    }

    struct Row {
        let key: String
        /// A flag for a country, "AS16509" for a network.
        let lead: String
        let name: String
        let bytes: UInt64
        let addresses: Int
        /// Watched country or flagged network: the row is drawn in this colour.
        let alert: Color?
        /// The addresses behind the row, shown when it is clicked.
        let members: [Contacts.Destination]
    }

    /// "🇿🇦" from "ZA"; a globe when the country is unknown.
    static func flag(_ code: String?) -> String {
        guard let code, code.count == 2 else { return "🌐" }
        return String(String.UnicodeScalarView(code.uppercased().unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }))
    }

    /// A coloured card: header with the column names, then each row with a bar for its share of
    /// the data, so the big ones stand out at a glance.
    private func table(_ title: String, symbol: String, tint: Color, _ rows: [Row]) -> some View {
        let most = max(1, rows.map(\.bytes).max() ?? 1)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(title).font(.callout.weight(.bold)).foregroundStyle(tint)
                Spacer()
                Text("Share of data").frame(width: 110, alignment: .leading)
                Text("Data").frame(width: 78, alignment: .trailing)
                Text("Addresses").frame(width: 84, alignment: .trailing)
            }
            .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(tint.opacity(0.16))
            if rows.isEmpty {
                Text("None yet").font(.callout).foregroundStyle(.secondary).padding(10)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                let share = Double(r.bytes) / Double(most)
                let isOpen = open.contains(r.key)
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(tint)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    Text(r.lead)
                        .font(r.lead.hasPrefix("AS") ? .caption.weight(.bold).monospacedDigit() : .callout)
                        .lineLimit(1).fixedSize()
                        .foregroundStyle(r.lead.hasPrefix("AS") ? .white : .primary)
                        .padding(.horizontal, r.lead.hasPrefix("AS") ? 6 : 0).padding(.vertical, 2)
                        .background(Capsule().fill(r.lead.hasPrefix("AS") ? (r.alert ?? tint) : .clear))
                    if let a = r.alert { Circle().fill(a).frame(width: 8, height: 8) }
                    Text(r.name).font(.callout.weight(r.alert == nil ? .regular : .semibold))
                        .foregroundStyle(r.alert ?? .primary).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.18))
                        Capsule().fill(r.alert ?? tint).frame(width: r.bytes == 0 ? 0 : max(4, 110 * share))
                    }
                    .frame(width: 110, height: 8)
                    Text(r.bytes == 0 ? "none" : ReportDocument.bytes(r.bytes))
                        .font(.callout.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(r.bytes == 0 ? .secondary : .primary)
                        .frame(width: 78, alignment: .trailing)
                    Text("\(r.addresses)").font(.callout.weight(.semibold)).monospacedDigit()
                        .padding(.horizontal, 8).padding(.vertical, 1)
                        .background(Capsule().fill(tint.opacity(0.2)))
                        .frame(width: 84, alignment: .trailing)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(i.isMultiple(of: 2) ? Color.primary.opacity(0.03) : .clear)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { if isOpen { open.remove(r.key) } else { open.insert(r.key) } } }
                .help(isOpen ? "Click to hide the addresses" : "Click to see the \(r.addresses) address\(r.addresses == 1 ? "" : "es")")
                if isOpen { addressList(r.members, tint: r.alert ?? tint) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.45), lineWidth: 1.2))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The address with its name. The Network tab's names already end in "(address)", and an
    /// address without a name is stored as "".
    private func label(_ ip: String) -> String {
        guard let n = names[ip]?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { return ip }
        return n.contains(ip) ? n : "\(n) (\(ip))"
    }

    /// The Network tab counts data per minute, not connections: say when the address was used instead.
    private func seen(_ d: Contacts.Destination) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        let a = f.string(from: d.first), b = f.string(from: d.last)
        return a == b ? "used at \(a)" : "used \(a)–\(b)"
    }

    /// Under an opened row: each address, its name, the apps that used it, ports and data.
    private func addressList(_ list: [Contacts.Destination], tint: Color) -> some View {
        let shown = list.sorted { $0.bytes > $1.bytes }
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(shown.prefix(40)) { d in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        if d.concern { Circle().fill(TrafficMap.color(Contacts.MapKind(d))).frame(width: 7, height: 7) }
                        Text(label(d.ip))
                            .font(.callout.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(d.bytes == 0 ? "none" : ReportDocument.bytes(d.bytes)).font(.callout.weight(.semibold)).monospacedDigit()
                    }
                    Text([apps(d).isEmpty ? nil : apps(d),
                          d.ports.isEmpty ? nil : "port\(d.ports.count == 1 ? "" : "s") \(d.ports.prefix(4).map(String.init).joined(separator: ", "))",
                          d.connections > 0 ? "\(d.connections) connection\(d.connections == 1 ? "" : "s")" : seen(d),
                          d.failed > 0 ? "\(d.failed) no answer" : nil,
                          d.place?.network].compactMap { $0 }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    if d.concern {
                        Text(d.reasons.joined(separator: " · ")).font(.callout.weight(.semibold)).foregroundStyle(TrafficMap.color(Contacts.MapKind(d)))
                    }
                }
            }
            if shown.count > 40 { Text("and \(shown.count - 40) more").font(.callout).foregroundStyle(.secondary) }
        }
        .padding(.leading, 30).padding(.trailing, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.07))
        .overlay(alignment: .leading) { Rectangle().fill(tint).frame(width: 3) }
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Checked on this Mac, nothing sent: country and network owner from DB-IP Lite\(intel.geo.map { " \($0.month)" } ?? "") (CC BY 4.0), built into the app. Watched countries: \(intel.watchCountries.sorted().map { GeoIP.countryName($0) }.joined(separator: ", ")).")
            ForEach(intel.listLines, id: \.self) { Text("• " + $0) }
            Text("A match is a lead, not proof, and a clean result is not a guarantee: lists miss new threats and cloud addresses change hands. This complements EDR and web filtering.")
        }
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Takes the width it is offered and makes the height follow it: aspectRatio alone gives no
/// height when the parent leaves the height open, as a scroll view or a fitted window does.
private struct MapBox: Layout {
    let ratio: Double
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 700
        return CGSize(width: w, height: w / ratio)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for v in subviews { v.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}
