import Foundation

// MARK: Wi-Fi test: strength and consistency

/// One second of a Wi-Fi test: the radio as CoreWLAN reports it, and one ping to the router.
public struct WiFiSample: Equatable, Sendable {
    /// Seconds since the test started.
    public let t: Double
    /// Nil when the Mac was not connected to Wi-Fi that second.
    public let rssi: Int?
    public let noise: Int?
    /// Mbit/s the link ran at.
    public let txRate: Double?
    public let channel: Int?
    public let band: Double?
    /// The access point; nil without Location access.
    public let bssid: String?
    /// Round trip to the router, or nil when the ping was lost.
    public let routerMs: Double?
    public init(t: Double, rssi: Int?, noise: Int?, txRate: Double?, channel: Int?, band: Double?, bssid: String?, routerMs: Double?) {
        self.t = t; self.rssi = rssi; self.noise = noise; self.txRate = txRate
        self.channel = channel; self.band = band; self.bssid = bssid; self.routerMs = routerMs
    }
    public var connected: Bool { rssi != nil }
    public var snr: Int? { rssi.flatMap { r in noise.map { r - $0 } } }
}

/// Another network the Mac can hear, from a scan at the end of the test.
public struct WiFiNeighbour: Equatable, Sendable {
    public let ssid: String?
    public let channel: Int
    public let band: Double?
    public let rssi: Int
    public init(ssid: String?, channel: Int, band: Double?, rssi: Int) {
        self.ssid = ssid; self.channel = channel; self.band = band; self.rssi = rssi
    }
}

public struct WiFiTest: Equatable, Sendable {
    public var ssid: String?
    public var router: String?
    public var width: Int?
    public var samples: [WiFiSample] = []
    /// Nil until the scan has run; empty when it found nothing.
    public var neighbours: [WiFiNeighbour]?
    public init(ssid: String? = nil, router: String? = nil, width: Int? = nil) {
        self.ssid = ssid; self.router = router; self.width = width
    }

    // MARK: Figures

    var on: [WiFiSample] { samples.filter(\.connected) }
    public var rssiAvg: Int? { avg(on.compactMap(\.rssi).map(Double.init)).map { Int($0.rounded()) } }
    public var rssiMin: Int? { on.compactMap(\.rssi).min() }
    public var rssiMax: Int? { on.compactMap(\.rssi).max() }
    public var rssiSwing: Int { (rssiMax ?? 0) - (rssiMin ?? 0) }
    public var rssiStdDev: Double {
        let v = on.compactMap(\.rssi).map(Double.init)
        guard v.count > 1, let m = avg(v) else { return 0 }
        return (v.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(v.count)).squareRoot()
    }
    public var snrAvg: Int? { avg(on.compactMap(\.snr).map(Double.init)).map { Int($0.rounded()) } }
    public var txAvg: Double? { avg(on.compactMap(\.txRate).filter { $0 > 0 }) }
    public var txMin: Double? { on.compactMap(\.txRate).filter { $0 > 0 }.min() }
    public var txMax: Double? { on.compactMap(\.txRate).max() }
    /// Times the connection went from connected to not.
    public var dropouts: Int {
        zip(samples, samples.dropFirst()).filter { $0.0.connected && !$0.1.connected }.count
    }
    public var secondsOff: Int { samples.filter { !$0.connected }.count }
    /// Moves to another access point (needs Location access to see).
    public var roams: Int {
        let ids = on.compactMap(\.bssid)
        return zip(ids, ids.dropFirst()).filter { $0.0 != $0.1 }.count
    }
    public var channelChanges: Int {
        let c = on.compactMap(\.channel)
        return zip(c, c.dropFirst()).filter { $0.0 != $0.1 }.count
    }
    public var channel: Int? { on.last?.channel }
    public var band: Double? { on.last?.band }

    var pings: [Double] { samples.compactMap(\.routerMs) }
    public var pingsTried: Int { router == nil ? 0 : samples.count }
    public var pingLoss: Double? {
        pingsTried > 0 ? Double(pingsTried - pings.count) / Double(pingsTried) * 100 : nil
    }
    public var pingAvg: Double? { avg(pings) }
    public var pingP95: Double? {
        guard !pings.isEmpty else { return nil }
        let s = pings.sorted()
        return s[min(s.count - 1, Int((Double(s.count) * 0.95).rounded(.down)))]
    }
    public var pingMax: Double? { pings.max() }
    /// Average change between consecutive answers, as RFC 3550 jitter is in spirit.
    public var jitter: Double? {
        guard pings.count > 1 else { return nil }
        return avg(zip(pings, pings.dropFirst()).map { abs($0.1 - $0.0) })
    }
    /// Answers over 100 ms: a router on the same Wi-Fi normally answers in under 10.
    public var spikes: Int { pings.filter { $0 >= 100 }.count }

    /// Other networks on the same channel, or overlapping it on 2.4 GHz (channels 5 apart do not overlap).
    public var sharing: [WiFiNeighbour] {
        guard let c = channel, let n = neighbours else { return [] }
        return n.filter { o in
            if band == 2.4 || (o.band == 2.4 && c <= 14) { return abs(o.channel - c) < 5 && o.channel <= 14 }
            return o.channel == c
        }
    }

