import Charts
import SentinelCore
import SwiftUI

/// Network: is the connection good, what is wrong with it, and who is using it, down to
/// which app talks to which host and which connections keep failing.
struct NetworkView: View {
    @ObservedObject var model: Model
    @ObservedObject var store: NetworkStore

    var body: some View {
        VStack(spacing: 10) {
            NetworkHero(model: model, store: store)
            NetworkReportBar(store: store)
            if !store.insights.isEmpty {
                InsightList(model: model, only: store.insights, title: "Network issues", focusKey: "net-issues")
                    .id("net-issues")
            }
            NetWatchCard(network: store).id("net-watch")
            WiFiTestCard().id("wifi-test")
            ThroughputChart(store: store)
            AppDataChart(store: store)
            HStack(alignment: .top, spacing: 10) {
                LinkCard(store: store)
                QualityCard(store: store)
            }
            DNSDoctorCard(store: store)
            MTRCard()
            HStack(alignment: .top, spacing: 10) {
                SpeedCard(store: store)
                InspectionCard(store: store).id("inspection")
            }
            TopApps(model: model, store: store)
            TrafficMapCard(store: store)
            TopHosts(store: store)
            ProblemsCard(model: model, store: store)
        }
        .onAppear { store.onScreen = true }
        .onDisappear { store.onScreen = false }
    }
}

private let netTint = Tab.network.color

/// Runs a network check and a Wi-Fi test together for as long as the person picks. Sampling and
/// saving are separate: when the tests finish, Export to PDF saves everything on the tab.
@MainActor
final class HealthReportRun: ObservableObject {
    static let shared = HealthReportRun()
    /// The report bar started the tests: kept here so it survives a change of tab.
    @Published var pending = false
    /// The tests finished and have not been exported yet.
    @Published var ready = false
    @Published var made: URL?
}

private struct NetworkReportBar: View {
    @ObservedObject var store: NetworkStore
    @ObservedObject var check = NetWatchStore.shared
    @ObservedObject var wifi = WiFiTestStore.shared
    @State private var asking = false
    @State private var seconds = 300
    @ObservedObject var run = HealthReportRun.shared
    @State private var wait: String?

    static let lengths = [(60, "1 min"), (120, "2 min"), (300, "5 min"), (600, "10 min"), (900, "15 min"), (1800, "30 min")]

    private var testing: Bool { check.running || wifi.running || wifi.scanning }
    private var finished: Bool { run.pending && check.phase == .done && !wifi.running && !wifi.scanning }
    /// A finished check to export: this bar's tests, or a Diagnose my network check run on its own.
    private var canExport: Bool { !testing && check.phase == .done }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "doc.richtext").font(.title3.weight(.semibold)).foregroundStyle(netTint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Network health report").font(.callout.weight(.bold))
                    Text("Runs a network check and a Wi-Fi test. When they finish, Export to PDF saves everything on this tab: findings, Wi-Fi, DNS, speed, route and apps.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if run.pending && testing {
                    // Not for the first 3 s: it sits where Run was, so a second click on Run would stop the tests.
                    RowButton(title: "Stop  \(clock(check.seconds)) / \(clock(check.planned))", symbol: "stop.fill", color: Theme.heat(100), filled: true) {
                        check.stop(); if wifi.running { wifi.stop() }
                    }
                    .disabled(check.seconds < 3)
                    .tip("Stop now; what was measured so far can still be exported")
                } else {
                    RowButton(title: canExport ? "Run All Tests Again" : "Run All Tests", symbol: "play.fill", color: netTint, filled: !run.ready) { ask() }
                        .fixedSize()
                        .tip("Check the network and the Wi-Fi together")
                }
                RowButton(title: "Export to PDF", symbol: "arrow.down.doc.fill", color: Theme.heat(0), filled: canExport) { export() }
                    .fixedSize()
                    .disabled(!canExport)
                    .tip(canExport ? "Save the results on this tab as a PDF" : "Run the tests first; Export to PDF is ready when they finish")
            }
            if asking {
                Text("How long should the tests run?").font(.callout.weight(.semibold))
                HStack(spacing: 8) {
                    ChipPicker(options: Self.lengths.map(\.1),
                               selection: Binding(get: { Self.lengths.first { $0.0 == seconds }?.1 ?? "5 min" },
                                                  set: { v in seconds = Self.lengths.first { $0.1 == v }?.0 ?? 300 }),
                               color: netTint)
                        .fixedSize()
                    Spacer(minLength: 12)
                    RowButton(title: "Cancel", symbol: "xmark", color: Theme.trends) { asking = false }.fixedSize()
                    RowButton(title: "Start tests", symbol: "play.fill", color: netTint, filled: true) { start() }.fixedSize()
                }
                Text("Longer catches problems that come and go. Stay where you normally work and use the Mac as usual while it runs.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if run.pending && testing {
                WorkingNote(text: "Testing the network and the Wi-Fi. Export to PDF is ready when both finish. The progress shows in Diagnose my network and the Wi-Fi test below.",
                            tint: netTint)
            } else if run.ready {
                Label("Tests finished. Look through the results below, then Export to PDF when you are ready.", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(Theme.heat(0)).fixedSize(horizontal: false, vertical: true)
            }
            if let made = run.made, !testing {
                HStack(spacing: 8) {
                    Label("Saved: \(made.lastPathComponent)", systemImage: "checkmark.circle.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(Theme.heat(0)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    RowButton(title: "Share…", symbol: "square.and.arrow.up", color: Theme.trends) { share(made) }
                        .tip("Send the PDF by Mail, Messages or AirDrop")
                    RowButton(title: "Show in Finder", symbol: "folder", color: Theme.trends) { NSWorkspace.shared.activateFileViewerSelecting([made]) }
                }
            }
            if let wait {
                Label(wait, systemImage: "hourglass").font(.callout.weight(.semibold)).foregroundStyle(Color(hex: "#d97706"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1.5))
        .onChange(of: finished) { _, done in if done { run.pending = false; run.ready = true } }
        .onAppear { if finished { run.pending = false; run.ready = true } }
    }

    private func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }

    private func ask() {
        if testing {
            wait = "Wait until the test already running is complete (Diagnose my network or the Wi-Fi test), then run the report."
            NSSound.beep()
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { wait = nil }
            return
        }
        seconds = 300
        asking = true
    }

    private func start() {
        asking = false
        run.made = nil
        run.ready = false
        wait = nil
        run.pending = true
        check.start(link: store.link, seconds: seconds)
        if store.link.wifi != nil { wifi.start(seconds: seconds) }
    }

    /// Only when asked: the PDF goes with the check's files, then the save panel asks where else.
    private func export() {
        let name = NetworkHealthPDF.fileName()
        let dir = check.folder ?? FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent(name)
        guard (try? NetCheckPDF.write(check, network: store, title: "Network health report", to: url)) != nil else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = name
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        try? FileManager.default.removeItem(at: dest)
        if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
            run.made = dest
            run.ready = false
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } else { NSSound.beep() }
    }

    private func share(_ url: URL) {
        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible), let view = window.contentView else { NSSound.beep(); return }
        let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        NSSharingServicePicker(items: [url]).show(relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1), of: view, preferredEdge: .minY)
    }
}

