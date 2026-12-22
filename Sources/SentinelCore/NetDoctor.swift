import Foundation

// MARK: DNS: what is configured

/// One resolver from `scutil --dns`: the default ones answer everything, supplemental ones
/// only their domain (split DNS, as VPNs set up for internal names).
public struct Resolver: Equatable, Sendable {
    public var domain: String?
    public var servers: [String] = []
    public var searchDomains: [String] = []
    public var supplemental = false
    public var mdns = false
    public init(domain: String? = nil, servers: [String] = [], searchDomains: [String] = [], supplemental: Bool = false, mdns: Bool = false) {
        self.domain = domain; self.servers = servers; self.searchDomains = searchDomains
        self.supplemental = supplemental; self.mdns = mdns
    }
}

/// What `dig` said for one query.
public struct DigResult: Equatable, Sendable {
    /// NOERROR, NXDOMAIN, SERVFAIL, REFUSED…
    public let status: String
    public let ms: Int?
    /// A and AAAA addresses in the answer.
    public let addresses: [String]
    public init(status: String, ms: Int?, addresses: [String]) {
        self.status = status; self.ms = ms; self.addresses = addresses
    }
}

public struct HostsEntry: Equatable, Sendable {
    public let address: String
    public let names: [String]
}

extension NetParse {
    /// Private suffixes no public DNS server should be asked about.
    static let privateSuffixes = ["local", "internal", "intranet", "corp", "lan", "home", "home.arpa", "localdomain", "private"]

    /// A name that belongs inside the organisation: no dot, a private suffix, or under a
    /// domain this Mac's DNS settings send to a VPN or company server (a supplemental
    /// resolver's domain, or a search domain).
    /// `extra` is the organisation's own list (the InternalDomains MDM setting): names under
    /// them never leave for public DNS, even when no VPN is connected.
    public static func isInternalName(_ name: String, resolvers: [Resolver], extra: [String] = []) -> Bool {
        let n = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard n.contains(".") else { return true }
        func under(_ d: String) -> Bool {
            let d = d.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return !d.isEmpty && (n == d || n.hasSuffix("." + d))
        }
        if privateSuffixes.contains(where: under) || extra.contains(where: under) { return true }
        return resolvers.contains { r in
            (r.supplemental && !r.mdns && r.domain.map(under) == true) || r.searchDomains.contains(where: under)
        }
    }

    /// Every resolver in the first section of `scutil --dns` (the second repeats them per
    /// interface).
    public static func resolvers(_ s: String) -> [Resolver] {
        var out: [Resolver] = []
        var cur: Resolver?
        for raw in s.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("DNS configuration (for scoped queries)") { break }
            if line.hasPrefix("resolver #") {
                if let c = cur { out.append(c) }
                cur = Resolver()
                continue
            }
            guard cur != nil, let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("nameserver[") { cur?.servers.append(value) }
            else if key.hasPrefix("search domain[") { cur?.searchDomains.append(value) }
            else if key == "domain" { cur?.domain = value }
            else if key == "flags" { cur?.supplemental = value.contains("Supplemental") }
            else if key == "options" { cur?.mdns = value.contains("mdns") }
        }
        if let c = cur { out.append(c) }
        return out
    }

    /// One server's answer to a failed lookup's follow-up, for the DNS history.
    public static func serverLine(_ address: String, _ d: DigResult?) -> String {
        guard let d else { return "\(address): no answer" }
        let ms = d.ms.map { " in \($0) ms" } ?? ""
        if d.status == "NOERROR" { return d.addresses.isEmpty ? "\(address): empty answer\(ms)" : "\(address): answered\(ms)" }
        return "\(address): \(d.status)\(ms)"
    }

    /// The servers that answer every name, in the order macOS tries them.
    public static func mainServers(_ resolvers: [Resolver]) -> [String] {
        var main = resolvers.filter { !$0.supplemental && !$0.mdns }.flatMap(\.servers)
        if main.isEmpty { main = resolvers.filter { $0.supplemental && $0.domain == nil }.flatMap(\.servers) }
        var seen = Set<String>()
        return main.filter { seen.insert($0).inserted }
    }

    /// `dig` output. Nil when no server answered at all.
    public static func dig(_ s: String) -> DigResult? {
        if s.contains("no servers could be reached") || s.contains("timed out") && !s.contains("status:") { return nil }
        guard let r = s.range(of: "status: ") else { return nil }
        let status = String(s[r.upperBound...].prefix { $0.isLetter })
        var ms: Int?
        var addrs: [String] = []
        var inAnswer = false
        for line in s.split(separator: "\n") {
            if line.hasPrefix(";; ANSWER SECTION") { inAnswer = true; continue }
            if line.hasPrefix(";;") { inAnswer = false }
            if line.hasPrefix(";; Query time:") {
                ms = Int(line.split(separator: " ").dropFirst(3).first ?? "")
            }
            guard inAnswer else { continue }
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if f.count >= 5, f[3] == "A" || f[3] == "AAAA" { addrs.append(String(f[4])) }
        }
        return DigResult(status: status, ms: ms, addresses: addrs)
    }

    /// /etc/hosts lines other than the defaults every Mac has.
    public static func hosts(_ s: String) -> [HostsEntry] {
        s.split(separator: "\n").compactMap { raw in
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard f.count >= 2 else { return nil }
            let names = Array(f.dropFirst())
            if Set(names).isSubset(of: ["localhost", "broadcasthost"]) { return nil }
            return HostsEntry(address: f[0], names: names)
        }
    }
}