    // MARK: Judging

    public enum Grade: Int, Comparable, Sendable {
        case poor, fair, good, excellent
        public static func < (a: Grade, b: Grade) -> Bool { a.rawValue < b.rawValue }
        public var label: String { ["Poor", "Fair", "Good", "Excellent"][rawValue] }
    }

    /// Strength from the average signal and its margin over the noise, as WiFiInfo judges a moment.
    public var strength: Grade? {
        guard let r = rssiAvg else { return nil }
        let s = snrAvg ?? 40
        if r >= -55 && s >= 35 { return .excellent }
        if r >= -67 && s >= 25 { return .good }
        if r >= -75 && s >= 15 { return .fair }
        return .poor
    }

    /// What made the connection uneven, worst first. Empty: steady.
    public var wobbles: [String] {
        var out: [String] = []
        if dropouts > 0 { out.append("Wi-Fi dropped \(dropouts) time\(dropouts == 1 ? "" : "s") (\(secondsOff) s off)") }
        if let l = pingLoss, l >= 1 { out.append("\(Self.fmt(l))% of pings to the router lost") }
        if rssiSwing >= 15 || rssiStdDev >= 5 { out.append("signal swung by \(rssiSwing) dB (\(rssiMin ?? 0) to \(rssiMax ?? 0) dBm)") }
        if let lo = txMin, let hi = txMax, hi > 0, lo < hi * 0.4 { out.append("link speed fell from \(Int(hi)) to \(Int(lo)) Mbit/s") }
        if let j = jitter, j >= 10 { out.append("router delay jittery (\(Self.fmt(j)) ms on average between pings)") }
        else if spikes >= max(2, samples.count / 30) { out.append("\(spikes) delay spikes over 100 ms to the router") }
        return out
    }

    /// One plain answer: how strong, how steady, and what to do.
    public func verdict() -> (ok: Bool, text: String, steps: [String]) {
        guard let g = strength else {
            return (false, "Not connected to Wi-Fi during the test.", ["Join a Wi-Fi network and run the test again."])
        }
        let w = wobbles
        var text = "Strength: \(g.label) (\(rssiAvg ?? 0) dBm on average, \(snrAvg ?? 0) dB above the noise). "
        text += w.isEmpty
            ? "Consistency: steady, no drops, signal within \(rssiSwing) dB" + (pingLoss.map { $0 < 1 ? ", no pings to the router lost" : "" } ?? "") + "."
            : "Consistency: uneven: " + w.joined(separator: "; ") + "."
        let crowded = sharing.count >= 4
        var steps: [String] = []
        if g <= .fair {
            steps.append("Move closer to the router, or into the same room: every wall costs signal. For a whole house, a mesh system or an access point near where you work fixes this for good.")
        }
        if band == 2.4 { steps.append("You are on 2.4 GHz, which is slower and shared with microwaves and Bluetooth. Join the router's 5 GHz (or 6 GHz) network when nearby.") }
        if dropouts > 0 || (pingLoss ?? 0) >= 1 {
            steps.append(g <= .fair ? "The drops follow the weak signal: fix the strength first." : "The signal is strong, so drops point at the router or interference: restart the router and update its firmware.")
        }
        if crowded, let c = channel {
            steps.append("\(sharing.count) other networks share channel \(c). In the router's settings pick a quieter channel" + (band == 2.4 ? " (1, 6 or 11 on 2.4 GHz)" : "") + ", or set it to choose automatically.")
        }
        if rssiSwing >= 15 && g > .fair {
            steps.append("The signal swings a lot: something moves between the Mac and the router (people, doors), or the Mac is at the edge of two access points.")
        }
        if (jitter ?? 0) >= 10 || spikes >= max(2, samples.count / 30) {
            steps.append("Regular delay spikes often come from the Mac's own radio scanning for AirDrop and nearby devices. Set AirDrop to No One during calls and see if they stop.")
        }
        let ok = g >= .good && w.isEmpty
        if ok && steps.isEmpty { steps = ["Nothing to change: the Wi-Fi is strong and steady here. If things are still slow, the problem is beyond the router: run Diagnose my network or the speed test."] }
        else if ok { steps.insert("Strong and steady overall; these would make it better still:", at: 0) }
        return (ok, (ok ? "No problem. " : "") + text, steps)
    }