private func bytes(_ b: UInt64) -> String { ReportDocument.bytes(b) }

// MARK: Hero

private struct NetworkHero: View {
    @ObservedObject var model: Model
    @ObservedObject var store: NetworkStore

    /// Open: every current problem in full, with when it started and on which network.
    @AppStorage("netHero.details") private var details = false

    /// The findings worth a look, worst first.
    private var issues: [Insight] { store.insights.filter { $0.tone >= .warning }.sorted { $0.tone > $1.tone } }
    private var top: Insight? { issues.first }

    var body: some View {
        let tone = store.insights.map(\.tone).max() ?? .good
        let now = store.throughput.latest
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                Image(systemName: store.link.wifi != nil ? "wifi" : (store.link.interface == nil ? "wifi.slash" : "network"))
                    .font(.system(size: 30, weight: .semibold)).foregroundStyle(.white).frame(width: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verdict(tone)).font(.title3.weight(.bold)).foregroundStyle(.white)
                    Text(summary).font(.callout).foregroundStyle(.white.opacity(0.92))
                        // Always two lines tall: the connection count changes each refresh, and a
                        // summary rewrapping from one line to two moved the page while scrolling.
                        .lineLimit(2, reservesSpace: true)
                }
                Spacer()
                HStack(spacing: 14) {
                    speed("arrow.down", now?.down)
                    speed("arrow.up", now?.up)
                }
                .fixedSize()
            }
            // The problem by name, full width so it is never cut short, and a button for the detail.
            if let top, store.link.interface != nil {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: top.tone == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .font(.body.weight(.semibold)).foregroundStyle(.white)
                    Text(top.title + (others > 0 ? "  ·  and \(others) more" : ""))
                        .font(.callout.weight(.semibold)).foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button { withAnimation(.easeInOut(duration: 0.2)) { details.toggle() } } label: {
                        Label(details ? "Hide details" : "Show details", systemImage: details ? "chevron.up" : "chevron.down")
                            .font(.callout.weight(.semibold)).foregroundStyle(colors(tone)[0])
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(.white))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain).fixedSize()
                    .tip("What exactly is wrong, since when, and on which network")
                }
                .padding(.leading, 72)
                if details || Model.snapshotDir != nil {
                    VStack(spacing: 8) {
                        ForEach(issues) { i in IssueDetail(insight: i, record: store.issueLog.latest(i.id)) }
                        let earlier = store.issueLog.recent.filter { !$0.ongoing && Date().timeIntervalSince($0.ended ?? .distantPast) < 86_400 }
                        if !earlier.isEmpty {
                            EarlierIssues(records: Array(earlier.prefix(12)))
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(LinearGradient(colors: colors(tone), startPoint: .topLeading, endPoint: .bottomTrailing)))
    }

    /// Other findings worth a look besides `top`.
    private var others: Int { max(store.insights.filter { $0.tone >= .warning }.count - 1, 0) }

    private func speed(_ symbol: String, _ v: Double?) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Label(v.map(IORow.netRate) ?? "–", systemImage: symbol)
                .font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(.white).monospacedDigit()
            Text(symbol == "arrow.down" ? "download" : "upload").font(.caption).foregroundStyle(.white.opacity(0.85))
        }
    }

    private var summary: String {
        let l = store.link
        var parts = [store.onHotspot && !l.isHotspot ? "Metered connection" : l.kind]
        if store.hotspot.on { parts.append("\(ReportDocument.bytes(store.hotspot.used)) of mobile data so far") }
        if let w = l.wifi { parts.append("\(w.quality.label.lowercased()) signal"); if let b = w.band { parts.append("\(b == 2.4 ? "2.4" : String(Int(b))) GHz") } }
        if let v = l.vpn { parts.append("via \(v)") }
        parts.append("\(store.openCount) connections")
        return parts.joined(separator: " · ")
    }

    private func verdict(_ t: Insight.Tone) -> String {
        if store.link.interface == nil { return "Offline" }
        switch t {
        case .critical: return "Connection problem"
        case .warning:
            // Checkup can say the internet is healthy (no loss, quick) while a warning here is about
            // something else, such as resent packets; say it works, and name it on the next line.
            return "Working, but worth a look"
        default: return "Connection is healthy"
        }
    }

    private func colors(_ t: Insight.Tone) -> [Color] {
        switch t {
        case .critical: return [Color(hex: "#dc2626"), Color(hex: "#9f1239")]
        case .warning: return [Color(hex: "#d97706"), Color(hex: "#b45309")]
        default: return [Color(hex: "#0284c7"), Color(hex: "#075985")]
        }
    }
}

