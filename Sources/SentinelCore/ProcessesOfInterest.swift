import Foundation

/// Spots processes behaving unusually on the network: scanning many addresses on the local
/// network, trying many ports on one machine, failing to the same address and port over and
/// over (an SSH login retried in a loop), or another machine knocking on this Mac's services.
/// Fed the same socket samples as `ConnectionTracker`; keeps one hour.
public final class ProcessActivity {
    /// One TCP connection attempt, from when it was first seen to how it ended.
    public struct Attempt: Equatable, Sendable {
        public let at: Date
        public let pid: Int32
        public let process: String
        public let host: String
        public let port: Int
        /// Another machine connected to this Mac (the remote end is the one with the passing port).
        public let inbound: Bool
        public let localPort: Int
        /// The other end answered. Nil while still in progress.
        public var ok: Bool?
        public init(at: Date, pid: Int32, process: String, host: String, port: Int, inbound: Bool, localPort: Int, ok: Bool?) {
            self.at = at; self.pid = pid; self.process = process; self.host = host; self.port = port
            self.inbound = inbound; self.localPort = localPort; self.ok = ok
        }
    }

    private struct Live { var attempt: Attempt; var established: Bool }
    private var live: [String: Live] = [:]
    public private(set) var attempts: [Attempt] = []
    private var primed = false
    public let window: TimeInterval

    public init(window: TimeInterval = 3600) { self.window = window }

    /// The port at the end of "10.0.0.2:51234" or "fe80::1%en0.51234".
    static func port(_ endpoint: String) -> Int {
        Int(String(endpoint.reversed().prefix { $0.isNumber }.reversed())) ?? 0
    }

    /// macOS hands out passing (ephemeral) ports from 49152 up.
    static func ephemeral(_ p: Int) -> Bool { p >= 49152 }

    public func update(_ conns: [NetConn], at now: Date) {
        var current = Set<String>()
        for c in conns where c.proto == .tcp && !c.isLocal && c.state != "LISTEN" {
            current.insert(c.key)
            // Any state past the handshake means the other end answered; TIME_WAIT included (a
            // refused connection never gets there), so a connect-and-close probe counts as answered.
            let est = ["ESTABLISHED", "CLOSE_WAIT", "FIN_WAIT_1", "FIN_WAIT_2", "CLOSING", "LAST_ACK", "TIME_WAIT"].contains(c.state)
            if var l = live[c.key] {
                l.established = l.established || est
                live[c.key] = l
            } else {
                let lp = Self.port(c.local)
                let inbound = !Self.ephemeral(lp) && Self.ephemeral(c.remotePort)
                // The first sample finds connections made before the app started: their start is unknown.
                guard primed || c.state == "SYN_SENT" || c.state == "SYN_RCVD" else { continue }
                let a = Attempt(at: now, pid: c.pid, process: c.process, host: c.remoteHost, port: inbound ? lp : c.remotePort,
                                inbound: inbound, localPort: lp, ok: nil)
                live[c.key] = Live(attempt: a, established: est)
                // Already closing when first seen: it began and ended between two samples.
                if c.state == "TIME_WAIT" || c.state == "CLOSED" { close(c.key) }
            }
        }
        primed = true
        for k in live.keys where !current.contains(k) { close(k) }
        // Still trying after 10 s: counted as failed now, so a hung scan shows while it runs.
        for (k, l) in live where !l.established && l.attempt.ok == nil && now.timeIntervalSince(l.attempt.at) >= 10 {
            var a = l.attempt; a.ok = false; attempts.append(a)
            live[k]?.attempt.ok = false
        }
        let cutoff = now.addingTimeInterval(-window)
        attempts.removeAll { $0.at < cutoff }
    }

    private func close(_ key: String) {
        guard let l = live.removeValue(forKey: key) else { return }
        if l.attempt.ok == false { return }   // already counted as failed
        var a = l.attempt
        a.ok = l.established
        attempts.append(a)
    }

    public func reset() { live = [:]; attempts = []; primed = false }
}

/// One process worth a look, and why.
public struct ProcessOfInterest: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable, Comparable {
        case localScan, portScan, repeatedFailure, inboundRepeated, manyFailures
        var order: Int { [.localScan: 0, .portScan: 1, .inboundRepeated: 2, .repeatedFailure: 3, .manyFailures: 4][self] ?? 9 }
        public static func < (a: Kind, b: Kind) -> Bool { a.order < b.order }