    /// The results as tables: each measure with its verdict, then the channels around.
    public func tables() -> [InsightTable] {
        var rows: [[String]] = []
        func mark(_ good: Bool, _ okText: String, _ badText: String, warn: Bool = false) -> String {
            good ? "✓ " + okText : (warn ? "! " : "✗ ") + badText
        }
        if let a = rssiAvg, let g = strength {
            rows.append(["Signal strength", "\(a) dBm average (\(rssiMin ?? a) to \(rssiMax ?? a))",
                         mark(g >= .good, g.label, g.label, warn: g == .fair)])
        }
        if let s = snrAvg {
            rows.append(["Signal above the noise", "\(s) dB (noise \(avg(on.compactMap(\.noise).map(Double.init)).map { "\(Int($0)) dBm" } ?? "–"))",
                         mark(s >= 25, "Clear", s >= 15 ? "Noisy" : "Very noisy", warn: s >= 15)])
        }
        rows.append(["Steadiness of signal", "Swing \(rssiSwing) dB, spread ±\(Self.fmt(rssiStdDev)) dB",
                     mark(rssiSwing < 15 && rssiStdDev < 5, "Steady", "Uneven", warn: true)])
        if let t = txAvg {
            rows.append(["Link speed", "\(Int(t)) Mbit/s average (\(Int(txMin ?? t)) to \(Int(txMax ?? t)))",
                         mark(t >= 100 && !((txMin ?? t) < (txMax ?? t) * 0.4), t >= 300 ? "Fast" : "Fine",
                              t < 100 ? "Slow link" : "Falls back often", warn: true)])
        }
        rows.append(["Connection drops", dropouts == 0 ? "None" : "\(dropouts) (\(secondsOff) s without Wi-Fi)",
                     mark(dropouts == 0, "None", "Dropped")])
        if on.contains(where: { $0.bssid != nil }) {
            rows.append(["Access point changes", roams == 0 ? "None" : "\(roams)",
                         mark(roams <= 1, roams == 0 ? "Stayed on one" : "Normal roam", "Hopping between access points", warn: true)])
        }
        if let r = router {
            if let a = pingAvg {
                rows.append(["Delay to the router (\(r))", "\(Self.fmt(a)) ms average, \(Self.fmt(pingP95 ?? a)) ms 95th percentile, \(Self.fmt(pingMax ?? a)) ms worst",
                             mark((pingP95 ?? a) < 50, a < 10 ? "Quick" : "Fine", "Slow at times", warn: true)])
            }
            if let j = jitter {
                rows.append(["Jitter to the router", "\(Self.fmt(j)) ms\(spikes > 0 ? ", \(spikes) spike\(spikes == 1 ? "" : "s") over 100 ms" : "")",
                             mark(j < 10 && spikes < max(2, samples.count / 30), "Smooth", "Jittery", warn: j < 30)])
            }
            if let l = pingLoss {
                rows.append(["Pings to the router lost", "\(pingsTried - pings.count) of \(pingsTried) (\(Self.fmt(l))%)",
                             mark(l < 1, "None lost", l < 5 ? "Some lost" : "Many lost", warn: l < 5)])
            }
        }
        if let c = channel {
            let b = band.map { $0 == 2.4 ? "2.4 GHz" : "\(Int($0)) GHz" } ?? "?"
            rows.append(["Band and channel", "\(b), channel \(c)\(width.map { ", \($0) MHz wide" } ?? "")",
                         band == 2.4 ? "! 2.4 GHz: slower, more crowded" : "✓ \(b)"])
        }
        if neighbours != nil {
            rows.append(["Networks sharing your channel", sharing.isEmpty ? "None" : "\(sharing.count)",
                         mark(sharing.count < 4, sharing.isEmpty ? "Clear" : "Light", "Crowded", warn: true)])
        }
        var out = [InsightTable(title: "Wi-Fi test results", columns: ["Measure", "Result", "Verdict"], rows: rows)]
        if let n = neighbours, !n.isEmpty {
            let groups: [Int: [WiFiNeighbour]] = Dictionary(grouping: n, by: { (x: WiFiNeighbour) in x.channel })
            var byChannel: [(channel: Int, list: [WiFiNeighbour])] = []
            for (c, list) in groups where band == nil || list.first?.band == band { byChannel.append((c, list)) }
            byChannel.sort { a, b in a.list.count != b.list.count ? a.list.count > b.list.count : a.channel < b.channel }
            var r: [[String]] = []
            for c in byChannel.prefix(8) {
                let strongest: Int = c.list.map { $0.rssi }.max() ?? 0
                let names: String = c.list.compactMap { $0.ssid }.filter { !$0.isEmpty }.prefix(3).joined(separator: ", ")
                let label: String = c.channel == channel ? "\(c.channel) (yours)" : "\(c.channel)"
                r.append([label, "\(c.list.count)", "\(strongest) dBm", names.isEmpty ? "–" : names])
            }
            if !r.isEmpty {
                out.append(InsightTable(title: "Nearby networks by channel (\(band.map { $0 == 2.4 ? "2.4" : String(Int($0)) } ?? "all") GHz)",
                                        columns: ["Channel", "Networks", "Strongest", "Names"], rows: r))
            }
        }
        return out
    }

    /// Plain text for Copy report.
    public func report(at: Date) -> String {
        let v = verdict()
        var lines = ["Wi-Fi test, \(at.formatted(date: .abbreviated, time: .shortened)), \(samples.count) s"
                     + (ssid.map { ", network \($0)" } ?? ""), "", v.text, ""]
        lines += tables().map(\.text).flatMap { [$0, ""] }
        lines.append("What to do:")
        lines += v.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }
        return lines.joined(separator: "\n")
    }

    static func fmt(_ d: Double) -> String { d < 10 ? String(format: "%.1f", d) : String(Int(d.rounded())) }
    func avg(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
}