/// One current problem in full: what, since when, on which network, why and what to do.
private struct IssueDetail: View {
    let insight: Insight
    let record: NetIssueLog.Record?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(insight.tone == .critical ? Color(hex: "#dc2626") : Color(hex: "#d97706")).frame(width: 9, height: 9)
                Text(insight.title).font(.callout.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(insight.tone == .critical ? "Problem" : "Worth a look").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            if let r = record {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                    GridRow {
                        Text("Since").foregroundStyle(.secondary)
                        Text(IssueText.when(r.started) + " (" + IssueText.span(from: r.started, to: Date()) + ")")
                    }
                    GridRow {
                        Text("Network").foregroundStyle(.secondary)
                        Text(Model.publicShots ? "Wi-Fi “Office Wi-Fi”" : r.network + (r.otherNetworks.isEmpty ? "" : ", then " + r.otherNetworks.joined(separator: ", ")))
                    }
                }
                .font(.callout)
            }
            Text(insight.detail).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let v = insight.verdict { InsightVerdictView(ok: v.ok, text: v.text) }
            ForEach(Array(insight.tables.enumerated()), id: \.offset) { _, t in InsightTableView(table: t) }
            if let why = insight.why, !why.isEmpty {
                Text(why).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !insight.steps.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("What to do").font(.callout.weight(.semibold))
                    ForEach(Array(insight.steps.enumerated()), id: \.offset) { n, step in
                        Text("\(n + 1). \(step)").font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
    }
}

/// Problems that have cleared in the last 24 hours: when, how long, and on which network.
private struct EarlierIssues: View {
    let records: [NetIssueLog.Record]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Cleared in the last 24 hours").font(.callout.weight(.bold))
            ForEach(records) { r in
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.title).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    Text("\(IssueText.when(r.started)) to \(IssueText.when(r.ended ?? r.lastSeen)) (\(IssueText.span(from: r.started, to: r.ended ?? r.lastSeen))) · \(Model.publicShots ? "Wi-Fi “Office Wi-Fi”" : r.network)")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
    }
}

enum IssueText {
    /// "10:32", or "Mon 10:32" before today.
    static func when(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened)
                                          : d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    /// "under a minute", "9 min", "2 h 5 min".
    static func span(from a: Date, to b: Date) -> String {
        let m = Int(b.timeIntervalSince(a) / 60)
        if m < 1 { return "under a minute" }
        return m < 60 ? "\(m) min" : "\(m / 60) h" + (m % 60 > 0 ? " \(m % 60) min" : "")
    }
}

// MARK: Speed over time

private struct ThroughputChart: View {
    @ObservedObject var store: NetworkStore

    var body: some View {
        let pts = store.throughput.points
        let now = Date()
        let since = now.addingTimeInterval(-3600)
        // Each way's own peak: the busiest moment overall hid a download peak behind an upload one.
        let shown = pts.filter { $0.at >= since }
        let peakDown = shown.map(\.down).max(), peakUp = shown.map(\.up).max()
        Card(title: "Speed, last hour", symbol: "chart.xyaxis.line", tint: netTint,
             trailing: AnyView(Text(peakDown.map { d in "peak ↓ \(IORow.netRate(d))  ↑ \(IORow.netRate(peakUp ?? 0))" } ?? "").font(.caption).foregroundStyle(.secondary))) {
            if pts.count < 3 {
                Text("Measuring. The chart fills in over the next minutes.").font(.caption).foregroundStyle(.secondary).frame(height: 110)
            } else {
                Chart {
                    ForEach(pts, id: \.at) { p in
                        AreaMark(x: .value("Time", p.at), y: .value("Mbit/s", p.down * 8 / 1_000_000), series: .value("Way", "Download"))
                            .foregroundStyle(netTint.opacity(0.35)).interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.at), y: .value("Mbit/s", p.down * 8 / 1_000_000), series: .value("Way", "Download"))
                            .foregroundStyle(netTint).interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.at), y: .value("Mbit/s", p.up * 8 / 1_000_000), series: .value("Way", "Upload"))
                            .foregroundStyle(Color(hex: "#d97706")).interpolationMethod(.monotone)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.tick(d, " Mbit/s")).font(.system(size: 9)) } }
                    }
                }
                // The whole hour along the bottom, so a chart started minutes ago does not look like an hour.
                .chartXScale(domain: since ... now)
                .chartXAxis { AxisMarks(values: .stride(by: .minute, count: 15)) { _ in AxisGridLine().foregroundStyle(Color.primary.opacity(0.08)); AxisValueLabel(format: .dateTime.hour().minute()).font(.system(size: 9)) } }
                .frame(height: 110)
                HStack(spacing: 14) {
                    Label("Download", systemImage: "circle.fill").foregroundStyle(netTint)
                    Label("Upload", systemImage: "circle.fill").foregroundStyle(Color(hex: "#d97706"))
                    Spacer()
                    if let first = pts.first?.at, first > since.addingTimeInterval(60) {
                        Text("Measured since \(first.formatted(date: .omitted, time: .shortened)), when System Sentinel started").foregroundStyle(.secondary)
                    }
                    Text("Wi-Fi and Ethernet, every 3 s on this tab, 15 s otherwise").foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
    }
}

// MARK: Data by app over time

/// Which apps moved the data, minute by minute over the last hour: the 10 busiest, stacked.
private struct AppDataChart: View {
    @ObservedObject var store: NetworkStore
    @AppStorage("network.appData.way") private var way = "Download"
    @AppStorage("network.appData.scope") private var scope = "Internet"
    @State private var legendRows = 0

    /// The title says exactly what the bars are: which network, which direction.
    var title: String {
        let what = way == "Upload" ? "uploads" : way == "Both" ? "downloads and uploads" : "downloads"
        switch scope {
        case "Local": return "Local network \(what) by app, last hour"
        case "All": return "All \(what) by app, last hour"
        default: return "Internet \(what) by app, last hour"
        }
    }