        public var title: String {
            switch self {
            case .localScan: "Scanning the local network"
            case .portScan: "Trying many ports on one machine"
            case .repeatedFailure: "Failing to connect over and over"
            case .inboundRepeated: "Another machine keeps connecting to this Mac"
            case .manyFailures: "Many addresses did not answer"
            }
        }
    }

    public let kind: Kind
    public let process: String
    public let pids: [Int32]
    /// What it went after: "192.168.1.0/24, 87 addresses", "10.0.0.5, 34 ports", "10.0.0.5:22 (SSH)".
    public let target: String
    /// Connection attempts behind it, and how many failed.
    public let attempts: Int
    public let failed: Int
    public let first: Date
    public let last: Date
    /// Scans and attacks on this Mac are serious; a retry loop is worth a look.
    public var serious: Bool { kind == .localScan || kind == .portScan || kind == .inboundRepeated }
    public var id: String { "\(kind.rawValue) \(process) \(target)" }

    public var what: String {
        switch kind {
        case .localScan: "Tried \(attempts) connections to many machines on the local network; \(failed) failed"
        case .portScan: "Tried \(attempts) connections to many ports; \(failed) failed"
        case .repeatedFailure: "\(failed) failed attempts out of \(attempts)"
        case .inboundRepeated: "\(attempts) incoming connections, \(failed) of them dropped or refused"
        case .manyFailures: "\(failed) of \(attempts) attempts to different addresses failed"
        }
    }

    /// Thresholds, in one hour.
    public static let localHosts = 15
    public static let ports = 10
    public static let repeats = 5
    public static let inbound = 20
    /// Apple's own device-to-device services (AirPlay, Handoff, Universal Control) reconnect often by design.
    public static let continuity: Set<String> = ["rapportd", "AirPlayXPCHelper", "ControlCenter", "sharingd", "UniversalControl", "remoted"]
    public static let failedHosts = 20

    public static func find(_ attempts: [ProcessActivity.Attempt], since: Date) -> [ProcessOfInterest] {
        let recent = attempts.filter { $0.at >= since && $0.ok != nil }
        var out: [ProcessOfInterest] = []
        func add(_ k: Kind, _ g: [ProcessActivity.Attempt], _ target: String) {
            out.append(ProcessOfInterest(kind: k, process: g[0].process, pids: Array(Set(g.map(\.pid))).sorted(), target: target,
                                         attempts: g.count, failed: g.filter { $0.ok == false }.count,
                                         first: g.map(\.at).min() ?? since, last: g.map(\.at).max() ?? since))
        }
        func name(_ port: Int) -> String { NetWatch.service(port: port).map { "\(port) (\($0))" } ?? "\(port)" }
        let outbound = recent.filter { !$0.inbound }
        let byProcess = Dictionary(grouping: outbound) { $0.process }
        var covered = Set<String>()   // process + host already explained by a scan

        for (_, g) in byProcess {
            // Many local machines: a sweep of the network.
            let local = g.filter { NetParse.isLocalAddress($0.host) && !isMulticast($0.host) }
            let hosts = Set(local.map(\.host))
            if hosts.count >= localHosts && local.filter({ $0.ok == false }).count * 2 >= local.count {
                let nets = Set(hosts.map(subnet)).sorted()
                add(.localScan, local, "\(hosts.count) addresses in " + nets.prefix(3).joined(separator: ", "))
                for h in hosts { covered.insert(g[0].process + " " + h) }
            }
            // Many ports on one machine.
            for (host, hg) in Dictionary(grouping: g, by: \.host) {
                let ports = Set(hg.map(\.port))
                if ports.count >= Self.ports {
                    let shown = ports.sorted().prefix(6).map(String.init).joined(separator: ", ")
                    add(.portScan, hg, "\(host): \(ports.count) ports (\(shown)\(ports.count > 6 ? "…" : ""))")
                    covered.insert(g[0].process + " " + host)
                }
            }
            // The same address and port failing again and again.
            for (_, hg) in Dictionary(grouping: g, by: { "\($0.host) \($0.port)" }) {
                let failed = hg.filter { $0.ok == false }.count
                guard failed >= repeats, !covered.contains(g[0].process + " " + hg[0].host) else { continue }
                add(.repeatedFailure, hg, "\(hg[0].host) port \(name(hg[0].port))")
            }
            // Internet addresses that never answered, many different ones.
            let failedElsewhere = g.filter { $0.ok == false && !covered.contains(g[0].process + " " + $0.host) }
            let failedHostCount = Set(failedElsewhere.map(\.host)).count
            if failedHostCount >= failedHosts {
                add(.manyFailures, failedElsewhere, "\(failedHostCount) different addresses")
            }
        }
        // Another machine connecting to this Mac's service again and again (an SSH login loop).
        for (_, g) in Dictionary(grouping: recent.filter { $0.inbound && !continuity.contains($0.process) }, by: { "\($0.host) \($0.localPort)" }) where g.count >= inbound {
            add(.inboundRepeated, g, "from \(g[0].host) to this Mac's port \(name(g[0].localPort))")
        }
        return out.sorted { ($0.kind, -$0.failed, $0.process) < ($1.kind, -$1.failed, $1.process) }
    }

    static func isMulticast(_ h: String) -> Bool {
        if h.lowercased().hasPrefix("ff") { return true }
        guard let o = h.split(separator: ".").first.flatMap({ Int($0) }) else { return false }
        return o >= 224
    }

    /// "192.168.1.0/24" for an IPv4 address; IPv6 as given.
    static func subnet(_ h: String) -> String {
        let o = h.split(separator: ".")
        guard o.count == 4 else { return h }
        return "\(o[0]).\(o[1]).\(o[2]).0/24"
    }
}