// MARK: DNS: what happened

/// How each DNS server, and the Mac's own lookup path, answered just now.
public struct DNSReport: Equatable, Sendable {
    public struct Server: Equatable, Sendable {
        public let address: String
        /// Answers for these domains only (split DNS), or nil for everything.
        public let domain: String?
        public let ms: Int?
        public let status: String?
        public var ok: Bool { status == "NOERROR" }
        public init(address: String, domain: String?, ms: Int?, status: String?) {
            self.address = address; self.domain = domain; self.ms = ms; self.status = status
        }
    }
    public var servers: [Server] = []
    /// Addresses returned for a name that cannot exist; empty is right.
    public var madeUp: [String] = []
    /// The network wants a sign-in page first (hotel, café, guest Wi-Fi).
    public var captive = false
    /// The work name the user asked to check, and how it went.
    public var workHost: String?
    public var workResolved: Bool?
    public var workMs: Int?
    public var resolvers: [Resolver] = []
    public var hosts: [HostsEntry] = []
    public var at: Date
    public init(at: Date) { self.at = at }

    /// The servers that answer every name, in order: the ones that matter most.
    public var main: [Server] { servers.filter { $0.domain == nil } }
    public var splitDomains: [String] { resolvers.filter { $0.supplemental }.compactMap(\.domain) }
}

/// Lookups through the Mac's resolver over the last 7 to 28 days, to catch DNS that breaks now and then.
public struct DNSHistory: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable {
        public let t: Int
        public let ok: Bool
        public let ms: Int?
        /// For a failure: what each DNS server said when asked straight away, as
        /// "192.168.1.1: NXDOMAIN in 12 ms" or "1.1.1.1: no answer". Nil before 0.8.31.
        public var servers: [String]? = nil
        /// For a failure: the internet did not answer either, so DNS was not the fault.
        public var offline: Bool? = nil
    }
    public private(set) var points: [Point] = []
    public init() {}

    public mutating func record(ok: Bool, ms: Double?, at now: Date, keep: TimeInterval = 7 * 86_400,
                                servers: [String]? = nil, offline: Bool? = nil) {
        points.append(Point(t: Int(now.timeIntervalSince1970), ok: ok, ms: ms.map { Int($0.rounded()) },
                            servers: servers, offline: offline))
        let cutoff = Int(now.timeIntervalSince1970) - Int(keep)
        points.removeAll { $0.t < cutoff }
    }

    public func failures(since: Date) -> Int {
        failed(since: since).count
    }

    /// The failed lookups, newest first. `ms` is how long it waited before giving up.
    public func failed(since: Date) -> [Point] {
        points.filter { $0.t >= Int(since.timeIntervalSince1970) && !$0.ok }.reversed()
    }

    /// The test name each lookup asks for.
    public static let probeName = "www.apple.com"

    /// One line per failed lookup, newest first, for the "DNS failed" finding.
    public static func describe(_ failed: [Point], limit: Int = 12, calendar: Calendar = .current) -> [String] {
        var lines = failed.prefix(limit).map { p -> String in
            let at = Date(timeIntervalSince1970: TimeInterval(p.t)).formatted(.dateTime.weekday(.abbreviated).hour().minute())
            var line: String
            if let ms = p.ms {
                line = ms >= 5000 ? "\(at): no answer after \(String(format: "%.1f", Double(ms) / 1000)) s (timed out)"
                                  : "\(at): failed after \(ms) ms"
            } else {
                line = "\(at): no answer (recorded before servers were checked)"
            }
            if p.offline == true { line += ". The internet did not answer either: the network was down, not DNS" }
            if let s = p.servers, !s.isEmpty { line += ". Servers: " + s.joined(separator: "; ") }
            return line
        }
        if failed.count > limit { lines.append("and \(failed.count - limit) earlier") }
        return lines
    }

    /// The failed lookups as a table, newest first: when, what happened, why, which servers.
    public static func table(_ failed: [Point], limit: Int = 15, title: String = "Failed lookups, newest first") -> InsightTable {
        var rows = failed.prefix(limit).map { p -> [String] in
            let at = Date(timeIntervalSince1970: TimeInterval(p.t)).formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
            let result: String
            if let ms = p.ms {
                result = ms >= 5000 ? "✗ Timed out after \(String(format: "%.1f", Double(ms) / 1000)) s" : "✗ Failed after \(ms) ms"
            } else {
                result = "✗ No answer"
            }
            let cause = p.offline == true ? "! Network down" : p.ms == nil ? "Not recorded" : "DNS"
            let servers = p.servers.map { $0.isEmpty ? "none" : $0.joined(separator: "; ") } ?? "not recorded"
            return [at, result, cause, servers]
        }
        if failed.count > limit { rows.append(["and \(failed.count - limit) earlier", "", "", ""]) }
        return InsightTable(title: title, columns: ["When", "Result", "Cause", "DNS servers"], rows: rows)
    }

    /// Slow means over a second: a page visibly waits.
    public func slow(since: Date) -> Int {
        points.filter { $0.t >= Int(since.timeIntervalSince1970) && $0.ok && ($0.ms ?? 0) >= 1000 }.count
    }

    public struct Hour: Equatable, Sendable {
        public let start: Date
        public let lookups: Int
        public let failed: Int
        public let slow: Int
    }

    /// The last 24 hours, one bucket each, oldest first.
    public func hours(at now: Date) -> [Hour] {
        let end = Int(now.timeIntervalSince1970)
        return (0..<24).reversed().map { h in
            let lo = end - (h + 1) * 3600, hi = end - h * 3600
            let p = points.filter { $0.t >= lo && $0.t < hi }
            return Hour(start: Date(timeIntervalSince1970: TimeInterval(lo)), lookups: p.count,
                        failed: p.filter { !$0.ok }.count, slow: p.filter { $0.ok && ($0.ms ?? 0) >= 1000 }.count)
        }
    }
}

