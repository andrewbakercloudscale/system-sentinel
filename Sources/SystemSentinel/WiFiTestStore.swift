import AppKit
import Charts
import CoreWLAN
import SentinelCore
import SwiftUI

/// Wi-Fi test: once a second for a minute or longer, the signal, noise and link speed from
/// CoreWLAN and a ping to the router, then a scan of the networks around. Says how strong the
/// Wi-Fi is and how steady, and what to do.
@MainActor
final class WiFiTestStore: ObservableObject {
    static let shared = WiFiTestStore()

    @Published private(set) var test: WiFiTest?
    @Published private(set) var running = false
    @Published private(set) var scanning = false
    @Published private(set) var started: Date?
    @Published private(set) var planned = 300
    @Published private(set) var failed: String?
    @AppStorage("wifiTestDuration.v3") var duration = "5 min"
    private var generation = 0
    /// The always-on graph: the last two minutes, read once a second while the Wi-Fi card is on
    /// screen and no test runs. Not recorded: a test, or Run All Tests, records into the report.
    @Published private(set) var live = WiFiTest()
    private var liveViewers = 0
    private var liveGen = 0
    static let liveWindow = 300.0
    /// Live readings count seconds from here, so a pause (a test, the tab closed) leaves a gap.
    private let liveEpoch = Date()

    static let durations = ["1 min", "2 min", "5 min", "15 min"]
    static func seconds(_ d: String) -> Int { d == "1 min" ? 60 : d == "5 min" ? 300 : d == "15 min" ? 900 : d == "2 min" ? 120 : 300 }
    /// The length shown while a test runs: the one it was started with.
    static func label(_ s: Int) -> String { durations.first { seconds($0) == s } ?? "\(s / 60) min" }

    var elapsed: Int { test?.samples.count ?? 0 }

    /// `seconds` overrides the chosen length for this run only (the health report asks its own).
    func start(seconds override: Int? = nil) {
        guard !running else { return }
        guard let w = NetworkStore.readWiFi() else {
            failed = "Wi-Fi is off or not connected. Join a Wi-Fi network, then run the test."
            return
        }
        failed = nil
        generation += 1
        let gen = generation
        let seconds = override ?? Self.seconds(duration)
        planned = seconds
        started = Date()
        running = true
        test = WiFiTest(ssid: w.info.ssid, router: nil, width: w.info.width)
        let iface = w.interface
        Task.detached(priority: .utility) { await self.run(iface: iface, seconds: seconds, gen: gen) }
    }

    func stop() {
        guard running else { return }
        generation += 1
        running = false
        // What was measured so far still counts; the scan still runs.
        scan(gen: generation)
    }

    private nonisolated func run(iface: String, seconds: Int, gen: Int) async {
        // The Wi-Fi port's own router, even when a VPN carries the default route.
        let router = sh("/usr/sbin/ipconfig", ["getoption", iface, "router"], timeout: 3).trimmingCharacters(in: .whitespacesAndNewlines)
        let gateway = router.isEmpty || router.contains(" ") ? nil : router
        await MainActor.run { if self.generation == gen { self.test?.router = gateway } }
        let t0 = Date()
        for n in 0..<seconds {
            guard await MainActor.run(body: { self.generation == gen }) else { return }
            let tick = Date()
            let s = await Self.sample(iface: iface, gateway: gateway, since: t0)
            let more = await MainActor.run { () -> Bool in
                guard self.generation == gen else { return false }
                self.test?.samples.append(s)
                return true
            }
            guard more, n < seconds - 1 else { break }
            let wait = 1 - Date().timeIntervalSince(tick)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        }
        await MainActor.run {
            guard self.generation == gen else { return }
            self.running = false
            self.scan(gen: gen)
        }
    }

