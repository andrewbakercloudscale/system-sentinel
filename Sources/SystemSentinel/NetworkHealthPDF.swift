import AppKit
import SentinelCore
import SwiftUI

/// Everything on the Network tab as one PDF to send to anyone: a cover with the verdict and the
/// key numbers, then every finding with its tables, the Wi-Fi test with its graphs, DNS, speed,
/// HTTPS inspection, the route test, and which apps and servers use the network. A4, with the
/// same running header and page numbers as the network check report.
@MainActor
enum NetworkHealthPDF {
    typealias P = NetCheckPDF

    static func fileName() -> String {
        let d = Date()
        return "Network health \(Host.current().localizedName ?? "Mac") \(d.formatted(.iso8601.year().month().day())) \(d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))).pdf"
            .replacingOccurrences(of: ":", with: "")
    }

    /// What is still measuring, so the report would be missing it; nil when ready.
    static func busy(_ store: NetworkStore) -> String? {
        var what: [String] = []
        if WiFiTestStore.shared.running || WiFiTestStore.shared.scanning { what.append("the Wi-Fi test") }
        if MTRStore.shared.running { what.append("the route test") }
        if store.speedRunning { what.append("the speed test") }
        if store.doctorRunning { what.append("the DNS check") }
        if store.inspecting { what.append("the HTTPS check") }
        if store.testing { what.append("the connection check") }
        if store.health == nil { what.append("the first connection check") }
        guard !what.isEmpty else { return nil }
        return "Wait until \(what.joined(separator: ", ")) is complete: the report includes it when it finishes."
    }