// MARK: Speed test

/// macOS's own `networkQuality`: throughput both ways and responsiveness under load, which is
/// what decides whether a call stutters while something else downloads.
public struct SpeedResult: Codable, Equatable, Sendable {
    /// Bits per second.
    public let down: Double
    public let up: Double
    /// Round trips per minute while loaded; higher is better.
    public let rpmDown: Double?
    public let rpmUp: Double?
    /// Milliseconds, idle.
    public let idleRTT: Double?
    public let proxied: Bool
    public let interface: String?
    public let at: Date

    public init(down: Double, up: Double, rpmDown: Double?, rpmUp: Double?, idleRTT: Double?, proxied: Bool, interface: String?, at: Date) {
        self.down = down; self.up = up; self.rpmDown = rpmDown; self.rpmUp = rpmUp
        self.idleRTT = idleRTT; self.proxied = proxied; self.interface = interface; self.at = at
    }

    public static func parse(_ data: Data, at: Date) -> SpeedResult? {
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let down = (j["dl_throughput"] as? NSNumber)?.doubleValue,
              let up = (j["ul_throughput"] as? NSNumber)?.doubleValue else { return nil }
        let other = j["other"] as? [String: Any]
        let proxy = (other?["proxy_state"] as? [String: Any])?.keys.contains { $0 != "not_proxied" } ?? false
        return SpeedResult(down: down, up: up,
                           rpmDown: (j["dl_responsiveness"] as? NSNumber)?.doubleValue ?? (j["responsiveness"] as? NSNumber)?.doubleValue,
                           rpmUp: (j["ul_responsiveness"] as? NSNumber)?.doubleValue,
                           idleRTT: (j["base_rtt"] as? NSNumber)?.doubleValue, proxied: proxy,
                           interface: j["interface_name"] as? String, at: at)
    }

    /// The worse of the two directions.
    public var rpm: Double? { [rpmDown, rpmUp].compactMap { $0 }.min() }

    public enum Responsiveness: Int, Sendable, Comparable {
        case low, medium, high
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        public var label: String { ["Low", "Medium", "High"][rawValue] }
    }

    /// Apple's bands: under 200 RPM low, 200 to 800 medium, over 800 high.
    public var responsiveness: Responsiveness? {
        guard let r = rpm else { return nil }
        return r < 200 ? .low : (r < 800 ? .medium : .high)
    }

    /// Milliseconds a call's audio waits behind other traffic, from the loaded RPM.
    public var loadedDelay: Double? { rpm.map { 60_000 / max($0, 1) } }

    public static func mbps(_ bits: Double) -> String {
        bits >= 100_000_000 ? "\(Int(bits / 1_000_000)) Mbit/s" : String(format: "%.1f Mbit/s", bits / 1_000_000)
    }
}

// MARK: HTTPS inspection

/// Whether a proxy or security agent re-signs secure traffic, seen by who issued the
/// certificate for a well-known site.
public struct TLSInspection: Equatable, Sendable {
    public let host: String
    /// The certificate chain's top: the authority this Mac had to trust.
    public let root: String
    /// That authority ships with macOS. False means one added to this Mac: a corporate
    /// inspection certificate, an antivirus, or a debugging proxy.
    public let rootIsSystem: Bool
    public init(host: String, root: String, rootIsSystem: Bool) {
        self.host = host; self.root = root; self.rootIsSystem = rootIsSystem
    }
    public var intercepted: Bool { !rootIsSystem }
}

/// Developer tools carry their own list of trusted authorities, so an inspection certificate
/// the Mac trusts is not trusted by them until each is told about it.
public struct ToolTrust: Equatable, Sendable, Identifiable {
    public let tool: String
    public let configured: Bool
    /// Where it is set, or what to add.
    public let how: String
    public var id: String { tool }

