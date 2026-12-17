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
    @Published private(set) var planned = 60
    @Published private(set) var failed: String?
    @AppStorage("wifiTestDuration") var duration = "1 min"
    private var generation = 0

    static let durations = ["1 min", "5 min", "15 min"]
    static func seconds(_ d: String) -> Int { d == "5 min" ? 300 : d == "15 min" ? 900 : 60 }

    var elapsed: Int { test?.samples.count ?? 0 }

    func start() {
        guard !running else { return }
        guard let w = NetworkStore.readWiFi() else {
            failed = "Wi-Fi is off or not connected. Join a Wi-Fi network, then run the test."
            return
        }
        failed = nil
        generation += 1
        let gen = generation
        let seconds = Self.seconds(duration)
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
            let s = WiFiSample(t: Date().timeIntervalSince(t0), rssi: on ? i?.rssiValue() : nil, noise: on ? i?.noiseMeasurement() : nil,
                               txRate: on ? i?.transmitRate() : nil, channel: ch?.channelNumber, band: band,
                               bssid: on ? i?.bssid() : nil, routerMs: ms)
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

    /// The networks around, last: a scan makes the radio leave the channel for a moment.
    private func scan(gen: Int) {
        scanning = true
        Task.detached(priority: .utility) {
            let found = (try? CWWiFiClient.shared().interface()?.scanForNetworks(withSSID: nil)) ?? []
            let current = CWWiFiClient.shared().interface()?.bssid()
            let list = found.compactMap { n -> WiFiNeighbour? in
                guard let c = n.wlanChannel, n.bssid == nil || n.bssid != current else { return nil }
                let band: Double? = {
                    switch c.channelBand { case .band2GHz: 2.4; case .band5GHz: 5; case .band6GHz: 6; default: nil }
                }()
                return WiFiNeighbour(ssid: n.ssid, channel: c.channelNumber, band: band, rssi: n.rssiValue)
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
                ChipPicker(options: WiFiTestStore.durations, selection: $store.duration, color: tint)
                    .disabled(store.running)
                    .tip("Longer tests catch drops and swings that come and go. Stay where you normally work.")
                startStop
                Spacer()
            }
            if let f = store.failed {
                Text(f).font(.callout.weight(.semibold)).foregroundStyle(Theme.heat(100))
            }
            if wait {
                Label("Wait until the test is complete: the report is ready when it finishes.", systemImage: "hourglass")
                    .font(.callout.weight(.semibold)).foregroundStyle(Color(hex: "#d97706"))
            }
            if let t = store.test, !t.samples.isEmpty {
                if store.running {
                    Text("Measuring once a second: stay where you normally work and use the Mac as usual.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    let v = t.verdict()
                    InsightVerdictView(ok: v.ok, text: v.text)
                }
                WiFiTestCharts(test: t)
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

/// Signal and router delay, second by second; lost pings and drops in red. Also drawn in the PDF.
struct WiFiTestCharts: View {
    let test: WiFiTest
    var printable = false
    private let tint = Tab.network.color

    var body: some View {
        let t = test
        let titleFont: Font = printable ? .system(size: 9, weight: .semibold) : .callout.weight(.semibold)
        let axisFont: Font = printable ? .system(size: 7) : .caption
        VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Signal (dBm), higher is better").font(titleFont)
                Chart {
                    RectangleMark(yStart: .value("", -67), yEnd: .value("", -30)).foregroundStyle(Color(hex: "#16a34a").opacity(0.10))
                    RectangleMark(yStart: .value("", -75), yEnd: .value("", -67)).foregroundStyle(Color(hex: "#d97706").opacity(0.10))
                    RectangleMark(yStart: .value("", -95), yEnd: .value("", -75)).foregroundStyle(Color(hex: "#dc2626").opacity(0.10))
                    ForEach(Array(t.samples.enumerated()), id: \.offset) { _, s in
                        if let r = s.rssi {
                            LineMark(x: .value("s", s.t), y: .value("dBm", r)).foregroundStyle(tint)
                        } else {
                            RuleMark(x: .value("s", s.t)).foregroundStyle(Color(hex: "#dc2626"))
                        }
                    }
                }
                .chartYScale(domain: -95 ... -30)
                .chartXAxis { AxisMarks { AxisValueLabel().font(axisFont) } }
                .chartYAxis { AxisMarks(values: [-90, -75, -67, -55, -40]) { AxisGridLine(); AxisValueLabel().font(axisFont) } }
                .frame(height: printable ? 110 : 120)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Delay to the router (ms), lower is better").font(titleFont)
                let top = max(20, (t.samples.compactMap(\.routerMs).max() ?? 20) * 1.1)
                Chart {
                    ForEach(Array(t.samples.enumerated()), id: \.offset) { _, s in
                        if let ms = s.routerMs {
                            BarMark(x: .value("s", s.t), y: .value("ms", ms), width: 2).foregroundStyle(ms >= 100 ? Color(hex: "#d97706") : tint)
                        } else if t.router != nil {
                            RuleMark(x: .value("s", s.t)).foregroundStyle(Color(hex: "#dc2626"))
                        }
                    }
                }
                .chartYScale(domain: 0...top)
                .chartXAxis { AxisMarks { AxisValueLabel().font(axisFont) } }
                .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel().font(axisFont) } }
                .frame(height: printable ? 110 : 120)
            }
        }
        Text("Seconds along the bottom. Green band: good signal; red lines: Wi-Fi dropped or a ping was lost.")
            .font(printable ? .system(size: 8.5) : .callout).foregroundStyle(.secondary)
        }
    }
}