    static func write(_ store: NetworkStore, to url: URL) throws {
        let blocks = Content.blocks(store)
        var pages: [[AnyView]] = [[]]
        var used: CGFloat = 0
        for b in blocks {
            let h = P.measure(b)
            if used + h > P.bodyHeight, !pages[pages.count - 1].isEmpty { pages.append([]); used = 0 }
            pages[pages.count - 1].append(b)
            used += h
        }
        let total = pages.count + 1
        let title = "Network health report · \(Host.current().localizedName ?? "Mac")"
        var views: [AnyView] = [AnyView(Cover(store: store, total: total))]
        for (i, p) in pages.enumerated() {
            views.append(AnyView(P.Page(title: title, number: i + 2, total: total) {
                VStack(alignment: .leading, spacing: 0) { ForEach(Array(p.enumerated()), id: \.offset) { $0.element } }
            }))
        }
        var box = CGRect(origin: .zero, size: P.page)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw P.ExportError() }
        for v in views {
            let r = ImageRenderer(content: v.frame(width: P.page.width, height: P.page.height, alignment: .topLeading)
                .background(Color.white).environment(\.colorScheme, .light))
            r.render { _, draw in
                ctx.beginPDFPage(nil)
                draw(ctx)
                ctx.endPDFPage()
            }
        }
        ctx.closePDF()
    }

    // MARK: Verdict

    /// Problems worth a reader's attention: warning findings, plus a failed Wi-Fi test.
    static func problems(_ store: NetworkStore) -> [String] {
        var out = store.insights.filter { $0.tone >= .warning }.sorted { $0.tone > $1.tone }.map(\.title)
        if let t = WiFiTestStore.shared.test, !t.samples.isEmpty, !t.verdict().ok, !out.contains(where: { $0.localizedCaseInsensitiveContains("wi-fi") }) {
            out.append("Wi-Fi test: " + t.verdict().text)
        }
        return out
    }

    // MARK: Cover

    private struct Cover: View {
        let store: NetworkStore
        let total: Int
        var body: some View {
            let probs = NetworkHealthPDF.problems(store)
            let ok = probs.isEmpty
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("SYSTEM SENTINEL").font(.system(size: 8.5, weight: .bold)).tracking(1.5).foregroundStyle(Color.white.opacity(0.75))
                    Text("Network health report").font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                    Text("\(Host.current().localizedName ?? "This Mac")  ·  \(store.link.label)  ·  \(Date().formatted(date: .long, time: .shortened))")
                        .font(.system(size: 10.5, weight: .medium)).foregroundStyle(Color.white.opacity(0.9))
                    if Managed.isManaged {
                        Text(Managed.managedLabel).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.18)))
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, P.margin).padding(.top, 36).padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [Color(hex: "#1e3a8a"), Color(hex: "#1d4ed8")], startPoint: .leading, endPoint: .trailing))

                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 20)).foregroundStyle(ok ? P.good : P.bad)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ok ? "No network problems found" : "\(probs.count) problem\(probs.count == 1 ? "" : "s") found")
                                .font(.system(size: 13, weight: .bold)).foregroundStyle(P.ink)
                            if ok {
                                Text("The connection, Wi-Fi, DNS and route all checked out. The figures behind that are on the following pages.")
                                    .font(.system(size: 9.5)).foregroundStyle(P.muted).fixedSize(horizontal: false, vertical: true)
                            } else {
                                ForEach(Array(probs.enumerated()), id: \.offset) { n, p in
                                    Text("\(n + 1). \(p)").font(.system(size: 9.5, weight: .medium)).foregroundStyle(P.ink).fixedSize(horizontal: false, vertical: true)
                                }
                                Text("Each is explained on the following pages, with what to do.")
                                    .font(.system(size: 9)).foregroundStyle(P.muted).padding(.top, 2)
                            }
                        }
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill((ok ? P.good : P.bad).opacity(0.07)))
                    .overlay(alignment: .leading) { Rectangle().fill(ok ? P.good : P.bad).frame(width: 4) }
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                    Text("THE CONNECTION").font(.system(size: 8.5, weight: .bold)).tracking(1).foregroundStyle(P.accent)
                    HealthTable(table: Content.connection(store), label: false)
                    Text("AT A GLANCE").font(.system(size: 8.5, weight: .bold)).tracking(1).foregroundStyle(P.accent)
                    HealthTable(table: Content.glance(store), label: false)
                    Spacer(minLength: 0)
                    P.Footer(number: 1, total: total)
                }
                .padding(.horizontal, P.margin).padding(.top, 20).padding(.bottom, P.margin)
            }
        }
    }

    // MARK: Building blocks

    /// A ruled table that wraps long text; cells starting ✓, ✗ or ! are green, red or orange.
    struct HealthTable: View {
        let table: InsightTable
        var label = true
        var body: some View {
            VStack(alignment: .leading, spacing: 5) {
                if label { Text(table.title).font(.system(size: 10, weight: .semibold)).foregroundStyle(P.ink) }
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow { ForEach(Array(table.columns.enumerated()), id: \.offset) { _, h in cell(h, header: true) } }
                        .background(P.ink)
                    ForEach(Array(table.rows.enumerated()), id: \.offset) { r, row in
                        GridRow { ForEach(Array(row.enumerated()), id: \.offset) { _, v in cell(v, header: false) } }
                            .background(r % 2 == 1 ? P.band : Color.white)
                    }
                }
                .overlay(Rectangle().stroke(P.rule))
            }
            .padding(.bottom, 10)
        }
        private func cell(_ s: String, header: Bool) -> some View {
            Text(s).font(.system(size: 8, weight: header ? .semibold : (mark(s) == nil ? .regular : .semibold))).monospacedDigit()
                .foregroundStyle(header ? Color.white : (mark(s) ?? P.ink))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6).padding(.vertical, 3.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        private func mark(_ s: String) -> Color? {
            if s.hasPrefix("✓") { return P.good }
            if s.hasPrefix("✗") { return P.bad }
            if s.hasPrefix("!") { return Color(hex: "#b45309") }
            return nil
        }
    }

    struct Verdict: View {
        let ok: Bool
        let text: String
        var body: some View {
            HStack(alignment: .top, spacing: 8) {
                Text(ok ? "No problem" : "Problem").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(Capsule().fill(ok ? P.good : P.bad))
                Text(text).font(.system(size: 9)).foregroundStyle(P.ink).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.bottom, 8)
        }
    }

    struct Para: View {
        let text: String
        var muted = false
        var body: some View {
            Text(text).font(.system(size: 9)).foregroundStyle(muted ? P.muted : P.ink)
                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 6)
        }
    }

    struct Steps: View {
        let steps: [String]
        var body: some View {
            VStack(alignment: .leading, spacing: 3) {
                Text("What to do").font(.system(size: 9, weight: .bold)).foregroundStyle(P.ink)
                ForEach(Array(steps.enumerated()), id: \.offset) { n, s in
                    Text("\(n + 1). \(s)").font(.system(size: 9)).foregroundStyle(P.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 5).fill(P.band))
            .padding(.bottom, 10)
        }
    }

    /// One finding: a coloured title, what was seen, its verdict and tables, and what to do.
    struct Finding: View {
        let insight: Insight
        var body: some View {
            let c: Color = insight.tone >= .critical ? P.bad : insight.tone >= .warning ? Color(hex: "#b45309") : insight.tone == .good ? P.good : P.accent
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: insight.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(c)
                    Text(insight.title).font(.system(size: 10.5, weight: .bold)).foregroundStyle(P.ink).fixedSize(horizontal: false, vertical: true)
                }
                Text(insight.detail).font(.system(size: 9)).foregroundStyle(P.ink).fixedSize(horizontal: false, vertical: true)
                if let why = insight.why {
                    Text(why).font(.system(size: 8.5)).foregroundStyle(P.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) { Rectangle().fill(c).frame(width: 3) }
            .background(Color.white)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(P.rule))
            .padding(.bottom, 8)
        }
    }

    // MARK: Content

    @MainActor
    enum Content {
        static func ms(_ v: Double?) -> String { v.map { $0 < 10 ? String(format: "%.1f ms", $0) : "\(Int($0.rounded())) ms" } ?? "–" }
        static func pct(_ v: Double?) -> String { v.map { String(format: "%.1f%%", $0) } ?? "–" }

        static func connection(_ store: NetworkStore) -> InsightTable {
            let l = store.link
            var rows: [[String]] = [
                ["Connection", l.label + (l.interface.map { " (\($0))" } ?? "")],
                ["This Mac's address", l.address ?? "–"],
                ["Router", l.gateway ?? "–"],
                ["DNS servers", l.dns.isEmpty ? "–" : l.dns.joined(separator: ", ")],
            ]
            if let v = l.vpn { rows.append(["VPN", v]) }
            if let w = l.wifi {
                rows.append(["Wi-Fi network", w.ssid ?? "Name hidden by macOS"])
                rows.append(["Wi-Fi radio", [w.band.map { "\($0 == 2.4 ? "2.4" : String(Int($0))) GHz" }, w.channel.map { "channel \($0)" }, w.width.map { "\($0) MHz wide" }]
                    .compactMap { $0 }.joined(separator: ", ")])
            }
            return InsightTable(title: "The connection", columns: ["Item", "Value"], rows: rows)
        }

        static func glance(_ store: NetworkStore) -> InsightTable {
            var rows: [[String]] = []
            if let h = store.health {
                let rOK = (h.routerMs ?? 0) < 30 && (h.routerLoss ?? 0) < 2
                rows.append(["Delay to the router", "\(ms(h.routerMs)), \(pct(h.routerLoss)) lost", h.routerMs == nil ? "–" : rOK ? "✓ Good" : "✗ Slow or losing"])
                let iOK = (h.internetMs ?? 0) < 100 && (h.internetLoss ?? 0) < 2
                rows.append(["Delay to the internet", "\(ms(h.internetMs)), \(pct(h.internetLoss)) lost", h.internetMs == nil ? "–" : iOK ? "✓ Good" : "✗ Slow or losing"])
                rows.append(["Name lookups (DNS)", h.dnsOK ? ms(h.dnsMs) : "Failing", !h.dnsOK ? "✗ Failing" : (h.dnsMs ?? 0) >= 300 ? "! Slow" : "✓ Good"])
                if let m = h.pathMTU { rows.append(["Largest packet through", "\(m) bytes", m >= 1400 ? "✓ Normal" : "! Small"]) }
            }
            if let w = store.link.wifi {
                let q = w.quality
                rows.append(["Wi-Fi signal now", "\(w.rssi) dBm, \(w.snr) dB above the noise, \(Int(w.txRate)) Mbit/s", (q >= .good ? "✓ " : q == .fair ? "! " : "✗ ") + q.label])
            }
            if let t = WiFiTestStore.shared.test, !t.samples.isEmpty, !WiFiTestStore.shared.running {
                let v = t.verdict()
                rows.append(["Wi-Fi test (\(t.samples.count) s)", v.text, v.ok ? "✓ No problem" : "✗ Problem"])
            }
            if let s = store.speed {
                rows.append(["Speed test", "\(SpeedResult.mbps(s.down)) down, \(SpeedResult.mbps(s.up)) up", "Measured " + s.at.formatted(date: .abbreviated, time: .shortened)])
            }
            if let i = store.inspection {
                rows.append(["Secure traffic", i.intercepted ? "Re-signed by \(i.root)" : "Not inspected", i.intercepted ? "! Inspected" : "✓ Private"])
            }
            let fails = store.dnsHistory.failures(since: Date().addingTimeInterval(-86_400))
            rows.append(["DNS failures, last 24 hours", "\(fails)", fails == 0 ? "✓ None" : "! \(fails)"])
            return InsightTable(title: "At a glance", columns: ["Check", "Result", "Verdict"], rows: rows)
        }

        /// With `check`: the network check's report, which already has its route tests and
        /// connections (they follow, at the end), so those are left out here.
        static func mark(_ t: Insight.Tone) -> String {
            switch t { case .critical: "✗ Problem"; case .warning: "! Check"; case .info: "✓ Note"; case .good: "✓ Good" }
        }

        /// One line per area: Wi-Fi test, Wi-Fi now, the check's connections, every finding, DNS,
        /// speed and secure traffic; problems first.
        static func summaryTable(_ store: NetworkStore, check: NetWatchStore?) -> InsightTable {
            var rows: [(rank: Int, row: [String])] = []
            let wifi = WiFiTestStore.shared
            if let t = wifi.test, !t.samples.isEmpty, !wifi.running {
                let v = t.verdict()
                rows.append((v.ok ? 0 : 2, ["Wi-Fi test (\(t.samples.count) s)", v.text, v.ok ? "✓ No problem" : "✗ Problem"]))
            } else if let w = store.link.wifi {
                let q = w.quality
                rows.append((q >= .good ? 0 : q == .fair ? 1 : 2, ["Wi-Fi now", "\(q.label) signal: \(w.rssi) dBm, \(w.snr) dB above the noise", (q >= .good ? "✓ " : q == .fair ? "! " : "✗ ") + q.label]))
            }
            if let c = check, c.phase == .done {
                let tr = c.watch.troubles
                var apps: [String] = []
                for t in tr where !apps.contains(t.process) { apps.append(t.process) }
                let shown = apps.prefix(4).joined(separator: ", ") + (apps.count > 4 ? " and \(apps.count - 4) more" : "")
                rows.append((tr.isEmpty ? 0 : 1, ["Connections during the check",
                    tr.isEmpty ? "Every connection behaved normally" : "\(tr.count) app-to-server connection\(tr.count == 1 ? "" : "s") had trouble: \(shown)",
                    tr.isEmpty ? "✓ None" : "! \(tr.count) to review"]))
            }
            for i in store.insights {
                rows.append((i.tone == .critical ? 2 : i.tone == .warning ? 1 : 0, [i.title, i.verdict?.text ?? i.detail, mark(i.tone)]))
            }
            if let d = store.dns {
                let bad = d.main.filter { !$0.ok }.map(\.address)
                let slow = d.main.filter { $0.ok && ($0.ms ?? 0) >= 300 }.map(\.address)
                let fails = store.dnsHistory.failures(since: Date().addingTimeInterval(-86_400))
                let text = !bad.isEmpty ? "Not answering: " + bad.joined(separator: ", ")
                    : !slow.isEmpty ? "Slow: " + slow.joined(separator: ", ") : "All \(d.main.count) server\(d.main.count == 1 ? "" : "s") answer quickly"
                rows.append((!bad.isEmpty ? 2 : (!slow.isEmpty || fails > 0) ? 1 : 0,
                             ["Name lookups (DNS)", text + (fails > 0 ? "; \(fails) failed lookup\(fails == 1 ? "" : "s") in 24 hours" : ""),
                              !bad.isEmpty ? "✗ Problem" : (!slow.isEmpty || fails > 0) ? "! Check" : "✓ Good"]))
            }
            do {
                let poi = store.interesting
                let serious = poi.contains(where: \.serious)
                var names: [String] = []
                for p in poi where !names.contains(p.process) { names.append(p.process) }
                rows.append((poi.isEmpty ? 0 : serious ? 2 : 1, ["Processes of Interest (last hour)",
                    poi.isEmpty ? "No process scanned, tried many ports or kept failing" : "\(poi.count) unusual: " + names.prefix(4).joined(separator: ", "),
                    poi.isEmpty ? "✓ None" : serious ? "✗ Find out why" : "! Worth a look"]))
            }
            if let s = store.speed {
                rows.append((0, ["Speed test", "\(SpeedResult.mbps(s.down)) down, \(SpeedResult.mbps(s.up)) up", "✓ Measured"]))
            }
            if let i = store.inspection {
                rows.append((i.intercepted ? 1 : 0, ["Secure traffic (HTTPS)", i.intercepted ? "Re-signed by \(i.root)" : "Not inspected", i.intercepted ? "! Inspected" : "✓ Private"]))
            }
            let ordered = rows.enumerated().sorted { ($0.element.rank, -$0.offset) > ($1.element.rank, -$1.offset) }.map(\.element.row)
            return InsightTable(title: "Findings at a glance", columns: ["Area", "What was found", "Verdict"], rows: ordered)
        }

        /// What to do, from the Wi-Fi test and every warning, without repeats; at most 6.
        static func summarySteps(_ store: NetworkStore) -> [String] {
            var out: [String] = []
            let wifi = WiFiTestStore.shared
            if let t = wifi.test, !t.samples.isEmpty, !wifi.running { out += t.verdict().steps }
            for i in store.insights.filter({ $0.tone >= .warning }).sorted(by: { $0.tone > $1.tone }) { out += i.steps.prefix(2) }
            var seen = Set<String>()
            return Array(out.filter { seen.insert($0).inserted }.prefix(6))
        }

        static func blocks(_ store: NetworkStore, check: NetWatchStore? = nil) -> [AnyView] {
            let withCheck = check != nil
            var b: [AnyView] = []
            func head(_ t: String, _ note: String? = nil) { b.append(AnyView(P.SectionHeading(title: t, note: note))) }
            func table(_ t: InsightTable) {
                // Long tables in chunks, so they can break across pages; the header repeats.
                let chunk = 22
                if t.rows.count <= chunk { b.append(AnyView(HealthTable(table: t))); return }
                for (n, start) in stride(from: 0, to: t.rows.count, by: chunk).enumerated() {
                    let part = InsightTable(title: n == 0 ? t.title : t.title + " (continued)", columns: t.columns,
                                            rows: Array(t.rows[start ..< min(start + chunk, t.rows.count)]))
                    b.append(AnyView(HealthTable(table: part)))
                }
            }

            // Summary first: every finding in one table and what to do, then the detail behind it.
            head("Summary of findings", "Each check in one line, worst first. The detail behind each follows; the long connection tables are at the end.")
            table(summaryTable(store, check: check))
            let todo = summarySteps(store)
            if !todo.isEmpty { b.append(AnyView(Steps(steps: todo))) }
            table(glance(store))

            // Wi-Fi
            let wifi = WiFiTestStore.shared
            head("Wi-Fi health", "Strength, steadiness, drops and the delay to the router itself: the Wi-Fi alone, not the internet line.")
            if let w = store.link.wifi {
                table(InsightTable(title: "Wi-Fi right now", columns: ["Measure", "Result", "Verdict"], rows: [
                    ["Signal strength", "\(w.rssi) dBm", w.rssi >= -67 ? "✓ Good" : w.rssi >= -75 ? "! Fair" : "✗ Weak"],
                    ["Signal above the noise", "\(w.snr) dB (noise \(w.noise) dBm)", w.snr >= 25 ? "✓ Clear" : w.snr >= 15 ? "! Noisy" : "✗ Very noisy"],
                    ["Link speed", "\(Int(w.txRate)) Mbit/s", w.txRate >= 200 ? "✓ Fast" : w.txRate >= 50 ? "! Moderate" : "✗ Slow"],
                    ["Overall", w.quality.label, (w.quality >= .good ? "✓ " : w.quality == .fair ? "! " : "✗ ") + w.quality.label],
                ]))
            } else {
                b.append(AnyView(Para(text: "This Mac is not on Wi-Fi now (\(store.link.label)).", muted: true)))
            }
            if let t = wifi.test, !t.samples.isEmpty, !wifi.running {
                b.append(AnyView(Text("Wi-Fi test, \((wifi.started ?? Date()).formatted(date: .abbreviated, time: .shortened)), \(t.samples.count) seconds")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(P.ink).padding(.bottom, 5)))
                let v = t.verdict()
                b.append(AnyView(Verdict(ok: v.ok, text: v.text)))
                b.append(AnyView(WiFiTestCharts(test: t, printable: true).padding(.bottom, 10)))
                for tb in t.tables() { table(tb) }
                if !v.steps.isEmpty { b.append(AnyView(Steps(steps: v.steps))) }
            } else {
                b.append(AnyView(Para(text: "No Wi-Fi test was run. For strength and consistency over time, run one on the Network tab (Wi-Fi test: strength and consistency) and export again.", muted: true)))
            }

            // Findings
            let sorted = store.insights.sorted { $0.tone > $1.tone }
            head("Network findings", sorted.isEmpty ? "Nothing to report: every check on the connection passed." : "Everything the Network tab found, most serious first, with the figures behind it and what to do.")
            for i in sorted {
                b.append(AnyView(Finding(insight: i)))
                if let v = i.verdict { b.append(AnyView(Verdict(ok: v.ok, text: v.text))) }
                for t in i.tables { table(t) }
                if !i.steps.isEmpty { b.append(AnyView(Steps(steps: i.steps))) }
            }

            // DNS
            head("Name lookups (DNS)", "Each DNS server this Mac uses, asked directly, and how lookups went over the last week.")
            if let d = store.dns {
                let rows = d.servers.map { s -> [String] in
                    [s.address, s.domain ?? "Everything", s.ms.map { "\($0) ms" } ?? "–",
                     s.ok ? ((s.ms ?? 0) >= 300 ? "! Slow" : "✓ Answers") : "✗ " + (s.status ?? "No answer")]
                }
                if !rows.isEmpty { table(InsightTable(title: "DNS servers, checked \(d.at.formatted(date: .omitted, time: .shortened))", columns: ["Server", "Answers for", "Time", "Verdict"], rows: rows)) }
                var extra: [[String]] = []
                extra.append(["Sign-in page (captive portal)", d.captive ? "✗ The network wants a sign-in first" : "✓ None"])
                extra.append(["Made-up names answered", d.madeUp.isEmpty ? "✓ No, correct" : "! Yes: " + d.madeUp.joined(separator: ", ")])
                if let w = d.workHost { extra.append(["Work name \(w)", d.workResolved == true ? "✓ Found" + (d.workMs.map { " in \($0) ms" } ?? "") : "✗ Not found"]) }
                if !d.splitDomains.isEmpty { extra.append(["Split DNS for", d.splitDomains.joined(separator: ", ")]) }
                table(InsightTable(title: "DNS checks", columns: ["Check", "Result"], rows: extra))
            } else {
                b.append(AnyView(Para(text: "The DNS check has not run yet: press Check on the Network tab's DNS card.", muted: true)))
            }
            let week = Date().addingTimeInterval(-7 * 86_400)
            let failed = store.dnsHistory.failed(since: week)
            let tried = store.dnsHistory.points.filter { $0.t >= Int(week.timeIntervalSince1970) }
            let times = tried.compactMap { $0.ok ? $0.ms : nil }.sorted()
            table(InsightTable(title: "DNS over the last 7 days", columns: ["Measure", "Result"], rows: [
                ["Lookups tried", "\(tried.count)"],
                ["Failed", failed.isEmpty ? "✓ None" : "✗ \(failed.count)"],
                ["Typical time", times.isEmpty ? "–" : "\(times[times.count / 2]) ms"],
                ["Slowest 5%", times.isEmpty ? "–" : "\(times[min(times.count - 1, Int(Double(times.count) * 0.95))]) ms"],
            ]))
            if !failed.isEmpty {
                table(InsightTable(title: "Failed lookups, newest first", columns: ["What happened"],
                                   rows: DNSHistory.describe(failed, limit: 15).map { [$0] }))
            }

            // Speed and HTTPS
            head("Speed and secure traffic")
            if let s = store.speed {
                var rows = [["Download", SpeedResult.mbps(s.down)], ["Upload", SpeedResult.mbps(s.up)]]
                if let r = s.rpmDown { rows.append(["Responsiveness under load", "\(Int(r)) RPM (higher is better; under 400 calls may stutter)"]) }
                if let i = s.idleRTT { rows.append(["Delay when idle", ms(i)]) }
                if s.proxied { rows.append(["Through a proxy", "! Yes: results may be the proxy's, not the line's"]) }
                rows.append(["Measured", s.at.formatted(date: .abbreviated, time: .shortened) + (s.interface.map { " on \($0)" } ?? "")])
                table(InsightTable(title: "Speed test", columns: ["Measure", "Result"], rows: rows))
            } else {
                b.append(AnyView(Para(text: "No speed test was run: press Test on the Network tab's Speed card.", muted: true)))
            }
            if let i = store.inspection {
                table(InsightTable(title: "HTTPS inspection", columns: ["Check", "Result"], rows: [
                    ["Site checked", i.host],
                    ["Certificate authority at the top", i.root],
                    ["Verdict", i.intercepted ? "! Secure traffic is re-signed by an authority added to this Mac (a company proxy, antivirus or debugging tool)" : "✓ Not inspected: the authority ships with macOS"],
                ]))
            }

            // Route test
            let mtr = MTRStore.shared
            if !withCheck, !mtr.hops.isEmpty, !mtr.running {
                head("Route test to \(mtr.target)", mtr.verdict.map { "\($0.title). \($0.detail)" })
                table(InsightTable(title: "Each hop on the way", columns: ["Hop", "Address", "Network", "Lost", "Average", "Worst"],
                                   rows: mtr.hops.map { h in
                    ["\(h.n)", h.address ?? "No answer", h.address.flatMap { mtr.owners[$0]?.label } ?? "–",
                     (h.loss >= 5 ? "! " : "") + String(format: "%.0f%%", h.loss), ms(h.average), ms(h.worst)]
                }))
                b.append(AnyView(Para(text: "Loss at a middle hop alone is usually that router ignoring pings; loss that carries on to the last hop is real.", muted: true)))
            }

            // Processes of interest
            let poi = store.interesting
            head("Processes of Interest", "Apps and processes on this Mac doing something unusual on the network in the last hour: scanning other machines, trying many ports, failing to the same address over and over, or another machine connecting to this Mac again and again.")
            if poi.isEmpty {
                b.append(AnyView(Verdict(ok: true, text: "Nothing unusual: no process scanned the network, tried many ports or kept failing to the same address in the last hour.")))
            } else {
                table(InsightTable(title: "Processes doing something unusual, last hour", columns: ["Process", "What it did", "Target", "Attempts (failed)", "When", "Verdict"],
                                   rows: poi.prefix(30).map { p in
                    [p.process + (p.pids.isEmpty ? "" : " (PID " + p.pids.prefix(3).map(String.init).joined(separator: ", ") + ")"),
                     p.kind.title, p.target, "\(p.attempts) (\(p.failed) failed)",
                     p.first.formatted(date: .omitted, time: .shortened) + "–" + p.last.formatted(date: .omitted, time: .shortened),
                     p.serious ? "✗ Find out why" : "! Worth a look"]
                }))
                b.append(AnyView(Steps(steps: [
                    "If you do not recognise a process, check what it is (Activity Monitor, or ask IT) before anything else.",
                    "A scan or many ports from an app you did not start can be malware or an unapproved tool: report it to IT security.",
                    "The same address failing over and over (an SSH login, a sync or backup) is usually a wrong password, a server that is down or a blocked port: fix or stop that app.",
                    "Another machine connecting to this Mac again and again: turn off the sharing service it uses (System Settings → General → Sharing) if you do not need it.",
                ])))
            }
            b.append(AnyView(Para(text: "Watched from the connections this Mac opens, read every 3 to 15 seconds. A connection refused at once can come and go between two readings, so very fast scans may be undercounted.", muted: true)))

            if withCheck { return b }
            // Who uses the network
            head("Who uses the network", "The apps and servers moving the most data over the last hour.")
            let apps = store.apps.sorted { $0.hourIn + $0.hourOut > $1.hourIn + $1.hourOut }.prefix(12)
            if !apps.isEmpty {
                table(InsightTable(title: "Apps", columns: ["App", "Received", "Sent", "Connections"],
                                   rows: apps.map { [$0.name, ReportDocument.bytes($0.hourIn), ReportDocument.bytes($0.hourOut), "\($0.connections)"] }))
            }
            var acc: [String: (rx: UInt64, tx: UInt64, apps: Set<String>)] = [:]
            for f in store.flows {
                var a = acc[f.host] ?? (0, 0, [])
                a.rx += f.rx; a.tx += f.tx
                a.apps.insert(store.appName(pid: f.pid, fallback: f.process))
                acc[f.host] = a
            }
            let hosts = acc.sorted { $0.value.rx + $0.value.tx > $1.value.rx + $1.value.tx }.prefix(12)
            if !hosts.isEmpty {
                table(InsightTable(title: "Servers", columns: ["Server", "Received", "Sent", "Apps"],
                                   rows: hosts.map { [store.label($0.key), ReportDocument.bytes($0.value.rx), ReportDocument.bytes($0.value.tx), $0.value.apps.sorted().joined(separator: ", ")] }))
            }
            if !store.problems.isEmpty {
                table(InsightTable(title: "Connections that failed", columns: ["App", "Server", "What happened", "Times", "Last"],
                                   rows: store.problems.prefix(20).map { p in
                    [p.process, "\(store.label(p.host)):\(p.port)",
                     p.kind == .noAnswer ? "✗ Never answered" : "✗ Secure connection closed at once",
                     "\(p.count)", p.last.formatted(date: .omitted, time: .shortened)]
                }))
            }
            return b
        }
    }
}