    /// `files` maps a path (~/.npmrc, ~/.zshrc…) to its contents; `gitCA` is
    /// `git config --global http.sslCAInfo`.
    public static func scan(files: [String: String], gitCA: String?, pem: String) -> [ToolTrust] {
        func env(_ name: String) -> String? {
            for (path, text) in files where !path.hasSuffix("npmrc") && !path.hasSuffix(".conf") {
                for line in text.split(separator: "\n") {
                    let l = line.trimmingCharacters(in: .whitespaces)
                    guard !l.hasPrefix("#") else { continue }
                    if l.hasPrefix("export \(name)=") || l.hasPrefix("\(name)=") || l.hasPrefix("set -gx \(name) ") {
                        return (path as NSString).lastPathComponent
                    }
                }
            }
            return nil
        }
        func setting(_ suffix: String, _ key: String) -> String? {
            for (path, text) in files where path.hasSuffix(suffix) {
                for line in text.split(separator: "\n") {
                    let l = line.trimmingCharacters(in: .whitespaces)
                    if l.hasPrefix(key) && l.dropFirst(key.count).trimmingCharacters(in: .whitespaces).hasPrefix("=") {
                        return (path as NSString).lastPathComponent
                    }
                }
            }
            return nil
        }
        let npm = setting("npmrc", "cafile") ?? env("NODE_EXTRA_CA_CERTS")
        let node = env("NODE_EXTRA_CA_CERTS")
        let py = env("REQUESTS_CA_BUNDLE") ?? env("SSL_CERT_FILE")
        let pip = setting("pip.conf", "cert") ?? env("PIP_CERT") ?? py
        let git = gitCA.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "git config" }
        let curl = env("CURL_CA_BUNDLE") ?? env("SSL_CERT_FILE")
        let aws = env("AWS_CA_BUNDLE")
        return [
            ToolTrust(tool: "Node.js and npm", configured: node != nil || npm != nil,
                      how: (node ?? npm).map { "set in \($0)" } ?? "export NODE_EXTRA_CA_CERTS=\"\(pem)\""),
            ToolTrust(tool: "Python (requests, pip)", configured: py != nil || pip != nil,
                      how: (py ?? pip).map { "set in \($0)" } ?? "export REQUESTS_CA_BUNDLE=\"\(pem)\"  and  pip config set global.cert \"\(pem)\""),
            ToolTrust(tool: "git", configured: git != nil, how: git.map { "set in \($0)" } ?? "git config --global http.sslCAInfo \"\(pem)\""),
            ToolTrust(tool: "curl and OpenSSL tools", configured: curl != nil, how: curl.map { "set in \($0)" } ?? "export CURL_CA_BUNDLE=\"\(pem)\""),
            ToolTrust(tool: "AWS CLI", configured: aws != nil, how: aws.map { "set in \($0)" } ?? "export AWS_CA_BUNDLE=\"\(pem)\""),
        ]
    }
}

// MARK: Phone hotspots

/// Follows the Mac onto and off a phone's hotspot, counting what it uses there, so joining one
/// by accident (Instant Hotspot, auto-join after leaving the office) does not quietly spend
/// mobile data.
public struct HotspotWatch: Sendable {
    public private(set) var since: Date?
    private var start: (rx: UInt64, tx: UInt64)?
    private var last: (rx: UInt64, tx: UInt64)?
    /// Data used since joining, in bytes.
    public private(set) var used: UInt64 = 0
    private var warned = 0
    /// The points at which to say how much has gone: 100 MB, 500 MB, 1 GB, then every GB.
    public static func milestone(_ n: Int) -> UInt64 {
        switch n {
        case 0: return 100_000_000
        case 1: return 500_000_000
        default: return UInt64(n - 1) * 1_000_000_000
        }
    }

    public enum Event: Equatable, Sendable {
        case joined
        case used(UInt64)
        case left(used: UInt64, minutes: Int)
    }

    public init() {}

    public var on: Bool { since != nil }

    public mutating func update(onHotspot: Bool, rx: UInt64, tx: UInt64, at now: Date) -> [Event] {
        defer { last = (rx, tx) }
        if onHotspot, since == nil {
            since = now
            start = (rx, tx)
            used = 0
            warned = 0
            return [.joined]
        }
        if !onHotspot, let s = since {
            let e = Event.left(used: used, minutes: Int(now.timeIntervalSince(s) / 60))
            since = nil
            start = nil
            return [e]
        }
        guard onHotspot, let s = start else { return [] }
        // An interface counter that went back (reconnected) restarts from here.
        if rx < s.rx || tx < s.tx {
            start = (rx >= used ? rx - used : 0, tx)
            return []
        }
        used = (rx - s.rx) + (tx - s.tx)
        var out: [Event] = []
        while used >= Self.milestone(warned) {
            out.append(.used(Self.milestone(warned)))
            warned += 1
        }
        return out.isEmpty ? [] : [out.last!]
    }
}

// MARK: Insights from the checks

