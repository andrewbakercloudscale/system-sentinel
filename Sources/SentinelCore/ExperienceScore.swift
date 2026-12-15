import Foundation

/// The experience score of one 2 minute fleet report, worked out exactly as the fleet console
/// does (metrics/lambda/api/api.py, the `p` and `s` steps of the query): each report starts on
/// 100 and loses points for what got in the way. Change one, change the other.
public struct ExperienceScore: Equatable, Sendable {
    /// Points lost to each cause. Caps: memory 40, cpu 20, heat 10, wifi 20, lan 25, net 35, dns 15.
    public var mem: Double
    public var cpu: Double
    public var heat: Double
    public var wifi: Double
    public var lan: Double
    public var net: Double
    public var dns: Double
    /// Free space as a share of the disk, 0 to 100, and days until full; nil without a storage reading.
    public var freePercent: Double?
    public var daysUntilFull: Double?

    public init(mem: Double = 0, cpu: Double = 0, heat: Double = 0, wifi: Double = 0, lan: Double = 0, net: Double = 0, dns: Double = 0,
                freePercent: Double? = nil, daysUntilFull: Double? = nil) {
        self.mem = mem; self.cpu = cpu; self.heat = heat; self.wifi = wifi; self.lan = lan; self.net = net; self.dns = dns
        self.freePercent = freePercent; self.daysUntilFull = daysUntilFull
    }

    public init(_ r: FleetReport) {
        let m = r.memory
        mem = Swift.min(40, 40 * (m?.criticalMinutes ?? 0) / Swift.max(r.awakeMinutes, 0.5) + (m?.swapInMB ?? 0) / 15)
        if let p95 = r.cpu?.p95, p95 > 85 { cpu = Swift.min(20, (p95 - 85) * 1.5) } else { cpu = 0 }
        heat = Swift.min(10, 5 * (r.power?.hotMinutes ?? 0))

        // Averages over the minutes that have the reading, as SQL's avg() skips nulls.
        func avg(_ xs: [Double]) -> Double? { xs.isEmpty ? nil : xs.reduce(0, +) / Double(xs.count) }
        let n = r.network
        let rssi = avg(n.filter { $0.link == "wifi" }.compactMap { $0.rssi.map(Double.init) })
        let lanMs = avg(n.compactMap(\.routerMs)) ?? 0
        let lanLoss = avg(n.compactMap(\.routerLoss)) ?? 0
        let netMs = avg(n.compactMap(\.internetMs)) ?? 0
        let netLoss = avg(n.compactMap(\.internetLoss)) ?? 0
        let dnsMs = avg(n.compactMap(\.dnsMs)) ?? 0
        let dnsFailed = Double(n.filter { $0.dnsFailed == true }.count)
        let down = avg(n.compactMap(\.downMbps))
        if let rssi, rssi < -70 { wifi = Swift.min(20, (-70 - rssi) * 1.5) } else { wifi = 0 }
        lan = Swift.min(25, Swift.max(0, lanMs - 15) / 3 + lanLoss * 5)
        net = Swift.min(35, Swift.max(0, netMs - lanMs - 80) / 6 + netLoss * 6 + ((down ?? .infinity) < 2 ? 8 : 0))
        dns = Swift.min(15, dnsFailed * 7.5 + Swift.max(0, dnsMs - 100) / 20)

        if let s = r.storage, s.totalGB > 0 {
            freePercent = s.freeGB / s.totalGB * 100
            daysUntilFull = s.daysUntilFull
        }
    }

    /// 100 less every point lost, never below 0.
    public var overall: Double { Swift.max(0, 100 - mem - cpu - heat - wifi - lan - net - dns) }
    public var memory: Double { Swift.max(0, 100 - 100 * mem / 40) }
    public var processor: Double { Swift.max(0, 100 - 100 * (cpu + heat) / 30) }
    public var network: Double { Swift.max(0, 100 - 100 * (wifi + lan + net + dns) / 35) }
    /// Free space 2% scores 0 and 20% scores 100, in a straight line between; at most 50 when
    /// the disk will be full within 30 days. nil without a storage reading.
    public var storage: Double? {
        guard let f = freePercent else { return nil }
        let s = Swift.min(100, Swift.max(0, (f - 2) / 18 * 100))
        if let d = daysUntilFull, d < 30 { return Swift.min(s, 50) }
        return s
    }

    public enum Band: String, Sendable { case good, warn, bad }

    /// The console's colours: 85 and up good, 70 and up warn, below that bad.
    public static func band(_ score: Double) -> Band { score >= 85 ? .good : score >= 70 ? .warn : .bad }
}