    /// One second's reading: the radio from CoreWLAN and one ping to the router.
    private nonisolated static func sample(iface: String, gateway: String?, since t0: Date) async -> WiFiSample {
        async let ping: Double? = gateway.flatMap { g in
            let p = CheckParse.ping(sh("/sbin/ping", ["-c", "1", "-t", "1", g], timeout: 2))
            return (p?.loss ?? 100) < 100 ? p?.avg : nil
        }
        let i = CWWiFiClient.shared().interface(withName: iface)
        let on = i.map { $0.powerOn() && $0.rssiValue() != 0 } ?? false
        let ch = on ? i?.wlanChannel() : nil
        let band: Double? = {
            switch ch?.channelBand { case .band2GHz: 2.4; case .band5GHz: 5; case .band6GHz: 6; default: nil }
        }()
        let ms = await ping
        return WiFiSample(t: Date().timeIntervalSince(t0), rssi: on ? i?.rssiValue() : nil, noise: on ? i?.noiseMeasurement() : nil,
                          txRate: on ? i?.transmitRate() : nil, channel: ch?.channelNumber, band: band,
                          bssid: on ? i?.bssid() : nil, routerMs: ms)
    }

    /// The card came on screen or went away: the live graph reads only while someone looks.
    func watchLive(_ on: Bool) {
        liveViewers = max(0, liveViewers + (on ? 1 : -1))
        liveGen += 1
        guard liveViewers > 0, let w = NetworkStore.readWiFi() else { return }
        let gen = liveGen
        let iface = w.interface
        if live.ssid != w.info.ssid { live = WiFiTest(ssid: w.info.ssid, router: nil, width: w.info.width) }
        Task.detached(priority: .utility) { await self.liveLoop(iface: iface, gen: gen) }
    }

    private nonisolated func liveLoop(iface: String, gen: Int) async {
        let router = sh("/usr/sbin/ipconfig", ["getoption", iface, "router"], timeout: 3).trimmingCharacters(in: .whitespacesAndNewlines)
        let gateway = router.isEmpty || router.contains(" ") ? nil : router
        await MainActor.run { if self.liveGen == gen { self.live.router = gateway } }
        let t0 = await MainActor.run { self.liveEpoch }
        while await MainActor.run(body: { self.liveGen == gen }) {
            let tick = Date()
            // A test reads the same radio once a second already: the live graph waits.
            if await MainActor.run(body: { !self.running }) {
                let s = await Self.sample(iface: iface, gateway: gateway, since: t0)
                await MainActor.run {
                    guard self.liveGen == gen else { return }
                    self.live.samples.append(s)
                    let cut = s.t - Self.liveWindow
                    if let f = self.live.samples.first, f.t < cut { self.live.samples.removeAll { $0.t < cut } }
                }
            }
            let wait = 1 - Date().timeIntervalSince(tick)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        }
    }

    /// The networks around, last: a scan makes the radio leave the channel for a moment.
    private func scan(gen: Int) {
        scanning = true
        Task.detached(priority: .utility) {
            let found = (try? CWWiFiClient.shared().interface()?.scanForNetworks(withSSID: nil)) ?? []
            let current = CWWiFiClient.shared().interface()?.bssid()
            let masked = await MainActor.run { Model.publicShots }
            var list = found.compactMap { n -> WiFiNeighbour? in
                guard let c = n.wlanChannel, n.bssid == nil || n.bssid != current else { return nil }
                let band: Double? = {
                    switch c.channelBand { case .band2GHz: 2.4; case .band5GHz: 5; case .band6GHz: 6; default: nil }
                }()
                return WiFiNeighbour(ssid: n.ssid, channel: c.channelNumber, band: band, rssi: n.rssiValue)
            }
            if masked {
                list = list.enumerated().map { i, x in WiFiNeighbour(ssid: x.ssid == nil ? nil : "Nearby network \(i + 1)", channel: x.channel, band: x.band, rssi: x.rssi) }
            }
            await MainActor.run {
                self.scanning = false
                if self.test != nil { self.test?.neighbours = list }
            }
        }
    }
}