extension NetworkAnalysis {
    public static func doctorInsights(dns: DNSReport?, history: DNSHistory, speed: SpeedResult?, inspection: TLSInspection?,
                                      tools: [ToolTrust], link: NetworkLink, hotspotUsed: UInt64?, hotspotSince: Date?,
                                      hotspotApps: [(name: String, bytes: UInt64, pids: [Int32])], at now: Date) -> [Insight] {
        var out: [Insight] = []
        if let d = dns {
            if d.captive {
                var x = Insight(id: "net-captive", tone: .critical, symbol: "hand.raised.fill",
                                title: "This network wants you to sign in",
                                detail: "Hotel, café and guest Wi-Fi block everything until their page is accepted. Apps fail with odd certificate errors meanwhile.")
                x.fixes = [.openURL("http://captive.apple.com", label: "Open the sign-in page")]
                out.append(x)
            }
            if !d.madeUp.isEmpty {
                var x = Insight(id: "net-dns-madeup", tone: .warning, symbol: "questionmark.diamond.fill",
                                title: "DNS answers for names that do not exist",
                                detail: "A made-up name came back as \(d.madeUp.prefix(2).joined(separator: ", ")). The network or provider redirects mistyped names to its own page.")
                x.why = "A correct DNS server says a name does not exist. One that answers anyway sends typos, and some internal names, to an advertising or sign-in page, and can break VPNs and apps that check whether a name exists."
                x.steps = ["If you are not on a sign-in network, use DNS 1.1.1.1 or 8.8.8.8 in Network settings, or ask IT."]
                x.fixes = [.openSettings(.network)]
                out.append(x)
            }
            let main = d.main
            let dead = main.filter { $0.status == nil }
            let slow = main.filter { ($0.ms ?? 0) >= 300 }
            if !main.isEmpty, dead.count == main.count {
                out.append(Insight(id: "net-dns-dead", tone: .critical, symbol: "xmark.icloud.fill",
                                   title: "No DNS server answers",
                                   detail: "\(main.map(\.address).joined(separator: ", ")) all timed out. Nothing that needs a name will load.",
                                   fixes: [.openSettings(.network)]))
            } else if let first = main.first, first.status == nil {
                var x = Insight(id: "net-dns-first", tone: .warning, symbol: "exclamationmark.icloud.fill",
                                title: "The first DNS server, \(first.address), does not answer",
                                detail: "Every lookup waits for it to time out before the next server is tried: pages hang for seconds before loading.")
                x.steps = ["Remove \(first.address) from Network, Details, DNS, or move a working server above it.", "On a VPN, reconnect it, or tell IT which server is down."]
                x.fixes = [.openSettings(.network)]
                out.append(x)
            } else if !dead.isEmpty {
                out.append(Insight(id: "net-dns-some", tone: .info, symbol: "icloud.slash",
                                   title: "\(dead.count) of \(main.count) DNS servers do not answer: \(dead.map(\.address).joined(separator: ", "))",
                                   detail: "Lookups still work through the others, but each time one of these is tried first there is a pause."))
            } else if let s = slow.first {
                out.append(Insight(id: "net-dns-slow", tone: .info, symbol: "tortoise.fill",
                                   title: "DNS server \(s.address) takes \(s.ms ?? 0) ms",
                                   detail: "Good servers answer in under 50 ms. Every new site waits this long first."))
            }
            let split = d.servers.filter { $0.domain != nil && $0.status == nil }
            if let s = split.first, let dom = s.domain {
                out.append(Insight(id: "net-dns-split", tone: .warning, symbol: "building.2.fill",
                                   title: "Work names under \(dom) cannot be looked up",
                                   detail: "The VPN sends them to \(s.address), which does not answer. Internal sites and tools will not open: reconnect the VPN."))
            }
            if let h = d.workHost, d.workResolved == false {
                out.append(Insight(id: "net-dns-work", tone: .warning, symbol: "building.2.crop.circle",
                                   title: "\(h) does not resolve",
                                   detail: link.vpn == nil ? "It is an internal name: is the VPN connected?" : "Even with \(link.vpn!) on. The VPN's DNS may not be in use: reconnect it."))
            }
            let odd = d.hosts.filter { !$0.address.hasPrefix("127.") && $0.address != "::1" && $0.address != "0.0.0.0" }
            if !odd.isEmpty {
                var x = Insight(id: "net-hosts", tone: .info, symbol: "doc.text.fill",
                                title: "/etc/hosts sends \(odd.flatMap(\.names).prefix(3).joined(separator: ", ")) to a fixed address",
                                detail: "These names skip DNS entirely. Fine if you set them up; a stale entry sends a site to an old server for ever.")
                x.fixes = [.reveal(path: "/etc/hosts")]
                out.append(x)
            }
        }
        let day = now.addingTimeInterval(-86_400)
        // A lookup that failed while the internet did not answer either is the network being
        // down, not DNS: counted apart, so a train ride or a closed lid does not blame DNS.
        let failedPoints = history.failed(since: day)
        let down = failedPoints.filter { $0.offline == true }.count
        let fails = failedPoints.count - down
        if fails >= 3 {
            var x = Insight(id: "net-dns-flaky", tone: fails >= 10 ? .warning : .info, symbol: "waveform.path.badge.minus",
                            title: "DNS failed \(fails) times in the last day" + (down > 0 ? ", and \(down) more while the network was down" : ""),
                            detail: "Lookups that fail now and then are why a page sometimes will not load and then does on reload. The DNS chart below shows when.")
            x.why = "System Sentinel looks up \(DNSHistory.probeName) every few minutes through the Mac's own resolver, as a browser would. The table lists the ones that failed."
            x.tables = [DNSHistory.table(failedPoints)]
            out.append(x)
        }
        if let s = speed, now.timeIntervalSince(s.at) < 86_400 {
            if s.responsiveness == .low {
                var x = Insight(id: "net-bufferbloat", tone: .warning, symbol: "phone.down.waves.left.and.right",
                                title: "Calls will stutter when anything downloads: \(Int(s.rpm ?? 0)) RPM",
                                detail: "Under load, each packet waits about \(Int(s.loadedDelay ?? 0)) ms behind the others (idle: \(Int(s.idleRTT ?? 0)) ms).")
                x.why = "The router queues too much data while the line is busy (bufferbloat), so voice and video wait behind downloads, backups and updates."
                x.steps = ["Turn on Smart Queue Management or QoS on the router if it has one.", "Pause big downloads and cloud sync during calls.", "Use Ethernet for calls."]
                out.append(x)
            }
            if s.down < 10_000_000 {
                out.append(Insight(id: "net-slowline", tone: .info, symbol: "speedometer",
                                   title: "Download speed is \(SpeedResult.mbps(s.down))",
                                   detail: "Enough for a call, slow for big files. Run the test again away from the VPN or closer to the router to see what limits it."))
            }
        }
        if let i = inspection, i.intercepted {
            let missing = tools.filter { !$0.configured }
            var x = Insight(id: "net-inspection", tone: missing.isEmpty ? .info : .warning, symbol: "eye.trianglebadge.exclamationmark",
                            title: "Secure traffic is inspected by \(i.root)",
                            detail: missing.isEmpty ? "Developer tools are set up to trust it."
                                : "Browsers trust it, but \(missing.map(\.tool).prefix(3).joined(separator: ", ")) do not: they fail with certificate errors (SELF_SIGNED_CERT_IN_CHAIN, CERTIFICATE_VERIFY_FAILED).")
            x.why = "A corporate proxy or security agent decrypts HTTPS to scan it and re-signs each site with its own certificate. macOS was told to trust that certificate; tools with their own trust list were not."
            if !missing.isEmpty { x.steps = ["Export the certificate (HTTPS inspection card below), then add the line it shows for each tool to ~/.zshrc."] }
            x.fixes = [.review(card: "inspection", label: "Set up tools")]
            out.append(x)
        }
        if let since = hotspotSince, let used = hotspotUsed {
            let minutes = Int(now.timeIntervalSince(since) / 60)
            let top = hotspotApps.filter { $0.bytes >= 10_000_000 }.prefix(3)
            var x = Insight(id: "net-hotspot", tone: used >= 500_000_000 ? .warning : .info, symbol: "personalhotspot",
                            title: "On a phone's hotspot: \(ReportDocument.bytes(used)) of mobile data in \(minutes < 1 ? "under a minute" : "\(minutes) min")",
                            detail: top.isEmpty ? "Nothing big is downloading. Pause cloud sync and updates while on mobile data."
                                : "Most of it: " + top.map { "\($0.name) \(ReportDocument.bytes($0.bytes))" }.joined(separator: ", ") + ".")
            x.why = "Macs join a phone's hotspot by themselves when a known Wi-Fi drops (Instant Hotspot, or auto-join), and stay on it after the office Wi-Fi is back. Backups, sync, updates and video then run on mobile data."
            x.steps = ["Leave the hotspot: Wi-Fi off and on rejoins the best known network.",
                       "To stop it happening: System Settings, Wi-Fi, Ask to join hotspots: Never; and on the hotspot's (i), turn off Auto-Join.",
                       "Or keep Low Data Mode on for the hotspot (its (i) in Wi-Fi settings) so macOS holds back updates and sync."]
            x.fixes = [.leaveHotspot] + (top.first.map { [.quit(pids: $0.pids, name: $0.name)] } ?? [])
            out.append(x)
        }
        return out
    }
}

