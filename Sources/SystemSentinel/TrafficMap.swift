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
        case .normal: Color(hex: "#2563eb")
        case .watchedCountry: Color(hex: "#ea580c")
        case .tor: Color(hex: "#7c3aed")
        case .threat: Color(hex: "#dc2626")
        }
    }
    static let failedRing = Color(hex: "#7c2d12")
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
            Text(text).font(printable ? .system(size: 8.5, weight: .semibold) : .callout.weight(.semibold))
            Text(value).font(printable ? .system(size: 8.5) : .callout).foregroundStyle(printable ? NetCheckPDF.muted : .secondary).monospacedDigit()
        }
        .foregroundStyle(printable ? NetCheckPDF.ink : .primary)
        .padding(.horizontal, 9).padding(.vertical, printable ? 3 : 5)
        .background(Capsule().strokeBorder(printable ? NetCheckPDF.rule : Color.secondary.opacity(0.35)))
        .opacity(dim ? 0.55 : 1)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showMap { TrafficMap(summary: summary, world: intel.world) }
            concerns
            HStack(alignment: .top, spacing: 16) {
                table("Countries", summary.countries.prefix(rows).map { c in
                    (c.name + (c.watched ? " (watched)" : ""), ReportDocument.bytes(c.bytes), "\(c.addresses) addr", c.watched ? TrafficMap.color(.watchedCountry) : nil)
                })
                table("Networks (AS numbers)", summary.networks.prefix(rows).map { n in
                    ("\(n.label) \(n.name)", ReportDocument.bytes(n.bytes), "\(n.addresses) addr", n.flagged > 0 ? TrafficMap.color(.threat) : nil)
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
                            Text(names[d.ip].map { "\($0) (\(d.ip))" } ?? d.ip).font(.callout.monospaced()).textSelection(.enabled)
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

    private func table(_ title: String, _ rows: [(String, String, String, Color?)]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.bold))
            if rows.isEmpty { Text("None yet").font(.callout).foregroundStyle(.secondary) }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                HStack(spacing: 6) {
                    Text(r.0).font(.callout).foregroundStyle(r.3 ?? .primary).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(r.1).font(.callout.weight(.semibold)).monospacedDigit()
                    Text(r.2).font(.callout).foregroundStyle(.secondary).monospacedDigit().frame(width: 62, alignment: .trailing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