struct WiFiTestCard: View {
    @ObservedObject var store = WiFiTestStore.shared
    @State private var copied = false
    @State private var wait = false
    private let tint = Tab.network.color

    var body: some View {
        Card(title: "Wi-Fi test: strength and consistency", symbol: "wifi", tint: tint, trailing: AnyView(trailing)) {
            HStack(spacing: 8) {
                Text("Run for").font(.callout).foregroundStyle(.secondary)
                ChipPicker(options: WiFiTestStore.durations,
                           selection: Binding(get: { store.running ? WiFiTestStore.label(store.planned) : store.duration }, set: { store.duration = $0 }),
                           color: tint)
                    .disabled(store.running)
                    .tip("Longer tests catch drops and swings that come and go. Stay where you normally work.")
                Spacer()
                startStop
            }
            if let f = store.failed {
                Text(f).font(.callout.weight(.semibold)).foregroundStyle(Theme.heat(100))
            }
            if wait {
                Label("Wait until the test is complete: the report is ready when it finishes.", systemImage: "hourglass")
                    .font(.callout.weight(.semibold)).foregroundStyle(Color(hex: "#d97706"))
            }
            if !store.running { liveGraph }
            if let t = store.test, !t.samples.isEmpty {
                if store.running {
                    Text("Measuring once a second: stay where you normally work and use the Mac as usual.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    let v = t.verdict()
                    InsightVerdictView(ok: v.ok, text: v.text)
                }
                if store.running {
                    WiFiTestCharts(test: t, xRange: 0 ... Double(store.planned))
                } else {
                    Text("Last test\(store.started.map { ", " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "")").font(.callout.weight(.bold))
                    WiFiTestCharts(test: t)
                }
                ForEach(Array(t.tables().enumerated()), id: \.offset) { _, tb in InsightTableView(table: tb) }
                if store.scanning {
                    Label("Scanning the networks around…", systemImage: "antenna.radiowaves.left.and.right").font(.callout).foregroundStyle(.secondary)
                }
                if !store.running {
                    let steps = t.verdict().steps
                    VStack(alignment: .leading, spacing: 4) {
                        Text("What to do").font(.callout.weight(.bold))
                        ForEach(Array(steps.enumerated()), id: \.offset) { n, s in
                            Text("\(n + 1). \(s)").font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                Text("Measures your Wi-Fi once a second while you work: signal strength, how far it is above the noise, link speed, drops, and the delay and loss to the router itself, which is the Wi-Fi alone, not the internet line. Then it scans the networks around for a crowded channel, and says whether there is a problem and what to do.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Always on: the signal now, the last two minutes. Run a test to record it into the report.
    @ViewBuilder
    private var liveGraph: some View {
        let l = store.live
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(WiFiTestCharts.green).frame(width: 8, height: 8)
                Text("Live now\(l.ssid.map { " on \($0)" } ?? ""): the last 5 minutes").font(.callout.weight(.bold))
                if let r = l.samples.last?.rssi {
                    Text("\(r) dBm").font(.callout.weight(.bold)).monospacedDigit().foregroundStyle(WiFiTestCharts.signalColor(r))
                }
            }
            if l.samples.isEmpty {
                Text("Reading the Wi-Fi…").font(.callout).foregroundStyle(.secondary)
            } else {
                let end = max(l.samples.last?.t ?? 0, WiFiTestStore.liveWindow)
                WiFiTestCharts(test: l, xRange: end - WiFiTestStore.liveWindow ... end, agoFrom: end)
            }
            Text("Shown, not recorded. Start test, or Run All Tests, records the Wi-Fi into the report.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear { store.watchLive(true) }
        .onDisappear { store.watchLive(false) }
    }

    @ViewBuilder
    private var trailing: some View {
        HStack(spacing: 6) {
            RowButton(title: copied ? "Copied" : "Copy report", symbol: copied ? "checkmark" : "doc.on.doc", color: Theme.trends) {
                guard let t = store.test, !store.running, !t.samples.isEmpty else { hold(); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(t.report(at: store.started ?? Date()), forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
            }
            .tip("Copy the results as text, for IT or whoever set up the Wi-Fi")
        }
    }

    /// Start, or Stop with the time run: beside the duration it runs for.
    @ViewBuilder
    private var startStop: some View {
        if store.running {
            RowButton(title: "Stop  \(clock(store.elapsed)) / \(clock(store.planned))", symbol: "stop.fill", color: Theme.heat(100), filled: true) { store.stop() }
                .tip("Stop now and judge what was measured")
        } else {
            RowButton(title: store.test == nil ? "Start test" : "Run again", symbol: "play.fill", color: tint, filled: true) { store.start() }
                .tip("Measure the Wi-Fi once a second for \(store.duration)")
        }
    }

    private func hold() {
        NSSound.beep()
        wait = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { wait = false }
    }

    private func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
}

/// Signal and router delay, second by second, on red, amber and green bands with the limits
/// marked, each reading coloured by its band; drops and lost pings as red lines. Also in the PDF.
struct WiFiTestCharts: View {
    let test: WiFiTest
    /// While a test runs (or before one), the whole planned length along the bottom, so the
    /// graph fills in from left to right instead of stretching.
    var xRange: ClosedRange<Double>? = nil
    /// The live graph: seconds before now along the bottom, instead of seconds since the start.
    var agoFrom: Double? = nil
    var printable = false

    static let green = Color(hex: "#16a34a")
    static let amber = Color(hex: "#d97706")
    static let red = Color(hex: "#dc2626")

    static func signalColor(_ dBm: Int) -> Color { dBm >= -67 ? green : dBm >= -75 ? amber : red }
    static func delayColor(_ ms: Double) -> Color { ms < 10 ? green : ms < 50 ? amber : red }

    var body: some View {
        let t = test
        let titleFont: Font = printable ? .system(size: 9, weight: .semibold) : .callout.weight(.semibold)
        let axisFont: Font = printable ? .system(size: 7) : .caption
        let h: CGFloat = printable ? 110 : 130
        let xr = xRange ?? 0 ... max(t.samples.last?.t ?? 0, 10)
        let top = max(25, (t.samples.compactMap(\.routerMs).max() ?? 0) * 1.15)
        // A strong signal (-29 dBm right beside the router) is above the usual -30 top: the scale
        // grows to fit it, in steps of 5, so the line never runs over the title.
        let strongest = t.samples.compactMap(\.rssi).max() ?? -95
        let ceiling = Double(min(0, max(-30, Int((Double(strongest + 5) / 5).rounded(.up)) * 5)))
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Signal strength (dBm)").font(titleFont)
                    Chart {
                        RectangleMark(yStart: .value("", -67), yEnd: .value("", ceiling)).foregroundStyle(Self.green.opacity(0.16))
                        RectangleMark(yStart: .value("", -75), yEnd: .value("", -67)).foregroundStyle(Self.amber.opacity(0.18))
                        RectangleMark(yStart: .value("", -95), yEnd: .value("", -75)).foregroundStyle(Self.red.opacity(0.16))
                        RuleMark(y: .value("", -67)).foregroundStyle(Self.green).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        RuleMark(y: .value("", -75)).foregroundStyle(Self.red).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        ForEach(Array(t.samples.enumerated()), id: \.offset) { _, s in
                            if let r = s.rssi {
                                LineMark(x: .value("s", s.t), y: .value("dBm", r)).foregroundStyle(Color.primary.opacity(0.35))
                                PointMark(x: .value("s", s.t), y: .value("dBm", r)).foregroundStyle(Self.signalColor(r)).symbolSize(printable ? 10 : 18)
                            } else {
                                RuleMark(x: .value("s", s.t)).foregroundStyle(Self.red).lineStyle(StrokeStyle(lineWidth: 2))
                            }
                        }
                    }
                    .chartYScale(domain: -95 ... ceiling)
                    .chartPlotStyle { $0.clipped() }
                    .chartXScale(domain: xr)
                    .chartXAxis { xAxis(axisFont, range: xr) }
                    .chartYAxis { AxisMarks(values: [-90, -75, -67, -50, -40, -30, -20, -10].filter { Double($0) <= ceiling }) { AxisGridLine(); AxisValueLabel().font(axisFont) } }
                    .frame(height: h)
                    legend([(Self.green, "Good: -67 dBm or stronger"), (Self.amber, "Fair: -75 to -67"), (Self.red, "Weak: below -75, or dropped")])
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Delay to the router (ms)").font(titleFont)
                    Chart {
                        RectangleMark(yStart: .value("", 0), yEnd: .value("", 10)).foregroundStyle(Self.green.opacity(0.16))
                        RectangleMark(yStart: .value("", 10), yEnd: .value("", min(50, top))).foregroundStyle(Self.amber.opacity(0.18))
                        RuleMark(y: .value("", 10)).foregroundStyle(Self.green).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        if top > 50 {
                            RectangleMark(yStart: .value("", 50), yEnd: .value("", top)).foregroundStyle(Self.red.opacity(0.16))
                            RuleMark(y: .value("", 50)).foregroundStyle(Self.red).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        }
                        ForEach(Array(t.samples.enumerated()), id: \.offset) { _, s in
                            if let ms = s.routerMs {
                                BarMark(x: .value("s", s.t), y: .value("ms", ms), width: 2).foregroundStyle(Self.delayColor(ms))
                            } else if t.router != nil {
                                RuleMark(x: .value("s", s.t)).foregroundStyle(Self.red).lineStyle(StrokeStyle(lineWidth: 2))
                            }
                        }
                    }
                    .chartYScale(domain: 0...top)
                    .chartPlotStyle { $0.clipped() }
                    .chartXScale(domain: xr)
                    .chartXAxis { xAxis(axisFont, range: xr) }
                    .chartYAxis { AxisMarks(values: [0, 10, 20, 50, 100, 200, 500].filter { $0 <= top }) { AxisGridLine(); AxisValueLabel().font(axisFont) } }
                    .frame(height: h)
                    legend([(Self.green, "Quick: under 10 ms"), (Self.amber, "Slow at times: 10 to 50"), (Self.red, "Slow: 50+, or lost")])
                }
            }
            Text("Seconds along the bottom. Each reading is coloured by its band; a full-height red line means the Wi-Fi dropped or a ping to the router was lost.")
                .font(printable ? .system(size: 8.5) : .callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func xAxis(_ font: Font, range: ClosedRange<Double>? = nil) -> some AxisContent {
        AxisMarks { v in
            AxisValueLabel {
                // A label at either end is centred on the edge, so half of it was cut off ("-5"):
                // only the labels well inside the chart are shown.
                if let x = v.as(Double.self), let r = range, x - r.lowerBound < (r.upperBound - r.lowerBound) * 0.06 || r.upperBound - x < (r.upperBound - r.lowerBound) * 0.06 {
                    EmptyView()
                } else if let end = agoFrom, let x = v.as(Double.self) {
                    let ago = Int((end - x).rounded())
                    Text(ago <= 0 ? "now" : "-\(ago)s").font(font)
                } else if let x = v.as(Double.self) {
                    Text("\(Int(x))").font(font)
                }
            }
        }
    }

    private func legend(_ items: [(Color, String)]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { ForEach(Array(items.enumerated()), id: \.offset) { _, i in key(i.0, i.1) } }
            VStack(alignment: .leading, spacing: 2) { ForEach(Array(items.enumerated()), id: \.offset) { _, i in key(i.0, i.1) } }
        }
    }

    private func key(_ c: Color, _ s: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 10)
            Text(s).font(printable ? .system(size: 8, weight: .medium) : .callout.weight(.medium)).fixedSize()
        }
    }
}