// MARK: DNS: where a slow lookup comes from

/// A lookup through macOS that was slow or failed, and what each DNS server said when asked
/// directly straight afterwards: tells a slow server from a slow Mac, and names who runs each.
public struct DNSProbe: Equatable, Sendable {
    public struct Server: Equatable, Sendable {
        public let address: String
        /// Milliseconds, or nil when it did not answer within 2 seconds.
        public let ms: Int?
        /// NOERROR, SERVFAIL… nil when it did not answer.
        public let status: String?
        public init(address: String, ms: Int?, status: String?) { self.address = address; self.ms = ms; self.status = status }
        public var answered: Bool { status == "NOERROR" && ms != nil }
    }
    /// The name looked up.
    public var name: String
    /// The lookup through macOS, as an app or browser makes it.
    public var macMs: Int
    public var resolved: Bool
    /// The same lookup again straight afterwards: fast means the first one was a one-off.
    public var againMs: Int?
    /// The servers macOS asks, in its order.
    public var servers: [Server]
    /// Where macOS sends lookups: `domain` nil is everything else; a domain is split DNS (a VPN
    /// or company network answering its own names).
    public struct Route: Equatable, Sendable {
        public let domain: String?
        public let servers: [String]
        public init(domain: String?, servers: [String]) { self.domain = domain; self.servers = servers }
    }
    /// One name timed through macOS (nil: not found or failed) and asked of each of its servers.
    public struct NameCheck: Equatable, Sendable {
        public let name: String
        public let macMs: Int?
        public let servers: [Server]
        public init(name: String, macMs: Int?, servers: [Server]) { self.name = name; self.macMs = macMs; self.servers = servers }
    }
    public var routes: [Route] = []
    public var names: [NameCheck] = []
    /// Earlier lookups of the test name that took 300 ms or more, newest first.
    public var recentSlow: [DNSHistory.Point] = []

    public init(name: String, macMs: Int, resolved: Bool, againMs: Int? = nil, servers: [Server],
                routes: [Route] = [], names: [NameCheck] = [], recentSlow: [DNSHistory.Point] = []) {
        self.name = name; self.macMs = macMs; self.resolved = resolved; self.againMs = againMs; self.servers = servers
        self.routes = routes; self.names = names; self.recentSlow = recentSlow
    }

    /// Slow through macOS: a page visibly waits.
    public static let slowMs = 300

    /// The routes in `scutil --dns`: everything else first, then each split DNS domain.
    public static func routes(_ resolvers: [Resolver]) -> [Route] {
        var out = [Route(domain: nil, servers: NetParse.mainServers(resolvers))]
        var seen = Set<String>()
        for r in resolvers where r.supplemental && !r.mdns && !r.servers.isEmpty {
            guard let d = r.domain?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")), !d.isEmpty,
                  !d.hasSuffix("arpa"), d != "local", seen.insert(d).inserted else { continue }
            out.append(Route(domain: d, servers: r.servers))
        }
        return out
    }