    var body: some View {
        let w: AppDataHistory.Way = way == "Upload" ? .upload : way == "Both" ? .both : .download
        let sc: AppDataHistory.Scope = scope == "Local" ? .local : scope == "All" ? .all : .internet
        let h = store.appData
        let keys = h.top(10, w, sc)
        let slices = h.slices(10, w, sc)
        let totals = h.totals(w, sc)
        let colors = Self.colors(keys)
        let color: (String) -> Color = { $0 == "other" ? Color.gray.opacity(0.5) : colors[$0] ?? .gray }
        let order = keys.map { h.names[$0] ?? $0 } + (slices.contains { $0.key == "other" } ? ["Other"] : [])
        Card(title: title, symbol: "chart.bar.xaxis", tint: netTint,
             trailing: AnyView(ChipPicker(options: ["Download", "Upload", "Both"], selection: $way, color: netTint))) {
            HStack(spacing: 8) {
                ChipPicker(options: ["Internet", "Local", "All"], selection: $scope, color: netTint)
                Text(scope == "Local" ? "This Mac, its virtual machines, and private networks (home, office, VPN)"
                     : scope == "All" ? "Internet and local together"
                     : "Traffic to and from the internet")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            if slices.isEmpty {
                Text("Nothing yet. Each app's \(title.lowercased().replacingOccurrences(of: " by app, last hour", with: "")) show here minute by minute.")
                    .font(.caption).foregroundStyle(.secondary).frame(height: 110)
            } else {
                Chart(slices) { s in
                    BarMark(x: .value("Minute", s.start, unit: .minute), y: .value("MB", Double(s.bytes) / 1_000_000))
                        .foregroundStyle(by: .value("App", s.name))
                }
                .chartForegroundStyleScale(domain: order, range: (keys + (order.count > keys.count ? ["other"] : [])).map(color))
                .chartLegend(.hidden)
                .chartXScale(domain: Date().addingTimeInterval(-3600)...Date())
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.tick(d, " MB")).font(.system(size: 9)) } }
                    }
                }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in AxisValueLabel(format: .dateTime.hour().minute()).font(.system(size: 9)) } }
                .frame(height: 130)
                // The apps, busiest first, with what each moved in the hour.
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(keys, id: \.self) { k in
                        HStack(spacing: 6) {
                            Circle().fill(color(k)).frame(width: 9, height: 9)
                            Text(h.names[k] ?? k).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(totals[k] ?? 0), countStyle: .decimal)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.trailing, 10)
                    }
                }
                .font(.caption)
                // Rows only grow while the tab is open: an app dropping out of the top 10 every
                // 10 s shrank the card by a line and moved the page under the reader's scroll.
                .frame(minHeight: CGFloat(legendRows) * 18, alignment: .top)
                .onAppear { legendRows = max(legendRows, (keys.count + 1) / 2) }
                .onChange(of: keys.count) { _, n in legendRows = max(legendRows, (n + 1) / 2) }
                Text("Per minute, \(way == "Upload" ? "sent" : way == "Both" ? "received and sent" : "received") by each app\(scope == "Local" ? " over local connections" : scope == "Internet" ? " over the internet" : ""). Local means this Mac, virtual machines and private addresses (home or office network, VPN). Read every 10 s, also while this tab is closed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

extension AppDataChart {
    /// The shared palette has 7 colours, the same as elsewhere for the same app; 3 more here.
    static func colors(_ keys: [String]) -> [String: Color] {
        var colors = ColorBook.shared.colors(for: keys)
        let extra = ["#0891b2", "#a16207", "#be185d"].map { Color(hex: $0) }
        for (i, k) in keys.filter({ colors[$0] == nil }).enumerated() where i < extra.count { colors[k] = extra[i] }
        return colors
    }
}

// MARK: The link

private struct LinkCard: View {
    @ObservedObject var store: NetworkStore

    var body: some View {
        let l = store.link
        Card(title: "Connection", symbol: "point.3.connected.trianglepath.dotted", tint: netTint, fill: true) {
            if let w = l.wifi {
                HStack(spacing: 10) {
                    SignalBars(quality: w.quality)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(w.quality.label) Wi-Fi\(w.ssid.map { ": \($0)" } ?? "")").font(.callout.weight(.semibold))
                        Text("Signal \(w.rssi) dBm · noise \(w.noise) dBm · \(w.snr) dB clear").font(.caption).foregroundStyle(.secondary)
                            .tip("Signal strength in dBm: closer to zero is stronger, -50 is excellent, -75 is weak. Noise is the background radio hiss. \"Clear\" is the gap between them: 25 dB or more is comfortable")
                    }
                }
                row("Link speed", "\(Int(w.txRate)) Mbit/s")
                if let c = w.channel { row("Channel", "\(c)\(w.band.map { " · \($0 == 2.4 ? "2.4" : String(Int($0))) GHz" } ?? "")\(w.width.map { " · \($0) MHz wide" } ?? "")") }
            }
            row("Type", l.kind + (l.interface.map { " (\($0))" } ?? ""))
            row("This Mac", l.address ?? "–")
            row("Router", l.gateway ?? "–")
            row("DNS", l.dns.isEmpty ? "–" : l.dns.prefix(3).joined(separator: ", "))
            row("VPN or proxy", l.vpn.map { l.zeroTrust ? "\($0) (zero trust)" : $0 } ?? "none seen")
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).font(.caption).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
            Text(v).font(.caption.weight(.medium)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

private struct SignalBars: View {
    let quality: WiFiInfo.Quality
    var body: some View {
        let color: Color = quality >= .good ? Tab.battery.color : (quality == .fair ? Color(hex: "#d97706") : Theme.heat(100))
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4) { i in
                RoundedRectangle(cornerRadius: 1.5).fill(i <= quality.rawValue ? color : Color.secondary.opacity(0.25))
                    .frame(width: 5, height: CGFloat(6 + i * 5))
            }
        }
        .frame(width: 26, height: 22, alignment: .bottom)
    }
}

private struct QualityCard: View {
    @ObservedObject var store: NetworkStore

    var body: some View {
        let h = store.health
        Card(title: "Quality", symbol: "waveform.path.ecg", tint: netTint,
             trailing: AnyView(Group {
                 if store.testing { BusyButton(title: "Testing…") }
                 else { RowButton(title: "Test now", symbol: "arrow.clockwise", color: netTint) { store.test(full: true) } }
             }), fill: true) {
            if let h {
                metric("To the router", ms: h.routerMs, loss: h.routerLoss, good: 10, bad: 50,
                       hint: "Inside your home or office: Wi-Fi or cable.")
                metric("To the internet", ms: h.internetMs, loss: h.internetLoss, good: 40, bad: 150,
                       hint: "All the way out, through the provider\(store.link.vpn.map { " and \($0)" } ?? "")."
                           + (h.icmpBlocked ? " Pings are blocked here, so this is a TCP handshake to port 443." : ""))
                HStack {
                    dot(h.dnsOK ? ((h.dnsMs ?? 0) < 100 ? .good : ((h.dnsMs ?? 0) < 300 ? .fair : .poor)) : .poor)
                    Text("Name lookup").font(.callout.weight(.semibold))
                    Spacer()
                    Text(h.dnsOK ? "\(Int(h.dnsMs ?? 0)) ms" : "failing").font(.callout.weight(.bold)).monospacedDigit()
                }
                if let t = h.packets?.tunnel, let u = t.underlayMTU {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack {
                            dot(t.fits == true ? .good : .poor)
                            Text("Largest packet").font(.callout.weight(.semibold))
                            Spacer()
                            Text("\(String(t.mtu)) in \(t.name), path \(String(u))").font(.callout.weight(.bold)).monospacedDigit()
                        }
                        Text(t.fits == true ? "The tunnel's packets fit the path to its server whole: no fragmentation."
                             : "The tunnel's packets are too big for the path: set its MTU to \(t.fittingMTU.map(String.init) ?? "less").")
                            .font(.caption).foregroundStyle(.secondary).padding(.leading, 16)
                    }
                } else if let i = h.interfaceMTU {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack {
                            dot(h.pathMTU == nil ? .fair : (h.fragments ? ((h.pathMTU ?? 0) < 1400 ? .poor : .fair) : .good))
                            Text("Largest packet").font(.callout.weight(.semibold))
                            Spacer()
                            Text(h.pathMTU.map { "\(String($0)) of \(String(i)) bytes" } ?? "not measured").font(.callout.weight(.bold)).monospacedDigit()
                        }
                        Text(h.pathMTU == nil ? (h.icmpBlocked ? "Not measurable: it needs pings, which this network blocks." : "Pings marked do-not-split got no answer at any size.")
                             : h.fragments ? "Bigger packets get split or dropped on the way: big transfers can stall."
                             : (h.pathMTU ?? 0) < i ? "A few bytes under full size, as on fibre and DSL lines (PPPoE) or a VPN: normal, connections size their packets to fit."
                             : "Full-size packets get through in one piece: no fragmentation.")
                            .font(.caption).foregroundStyle(.secondary).padding(.leading, 16)
                    }
                }
                Text("Tested \(RelativeDateTimeFormatter().localizedString(for: h.at, relativeTo: Date())); again every 3 minutes (packet size every 30).")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Testing latency and loss…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func metric(_ title: String, ms: Double?, loss: Double?, good: Double, bad: Double, hint: String) -> some View {
        let q: WiFiInfo.Quality = {
            guard let ms, let loss else { return .poor }
            if loss >= 5 || ms >= bad { return .poor }
            if loss > 0 || ms >= good { return .fair }
            return .good
        }()
        return VStack(alignment: .leading, spacing: 1) {
            HStack {
                dot(q)
                Text(title).font(.callout.weight(.semibold))
                Spacer()
                Text(ms.map { "\(Int($0.rounded())) ms" } ?? "no answer").font(.callout.weight(.bold)).monospacedDigit()
                Text(loss.map { "\(Int($0))% loss" } ?? "").font(.caption).foregroundStyle((loss ?? 0) > 0 ? Theme.heat(100) : .secondary)
            }
            Text(hint).font(.caption).foregroundStyle(.secondary).padding(.leading, 16)
        }
    }

    private func dot(_ q: WiFiInfo.Quality) -> some View {
        Circle().fill(q >= .good ? Tab.battery.color : (q == .fair ? Color(hex: "#d97706") : Theme.heat(100))).frame(width: 9, height: 9)
    }
}

// MARK: Who is using it

private struct TopApps: View {
    @ObservedObject var model: Model
    @ObservedObject var store: NetworkStore
    @AppStorage("networkSort") private var sort = "Now"
    @State private var open: String?
    @State private var showAll = false
    static let sorts = ["Now", "Received", "Sent", "Connections"]

    var body: some View {
        let rows = store.apps.sorted { a, b in
            // Tunnels and proxies carry every other app's traffic: listed last, whatever the sort.
            if a.carriesOthers != b.carriesOthers { return b.carriesOthers }
            switch sort {
            case "Received": return a.hourIn > b.hourIn
            case "Sent": return a.hourOut > b.hourOut
            case "Connections": return a.connections > b.connections
            default: return a.down + a.up > b.down + b.up || (a.down + a.up == b.down + b.up && a.totalIn + a.totalOut > b.totalIn + b.totalOut)
            }
        }
        Card(title: "Top talkers", symbol: "person.2.wave.2.fill", tint: netTint,
             trailing: AnyView(Text("\(rows.count) apps").font(.caption).foregroundStyle(.secondary))) {
            ChipPicker(options: Self.sorts, selection: $sort, color: netTint)
            HStack {
                Text("APP").frame(maxWidth: .infinity, alignment: .leading)
                Text("NOW ↓").frame(width: 78, alignment: .trailing)
                Text("NOW ↑").frame(width: 78, alignment: .trailing)
                Text("1 H ↓").frame(width: 76, alignment: .trailing)
                Text("1 H ↑").frame(width: 70, alignment: .trailing)
                Text("CONN.").frame(width: 46, alignment: .trailing)
            }
            .font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            ForEach(rows.prefix(showAll ? 60 : 12), id: \.key) { r in
                VStack(alignment: .leading, spacing: 4) {
                    Button { open = open == r.key ? nil : r.key } label: { row(r) }.buttonStyle(.plain)
                    if open == r.key { detail(r) }
                }
            }
            if rows.count > 12 {
                Button(showAll ? "Show fewer" : "Show all \(rows.count)") { showAll.toggle() }.buttonStyle(.link).font(.caption)
            }
            Text("Now is the last 10 seconds; 1 h is received and sent over the last hour. VPNs, zero trust clients (Zscaler, Netskope) and proxies carry the other apps' traffic, so they are listed last and left out of the network insights. Click an app for the hosts it talks to.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ r: NetworkAnalysis.AppRow) -> some View {
        let sample = r.pids.compactMap(model.sample(pid:)).first
        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                if let s = sample { IconView(icon: IconCache.shared.icon(for: s), size: 18) }
                else { Image(systemName: "gearshape").frame(width: 18).foregroundStyle(.secondary) }
                Text(r.name).font(.callout).lineLimit(1)
                if let s = sample { WhatIsIt(model: model, name: r.name, path: s.path) }
                if r.carriesOthers {
                    Pill(text: "carries all traffic", symbol: "arrow.triangle.branch", color: .secondary, compact: true)
                        .tip("A VPN, zero trust client or proxy: its traffic is the other apps' traffic, counted again")
                }
                Image(systemName: open == r.key ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(IORow.netRate(r.down)).frame(width: 78, alignment: .trailing)
            Text(IORow.netRate(r.up)).frame(width: 78, alignment: .trailing)
                .foregroundStyle(r.up >= 1_000_000 ? Color(hex: "#d97706") : .primary)
            Text(bytes(r.hourIn)).frame(width: 76, alignment: .trailing)
            Text(bytes(r.hourOut)).frame(width: 70, alignment: .trailing)
            Text("\(r.connections)").frame(width: 46, alignment: .trailing)
        }
        .font(.caption.weight(.medium)).monospacedDigit()
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func detail(_ r: NetworkAnalysis.AppRow) -> some View {
        let pids = Set(r.pids)
        let hosts = store.flows.filter { pids.contains($0.pid) }.prefix(8)
        let conns = store.tracker.open.filter { pids.contains($0.pid) }
        VStack(alignment: .leading, spacing: 3) {
            if hosts.isEmpty {
                Text("\(conns.count) open connection\(conns.count == 1 ? "" : "s"), no data moved in the last hour.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(hosts), id: \.host) { f in
                HStack {
                    Text(store.label(f.host)).font(.caption).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Text("↓ \(bytes(f.rx))  ↑ \(bytes(f.tx))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if let s = r.pids.compactMap(model.sample(pid:)).first, s.pid != getpid(), Safety.canKillManually(s) {
                FixButtons(model: model, fixes: [.quit(pids: r.pids, name: r.name)])
            }
        }
        .padding(8).padding(.leading, 18)
        .background(RoundedRectangle(cornerRadius: 8).fill(netTint.opacity(0.06)))
    }
}

/// Always on: where this Mac's traffic went in the last hour, on a world map, with anything on
/// a threat list, a Tor relay or a watched country called out.
private struct TrafficMapCard: View {
    @ObservedObject var store: NetworkStore
    @ObservedObject var intel = ThreatIntelStore.shared

    var body: some View {
        let summary = intel.summarize(Contacts.traffic(flows: store.flows, problems: store.problems))
        let flagged = summary.concerns.count
        Card(title: "Traffic map, last hour", symbol: "globe.europe.africa.fill", tint: netTint,
             trailing: AnyView(Text(flagged == 0 ? "\(summary.countries.count) \(summary.countries.count == 1 ? "country" : "countries") · nothing flagged" : "\(flagged) worth a look")
                .font(.callout.weight(.semibold))
                .foregroundStyle(flagged == 0 ? Tab.battery.color : (summary.concerns.contains(where: \.serious) ? Theme.heat(100) : Color(hex: "#d97706"))))) {
            if intel.geo == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading the country map and threat lists, a second or two.").font(.callout).foregroundStyle(.secondary)
                }
            } else {
                ContactsPanel(summary: summary, names: store.names)
            }
        }
        .onAppear { intel.load() }
    }
}

private struct TopHosts: View {
    @ObservedObject var store: NetworkStore

    var body: some View {
        var acc: [String: (rx: UInt64, tx: UInt64, apps: Set<String>)] = [:]
        for f in store.flows {
            var a = acc[f.host] ?? (0, 0, [])
            a.rx += f.rx; a.tx += f.tx
            a.apps.insert(store.appName(pid: f.pid, fallback: f.process))
            acc[f.host] = a
        }
        let rows = acc.sorted { $0.value.rx + $0.value.tx > $1.value.rx + $1.value.tx }.prefix(10)
        return Card(title: "Where the data goes, last hour", symbol: "globe", tint: netTint) {
            if rows.isEmpty { Text("Measuring…").font(.caption).foregroundStyle(.secondary) }
            ForEach(Array(rows), id: \.key) { host, v in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(store.label(host)).font(.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Text(v.apps.sorted().joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text("↓ \(bytes(v.rx))").frame(width: 80, alignment: .trailing)
                    Text("↑ \(bytes(v.tx))").frame(width: 80, alignment: .trailing)
                }
                .font(.caption.weight(.medium)).monospacedDigit()
            }
            Text("Counted from each connection's own byte counters, so traffic through a VPN shows its real destination where the VPN keeps it visible.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Failing connections

private struct ProblemsCard: View {
    @ObservedObject var model: Model
    @ObservedObject var store: NetworkStore

    var body: some View {
        let list = store.problems
        Card(title: "Connections that failed, last hour", symbol: "exclamationmark.arrow.triangle.2.circlepath", tint: netTint,
             trailing: AnyView(Text(list.isEmpty ? "none" : "\(list.reduce(0) { $0 + $1.count }) in \(list.count) places")
                .font(.caption.weight(.semibold)).foregroundStyle(list.isEmpty ? Tab.battery.color : Color(hex: "#d97706")))) {
            if list.isEmpty {
                Text("No secure connection has dropped within seconds and nothing has gone unanswered. Checked every 3 seconds.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(list.prefix(12)) { p in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: p.kind == .shortTLS ? "lock.slash.fill" : "network.slash")
                        .foregroundStyle(p.count >= 8 ? Color(hex: "#d97706") : .secondary).frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(p.process) → \(p.host):\(p.port)").font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Text(p.kind == .shortTLS ? "Secure connection dropped within seconds, almost nothing received" : "Tried to connect, no answer")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("×\(p.count)").font(.callout.weight(.bold)).monospacedDigit()
                    Text(RelativeDateTimeFormatter().localizedString(for: p.last, relativeTo: Date())).font(.caption).foregroundStyle(.secondary)
                        .frame(width: 80, alignment: .trailing)
                }
            }
            Text("A secure (TLS) connection that closes before any data arrives usually means a refused handshake: an untrusted certificate (often a VPN or proxy inspecting traffic), a blocked address, a wrong clock, or a server turning the app away. One or two are normal; dozens to the same place are not.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}


// MARK: The doctor

private func good(_ ok: Bool?) -> Color { ok == nil ? .secondary : (ok! ? Tab.battery.color : Theme.heat(100)) }

private struct DNSDoctorCard: View {
    @ObservedObject var store: NetworkStore

    var body: some View {
        Card(title: "DNS doctor", symbol: "text.magnifyingglass", tint: netTint,
             trailing: AnyView(HStack(spacing: 6) {
                 RowButton(title: "Map a name…", symbol: "point.3.connected.trianglepath.dotted", color: netTint) { DNSMapWindow.show() }
                 if store.doctorRunning { BusyButton(title: "Checking…") }
                 else { RowButton(title: "Check now", symbol: "arrow.clockwise", color: netTint) { store.runDNSDoctor() } }
             })) {
            if let d = store.dns {
                Text("EACH SERVER").sectionLabel()
                ForEach(Array(d.servers.enumerated()), id: \.offset) { i, s in
                    HStack(spacing: 8) {
                        Circle().fill(s.status == nil ? Theme.heat(100) : ((s.ms ?? 0) >= 300 ? Color(hex: "#d97706") : Tab.battery.color)).frame(width: 8, height: 8)
                        Text(s.address).font(.callout.monospaced()).textSelection(.enabled)
                        Text(s.domain.map { "only for \(Model.publicShots ? "corp.example and 5 more work domains" : $0)" } ?? (i == 0 ? "asked first" : "fallback")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(s.status == nil ? "no answer" : "\(s.ms ?? 0) ms").font(.callout.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(s.status == nil ? Theme.heat(100) : .primary)
                    }
                }
                Text("CHECKS").sectionLabel().padding(.top, 4)
                check(!d.captive, d.captive ? "A sign-in page is in the way" : "No sign-in page in the way")
                check(d.madeUp.isEmpty, d.madeUp.isEmpty ? "Made-up names are refused, as they should be" : "Made-up names get an answer (\(d.madeUp.first ?? "")): lookups are redirected")
                if let h = d.workHost {
                    check(d.workResolved, d.workResolved == true ? "\(h) resolves (\(d.workMs ?? 0) ms)" : "\(h) does not resolve")
                } else {
                    Text("Add a work name to check (an intranet or Jira host) in Settings, Network.").font(.caption).foregroundStyle(.secondary)
                }
                if !d.splitDomains.isEmpty {
                    Text("Sent to the VPN's servers: \(Model.publicShots ? "corp.example, intranet.example" : d.splitDomains.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !d.hosts.isEmpty {
                    Text("/etc/hosts: " + d.hosts.map { "\($0.names.joined(separator: " ")) → \($0.address)" }.joined(separator: "; "))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            } else {
                Text("Checking every DNS server…").font(.caption).foregroundStyle(.secondary)
            }
            DNSHistoryChart(history: store.dnsHistory)
        }
    }

    private func check(_ ok: Bool?, _ text: String) -> some View {
        Label(text, systemImage: ok == true ? "checkmark.circle.fill" : (ok == nil ? "circle.dashed" : "exclamationmark.triangle.fill"))
            .font(.caption).foregroundStyle(good(ok))
    }
}

private struct DNSHistoryChart: View {
    let history: DNSHistory
    var body: some View {
        let hours = history.hours(at: Date())
        let fails = hours.reduce(0) { $0 + $1.failed }, slow = hours.reduce(0) { $0 + $1.slow }
        let total = hours.reduce(0) { $0 + $1.lookups }
        VStack(alignment: .leading, spacing: 4) {
            Text("LAST 24 HOURS: \(total) LOOKUPS, \(fails) FAILED, \(slow) SLOW").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            Chart(hours, id: \.start) { h in
                BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("Lookups", h.lookups - h.failed - h.slow))
                    .foregroundStyle(Tab.battery.color.opacity(0.5))
                BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("Lookups", h.slow)).foregroundStyle(Color(hex: "#d97706"))
                BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("Lookups", h.failed)).foregroundStyle(Theme.heat(100))
            }
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 2)) { _ in
                    AxisTick()
                    AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(), centered: false).font(.caption)
                }
            }
            .frame(height: 64)
            Text("A lookup every 3 minutes through the Mac's own resolver. Red failed, amber took over a second.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }
}

private struct SpeedCard: View {
    @ObservedObject var store: NetworkStore

    var body: some View {
        Card(title: "Speed test", symbol: "speedometer", tint: netTint,
             trailing: AnyView(Group {
                 if store.speedRunning { BusyButton(title: "Testing… 20 s") }
                 else { RowButton(title: store.speed == nil ? "Run" : "Run again", symbol: "play.fill", color: netTint) { store.runSpeedTest() } }
             }), fill: true) {
            if let s = store.speed {
                HStack(spacing: 14) {
                    stat("arrow.down", SpeedResult.mbps(s.down), "download")
                    stat("arrow.up", SpeedResult.mbps(s.up), "upload")
                }
                if let r = s.responsiveness {
                    let color = r == .high ? Tab.battery.color : (r == .medium ? Color(hex: "#d97706") : Theme.heat(100))
                    HStack {
                        Circle().fill(color).frame(width: 9, height: 9)
                        Text("Responsiveness: \(r.label)").font(.callout.weight(.semibold))
                        Spacer()
                        Text("\(Int(s.rpm ?? 0)) RPM").font(.callout.weight(.bold)).monospacedDigit()
                    }
                    Text(r == .high ? "Calls stay smooth even while something downloads."
                         : "While the line is busy, each packet waits about \(Int(s.loadedDelay ?? 0)) ms (idle \(Int(s.idleRTT ?? 0)) ms): \(r == .low ? "calls will stutter" : "calls may stutter") during downloads.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Text("Tested \(RelativeDateTimeFormatter().localizedString(for: s.at, relativeTo: Date()))\(s.proxied ? ", through a proxy" : "") with macOS's networkQuality, against Apple's servers.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Measures download, upload and how responsive the line stays under load, which is what makes calls stutter. Takes about 20 seconds and moves a few hundred MB.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func stat(_ symbol: String, _ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(value, systemImage: symbol).font(.system(size: 18, weight: .bold, design: .rounded)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct InspectionCard: View {
    @ObservedObject var store: NetworkStore
    @State private var copied = false

    var body: some View {
        Card(title: "HTTPS inspection", symbol: "eye.fill", tint: netTint,
             trailing: AnyView(Group {
                 if store.inspecting { BusyButton(title: "Checking…") }
                 else { RowButton(title: "Check", symbol: "arrow.clockwise", color: netTint) { store.checkInspection() } }
             }), fill: true) {
            if let i = store.inspection {
                Label(i.intercepted ? "Inspected: \(i.host) is signed by \(i.root)" : "Not inspected: \(i.host) is signed by \(i.root)",
                      systemImage: i.intercepted ? "eye.trianglebadge.exclamationmark.fill" : "checkmark.shield.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(i.intercepted ? Color(hex: "#d97706") : Tab.battery.color)
                    .fixedSize(horizontal: false, vertical: true)
                if i.intercepted {
                    Text("Tools with their own trust list need this certificate:").font(.caption).foregroundStyle(.secondary)
                    ForEach(store.tools) { t in
                        Label(t.tool + (t.configured ? ": \(t.how)" : ": not set up"), systemImage: t.configured ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.caption).foregroundStyle(t.configured ? Tab.battery.color : Theme.heat(100))
                    }
                    if store.tools.contains(where: { !$0.configured }) {
                        HStack {
                            if store.exportedPEM == nil {
                                RowButton(title: "Export certificate", symbol: "square.and.arrow.down", color: netTint, filled: true) {
                                    Confirm.ask("Export the inspection certificate?", "Saves the certificate that signs inspected HTTPS as a file your tools can point at.",
                                                symbol: "square.and.arrow.down", tint: netTint,
                                                points: ["Written to \(NetworkStore.pemURL.path).", "Nothing on the Mac is changed: each tool only trusts it once you add the setup line."],
                                                undo: "Delete the file to undo.", button: "Export") { store.exportCertificate() }
                                }
                            } else {
                                RowButton(title: copied ? "Copied" : "Copy setup lines", symbol: copied ? "checkmark" : "doc.on.doc", color: netTint, filled: true) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(store.setupLines, forType: .string)
                                    copied = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                                }
                                RowButton(title: "Show file", symbol: "folder", color: netTint) {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: store.exportedPEM!)])
                                }
                            }
                        }
                        Text(store.exportedPEM == nil ? "Saves it as a .pem file the tools can read."
                             : "Paste the lines into ~/.zshrc (git's runs once in Terminal), then open a new Terminal window.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("Checked github.com, npm and PyPI: they reach this Mac signed by authorities that ship with macOS, so nothing in between decrypts them.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Checking who signs github.com, npm and PyPI…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}


/// A note that something is under way: a turning hourglass and a bar sweeping under the words,
/// so it is plain the work has not stalled. Animated by Core Animation, not redrawn per frame.
struct WorkingNote: View {
    let text: String
    let tint: Color
    @State private var turn = false
    @State private var sweep = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "hourglass")
                    .font(.callout.weight(.bold))
                    .rotationEffect(.degrees(turn ? 180 : 0))
                    .animation(.easeInOut(duration: 0.9).delay(0.6).repeatForever(autoreverses: false), value: turn)
                Text(text).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(tint)
            GeometryReader { g in
                let w = max(60, g.size.width * 0.3)
                ZStack(alignment: .leading) {
                    Capsule().fill(tint.opacity(0.15))
                    Capsule()
                        .fill(LinearGradient(colors: [tint.opacity(0), tint, tint.opacity(0)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: w)
                        .offset(x: sweep ? g.size.width : -w)
                        .animation(.easeInOut(duration: 1.6).repeatForever(autoreverses: false), value: sweep)
                }
                .clipShape(Capsule())
            }
            .frame(height: 4)
        }
        .onAppear { turn = true; sweep = true }
        .accessibilityElement(children: .combine)
    }
}