    /// The servers macOS asks for `name`: the longest split DNS domain it falls under, else the main ones.
    public static func servers(for name: String, routes: [Route]) -> [String] {
        let n = name.lowercased()
        let split = routes.filter { r in r.domain.map { n == $0 || n.hasSuffix("." + $0) } == true }
            .max { ($0.domain?.count ?? 0) < ($1.domain?.count ?? 0) }
        return split?.servers ?? routes.first { $0.domain == nil }?.servers ?? []
    }

    /// Names to time: ones most work Macs use all day, and each split DNS domain (up to 3).
    public static func sampleNames(routes: [Route]) -> [String] {
        ["www.google.com", "login.microsoftonline.com", "teams.microsoft.com", "outlook.office365.com", "www.youtube.com", "github.com"]
            + routes.compactMap(\.domain).prefix(3)
    }

    /// Servers that were slow or silent for most names they were asked: the slow name server.
    public var slowServers: [(address: String, slow: Int, of: Int)] {
        var order: [String] = []
        var tally: [String: (slow: Int, of: Int)] = [:]
        for s in names.flatMap(\.servers) {
            if tally[s.address] == nil { order.append(s.address) }
            var t = tally[s.address] ?? (0, 0)
            t.of += 1
            if !s.answered && s.status != "NXDOMAIN" || (s.ms ?? 0) >= Self.quickMs { t.slow += 1 }
            tally[s.address] = t
        }
        return order.compactMap { a in tally[a].flatMap { $0.of > 0 && $0.slow * 2 >= $0.of && $0.slow > 0 ? (a, $0.slow, $0.of) : nil } }
    }

    /// Names slow or failing through macOS, slowest first.
    public var slowNames: [NameCheck] {
        names.filter { ($0.macMs ?? Int.max) >= Self.slowMs }.sorted { ($0.macMs ?? Int.max) > ($1.macMs ?? Int.max) }
    }

    /// Where lookups go, each name's times, and the earlier slow ones.
    public func tables(gateway: String?, vpn: String?) -> [InsightTable] {
        var out: [InsightTable] = []
        if !routes.isEmpty {
            out.append(InsightTable(title: "Where name lookups go", columns: ["Names", "DNS servers, in order", "Who runs it"],
                                    rows: routes.map { r in
                                        [r.domain.map { "ending in \($0)" } ?? "Everything else",
                                         r.servers.isEmpty ? "none" : r.servers.joined(separator: ", "),
                                         r.servers.map { Self.owner($0, gateway: gateway, vpn: vpn) }.uniqued().joined(separator: "; ")]
                                    }))
        }
        if !names.isEmpty {
            func ms(_ m: Int) -> String { m >= 1000 ? String(format: "%.1f s", Double(m) / 1000) : "\(m) ms" }
            out.append(InsightTable(title: "Names looked up just now (! slow, ✗ failed)", columns: ["Name", "Through macOS", "Each DNS server asked directly"],
                                    rows: names.map { n in
                                        let mac = n.macMs.map { ($0 >= Self.slowMs ? "! " : "") + ms($0) } ?? "✗ not found"
                                        let direct = n.servers.map { s -> String in
                                            guard let m = s.ms, let st = s.status else { return "✗ \(s.address) no answer" }
                                            let mark = st != "NOERROR" && st != "NXDOMAIN" ? "✗ " : m >= Self.quickMs ? "! " : ""
                                            return "\(mark)\(s.address) \(st == "NOERROR" ? ms(m) : "\(st) in \(ms(m))")"
                                        }.joined(separator: "; ")
                                        return [n.name, mac, direct.isEmpty ? "none" : direct]
                                    }))
        }
        if !recentSlow.isEmpty {
            out.append(InsightTable(title: "Slow lookups of \(name) in the last day, newest first", columns: ["When", "Took"],
                                    rows: recentSlow.prefix(12).map { p in
                                        [Date(timeIntervalSince1970: TimeInterval(p.t)).formatted(.dateTime.weekday(.abbreviated).hour().minute()),
                                         p.ms.map { $0 >= 1000 ? String(format: "%.1f s", Double($0) / 1000) : "\($0) ms" } ?? "?"]
                                    } + (recentSlow.count > 12 ? [["and \(recentSlow.count - 12) earlier", ""]] : [])))
        }
        return out
    }

    /// Under this a server answered quickly.
    public static let quickMs = 150

    /// Who runs a DNS server, in words: the router, a VPN, Cloudflare, the internet provider…
    public static func owner(_ a: String, gateway: String?, vpn: String?) -> String {
        let known: [String: String] = [
            "1.1.1.1": "Cloudflare public DNS", "1.0.0.1": "Cloudflare public DNS",
            "8.8.8.8": "Google public DNS", "8.8.4.4": "Google public DNS",
            "9.9.9.9": "Quad9 public DNS", "149.112.112.112": "Quad9 public DNS",
            "208.67.222.222": "Cisco OpenDNS", "208.67.220.220": "Cisco OpenDNS",
            "2606:4700:4700::1111": "Cloudflare public DNS", "2606:4700:4700::1001": "Cloudflare public DNS",
            "2001:4860:4860::8888": "Google public DNS", "2001:4860:4860::8844": "Google public DNS",
        ]
        if let k = known[a] { return k }
        let bare = a.split(separator: "%").first.map(String.init) ?? a
        if bare == gateway { return "your router" }
        if bare.lowercased().hasPrefix("fe80:") { return "your router (IPv6)" }
        let parts = bare.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4, parts[0] == 100, (64...127).contains(parts[1]) {
            return vpn.map { "\($0) (its tunnel address)" } ?? "a VPN or your provider's shared address range"
        }
        if DNSMap.isPrivate(bare) || bare.lowercased().hasPrefix("fd") {
            return vpn.map { "a private server, likely \($0) or the company network" } ?? "a server on this local network"
        }
        return vpn.map { "a public server, set by your internet provider or \($0)" } ?? "a public server, most likely your internet provider's"
    }

    /// What it means, in words: one line, a longer why, and what to do.
    public func explain(gateway: String?, vpn: String?, at: Date) -> (detail: String, why: String, steps: [String]) {
        func who(_ s: Server) -> String { "\(s.address) (\(Self.owner(s.address, gateway: gateway, vpn: vpn)))" }
        func said(_ s: Server) -> String {
            guard let ms = s.ms, let st = s.status else { return "no answer within 2 s" }
            return st == "NOERROR" ? "answered in \(ms) ms" : "\(st) in \(ms) ms"
        }
        let when = at.formatted(date: .omitted, time: .shortened)
        var why = "At \(when) System Sentinel looked up \(name) the way apps do, through macOS: \(resolved ? "\(macMs) ms" : "it failed after \(macMs) ms")."
        if let a = againMs { why += " Again straight after: \(a) ms." }
        if servers.isEmpty {
            why += " This Mac has no DNS server set."
        } else {
            why += " Then it asked each DNS server directly, in the order macOS uses them:\n"
                + servers.enumerated().map { "\($0.offset + 1). \(who($0.element)): \(said($0.element))" }.joined(separator: "\n")
        }
        let quick = servers.filter { $0.answered && ($0.ms ?? .max) < Self.quickMs }
        let first = servers.first
        var detail: String
        var steps: [String] = []
        if servers.isEmpty {
            detail = "No DNS server is set, so nothing can be looked up."
            steps = ["Turn Wi-Fi off and on, or set DNS 1.1.1.1 in System Settings, Network, Details, DNS."]
        } else if let f = first, !f.answered || (f.ms ?? 0) >= Self.quickMs, let q = quick.first {
            detail = "Coming from \(who(f)): it \(said(f)), and macOS waits for it before trying the next. \(q.address) (\(Self.owner(q.address, gateway: gateway, vpn: vpn))) \(said(q))."
            steps = [f.address == gateway || Self.owner(f.address, gateway: gateway, vpn: vpn).hasPrefix("your router") ? "Restart the router: its DNS is struggling." : "Ask whoever runs \(f.address) (\(Self.owner(f.address, gateway: gateway, vpn: vpn))), or IT if it is a company server.",
                     "Or put \(q.address) first in System Settings, Network, Details, DNS."]
        } else if !quick.isEmpty {
            let mac = "The DNS servers answer quickly (\(quick.map { "\($0.address) in \($0.ms ?? 0) ms" }.joined(separator: ", "))), so the delay is on this Mac"
            if let a = againMs, a < Self.quickMs {
                detail = mac + ", and only that first time: a lookup straight after took \(a) ms. A one-off, often the Mac waking the network up or a name not yet cached."
                steps = ["Nothing to do unless it keeps happening; if it does, flush the DNS cache (Checkup, Quick fixes)."]
            } else {
                detail = mac + ": " + (vpn.map { "most likely \($0), which inspects or redirects lookups before they leave" } ?? "its DNS cache, or a security, filter or VPN app that checks lookups") + "."
                steps = ["Flush the DNS cache (Checkup, Quick fixes)."]
                if let v = vpn { steps.append("If it stays slow, quit or reconnect \(v) and check again; if that fixes it, tell IT.") }
                else { steps.append("If it stays slow, check for a content filter or VPN app in System Settings, Network, Filters & Proxies.") }
            }
        } else if servers.allSatisfy({ !$0.answered }) {
            detail = "No DNS server answered directly: \(servers.map(who).joined(separator: ", ")). The network is blocking or dropping lookups."
            steps = ["Turn Wi-Fi off and on.", "If on a VPN, reconnect it; otherwise restart the router."]
        } else {
            let slowest = servers.compactMap(\.ms).max() ?? 0
            detail = "Every DNS server is slow (up to \(slowest) ms): \(servers.map { "\(who($0)) \(said($0))" }.joined(separator: "; ")). The delay is on the way to them: the router, the line or the provider."
            steps = ["Restart the router.", "Try DNS 1.1.1.1 in System Settings, Network, Details, DNS. If that is also slow, the internet line itself is slow."]
        }
        let slowList = slowNames.filter { $0.name != name }
        if !slowList.isEmpty {
            detail += " Slow just now: " + slowList.prefix(4).map { n in
                "\(n.name) " + (n.macMs.map { $0 >= 1000 ? String(format: "%.1f s", Double($0) / 1000) : "\($0) ms" } ?? "failed")
            }.joined(separator: ", ") + "."
        } else if !names.isEmpty {
            detail += " The \(names.count) other names tried just now were quick."
        }
        let bad = slowServers
        if !bad.isEmpty {
            detail += " Slow DNS server: " + bad.map { "\($0.address) (\(Self.owner($0.address, gateway: gateway, vpn: vpn))), slow for \($0.slow) of \($0.of) names" }.joined(separator: "; ") + "."
        }
        return (detail, why, steps)
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] { var seen = Set<Element>(); return filter { seen.insert($0).inserted } }
}
