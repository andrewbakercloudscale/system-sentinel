import Foundation

// MARK: Addresses as numbers

/// An address as numbers, for range lookups: IPv4 as 32 bits, IPv6 as two 64-bit halves.
public enum IPNumber: Equatable, Sendable {
    case v4(UInt32)
    case v6(hi: UInt64, lo: UInt64)

    public init?(_ s: String) {
        var t = s.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        if let pct = t.firstIndex(of: "%") { t = String(t[..<pct]) }
        guard let b = DNSMap.bytes(t) else { return nil }
        if b.count == 4 {
            self = .v4(b.reduce(0) { $0 << 8 | UInt32($1) })
        } else {
            // An IPv4 address written as IPv6 (::ffff:1.2.3.4) is the IPv4 address.
            if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {
                self = .v4(b[12...].reduce(0) { $0 << 8 | UInt32($1) }); return
            }
            self = .v6(hi: b[0..<8].reduce(0) { $0 << 8 | UInt64($1) }, lo: b[8...].reduce(0) { $0 << 8 | UInt64($1) })
        }
    }
}

/// The last index whose start is at or below `x` in a sorted array of range starts.
func floorIndex<T: Comparable>(_ starts: [T], _ x: T) -> Int? {
    var lo = 0, hi = starts.count - 1, found: Int?
    while lo <= hi {
        let mid = (lo + hi) / 2
        if starts[mid] <= x { found = mid; lo = mid + 1 } else { hi = mid - 1 }
    }
    return found
}

// MARK: Country and network owner, offline

/// Country and network owner (AS number and name) of any address, from the DB-IP Lite
/// databases built into the app (Resources/geo.bin, scripts/make-geo.py; CC BY 4.0,
/// https://db-ip.com). Nothing is asked of anyone: the lookup happens on the Mac.
public final class GeoIP: @unchecked Sendable {
    public struct Place: Equatable, Sendable {
        /// Two-letter ISO code ("ZA"), nil when the database has none.
        public let country: String?
        public let asn: UInt32?
        public let network: String?
    }

    /// The month of the DB-IP data ("2026-12").
    public let month: String
    public let networkNames: Int
    private let names: [UInt32: String]
    private let a4s: [UInt32], a4v: [UInt32]
    private let a6s: [UInt64], a6v: [UInt32]
    private let c4s: [UInt32], c4v: [UInt16]
    private let c6s: [UInt64], c6v: [UInt16]

    /// `data`: geo.bin as built (raw DEFLATE).
    public init?(data: Data) {
        guard let raw = try? (data as NSData).decompressed(using: .zlib) as Data else { return nil }
        var r = Reader(raw)
        guard r.bytes(7) == Array("SSGEO1\n".utf8) else { return nil }
        month = String(decoding: r.bytes(7), as: UTF8.self).trimmingCharacters(in: .whitespaces)
        var n: [UInt32: String] = [:]
        let count = Int(r.u32())
        n.reserveCapacity(count)
        for _ in 0..<count {
            let asn = r.u32()
            let len = Int(r.u16())
            n[asn] = String(decoding: r.bytes(len), as: UTF8.self)
        }
        names = n
        networkNames = count
        func t4() -> ([UInt32], [UInt32]) { let c = Int(r.u32()); return ((0..<c).map { _ in r.u32() }, (0..<c).map { _ in r.u32() }) }
        func t6() -> ([UInt64], [UInt32]) { let c = Int(r.u32()); return ((0..<c).map { _ in r.u64() }, (0..<c).map { _ in r.u32() }) }
        func cc() -> UInt16 { let b = r.bytes(2); return b.count == 2 ? UInt16(b[0]) << 8 | UInt16(b[1]) : 0 }
        (a4s, a4v) = t4()
        (a6s, a6v) = t6()
        let c4 = Int(r.u32()); c4s = (0..<c4).map { _ in r.u32() }; c4v = (0..<c4).map { _ in cc() }
        let c6 = Int(r.u32()); c6s = (0..<c6).map { _ in r.u64() }; c6v = (0..<c6).map { _ in cc() }
        guard !r.failed, !a4s.isEmpty, !c4s.isEmpty else { return nil }
    }

    public static func load(_ url: URL) -> GeoIP? { (try? Data(contentsOf: url)).flatMap(GeoIP.init(data:)) }

    public func lookup(_ ip: String) -> Place? {
        guard let n = IPNumber(ip) else { return nil }
        var asn: UInt32 = 0, code: UInt16 = 0
        switch n {
        case .v4(let x):
            if let i = floorIndex(a4s, x) { asn = a4v[i] }
            if let i = floorIndex(c4s, x) { code = c4v[i] }
        case .v6(let hi, _):
            if let i = floorIndex(a6s, hi) { asn = a6v[i] }
            if let i = floorIndex(c6s, hi) { code = c6v[i] }
        }
        let cc = code == 0 || code == 0x2d2d ? nil : String(decoding: [UInt8(code >> 8), UInt8(code & 0xff)], as: UTF8.self)
        guard asn != 0 || cc != nil else { return nil }
        return Place(country: cc, asn: asn == 0 ? nil : asn, network: asn == 0 ? nil : names[asn])
    }

    /// "South Africa", from the two-letter code.
    public static func countryName(_ code: String?) -> String {
        guard let code else { return "Unknown" }
        return Locale(identifier: "en_GB").localizedString(forRegionCode: code) ?? code
    }

    private struct Reader {
        let d: [UInt8]
        var i = 0
        var failed = false
        init(_ data: Data) { d = [UInt8](data) }
        mutating func bytes(_ n: Int) -> [UInt8] {
            guard i + n <= d.count else { failed = true; i = d.count; return [] }
            defer { i += n }
            return Array(d[i..<i + n])
        }
        mutating func u16() -> UInt16 {
            guard i + 2 <= d.count else { failed = true; return 0 }
            defer { i += 2 }
            return UInt16(d[i]) | UInt16(d[i + 1]) << 8
        }
        mutating func u32() -> UInt32 {
            guard i + 4 <= d.count else { failed = true; return 0 }
            defer { i += 4 }
            return UInt32(d[i]) | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2]) << 16 | UInt32(d[i + 3]) << 24
        }
        mutating func u64() -> UInt64 {
            guard i + 8 <= d.count else { failed = true; return 0 }
            var v: UInt64 = 0
            for k in 0..<8 { v |= UInt64(d[i + k]) << (8 * UInt64(k)) }
            i += 8
            return v
        }
    }
}

// MARK: Threat lists

/// The public lists of addresses to worry about. Matching happens on the Mac: no address this
/// Mac talked to is sent anywhere to be checked.
public enum ThreatKind: String, CaseIterable, Sendable, Comparable {
    case botnet, drop, compromised, organisation, tor

    public static func < (a: ThreatKind, b: ThreatKind) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }

    public var title: String {
        switch self {
        case .botnet: "Botnet control server"
        case .drop: "Hijacked or criminal network"
        case .compromised: "Known compromised host"
        case .organisation: "On your organisation's list"
        case .tor: "Tor relay"
        }
    }

    /// What a match means, honestly.
    public var meaning: String {
        switch self {
        case .botnet: "abuse.ch Feodo Tracker lists it as a command server for banking malware (Emotet, Dridex, QakBot and others). An app talking to it is a strong sign of infection: IT should look now."
        case .drop: "Spamhaus DROP lists the whole network as hijacked or run by criminals. Nothing legitimate should be there: IT should look now."
        case .compromised: "Emerging Threats lists it as a host recently seen attacking others. It may be a hacked server that also hosts something ordinary, so check which app talked to it and why."
        case .organisation: "Your IT team put this address on its own watch list."
        case .tor: "A relay of the Tor anonymity network. Tor hides where traffic goes, which many companies do not allow. Not proof of harm: the Tor Browser, some privacy tools and malware all use it."
        }
    }

    /// Where the list comes from, and its terms.
    public var source: String {
        switch self {
        case .botnet: "abuse.ch Feodo Tracker (CC0)"
        case .drop: "Spamhaus DROP and DROPv6 (free to use, not resold)"
        case .compromised: "Emerging Threats compromised IPs (Proofpoint, free)"
        case .organisation: "Your organisation (ThreatListURL)"
        case .tor: "Tor Project relay list (public)"
        }
    }

    /// Red: act now. Orange: worth a look.
    public var serious: Bool { self == .botnet || self == .drop || self == .organisation }
}

/// One list, ready to match: single addresses, IPv4 ranges and IPv6 ranges (to /64).
public struct ThreatList: Sendable {
    public let kind: ThreatKind
    /// When the list was fetched (or built into the app).
    public var updated: Date?
    /// "downloaded", "built in" or "saved copy".
    public var origin: String
    public private(set) var exact = Set<String>()
    private var v4: [(UInt32, UInt32)] = []
    private var v6: [(UInt64, UInt64)] = []
    private var v4Starts: [UInt32] = []
    private var v6Starts: [UInt64] = []

    public var count: Int { exact.count + v4.count + v6.count }

    public init(kind: ThreatKind, text: String, updated: Date? = nil, origin: String = "downloaded") {
        self.kind = kind; self.updated = updated; self.origin = origin
        for token in ThreatList.tokens(text) { add(token) }
        v4.sort { $0.0 < $1.0 }; v6.sort { $0.0 < $1.0 }
        v4 = ThreatList.merge(v4); v6 = ThreatList.merge(v6)
        v4Starts = v4.map(\.0); v6Starts = v6.map(\.0)
    }

    /// The addresses in a list: one address or CIDR range a line ("#" and ";" start comments),
    /// Spamhaus' JSON lines ({"cidr": …}) or the Tor Project's relay summary (Onionoo JSON).
    static func tokens(_ text: String) -> [String] {
        let trimmed = text.drop { $0.isWhitespace }
        if trimmed.hasPrefix("{"), text.contains("\"relays\""),
           let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let relays = o["relays"] as? [[String: Any]] {
            return relays.flatMap { ($0["a"] as? [String]) ?? [] }
        }
        var out: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") || line.hasPrefix("//") { continue }
            if line.hasPrefix("{") {
                if let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let c = o["cidr"] as? String { out.append(c) }
                continue
            }
            if let first = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," || $0 == ";" }).first { out.append(String(first)) }
        }
        return out
    }

    private mutating func add(_ token: String) {
        let parts = token.split(separator: "/", maxSplits: 1)
        let addr = String(parts[0]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard let n = IPNumber(addr) else { return }
        let bits = parts.count > 1 ? Int(parts[1]) : nil
        switch n {
        case .v4(let x):
            guard let b = bits, b < 32 else { exact.insert(ThreatList.canonical(n)); return }
            guard b >= 8 else { return }   // a list entry wider than a /8 is a mistake, not a threat
            let mask: UInt32 = b == 0 ? 0 : ~UInt32(0) << UInt32(32 - b)
            v4.append((x & mask, x | ~mask))
        case .v6(let hi, _):
            guard let b = bits, b <= 64 else { exact.insert(ThreatList.canonical(n)); return }
            guard b >= 16 else { return }
            let mask: UInt64 = ~UInt64(0) << UInt64(64 - b)
            v6.append((hi & mask, hi | ~mask))
        }
    }

    private static func merge<T: Comparable>(_ r: [(T, T)]) -> [(T, T)] {
        var out: [(T, T)] = []
        for x in r {
            if let last = out.last, x.0 <= last.1 { out[out.count - 1].1 = max(last.1, x.1) } else { out.append(x) }
        }
        return out
    }

    static func canonical(_ n: IPNumber) -> String {
        switch n {
        case .v4(let x): return "\(x >> 24).\(x >> 16 & 0xff).\(x >> 8 & 0xff).\(x & 0xff)"
        case .v6(let hi, let lo): return String(hi, radix: 16) + ":" + String(lo, radix: 16)
        }
    }

    public func contains(_ ip: String) -> Bool {
        guard let n = IPNumber(ip) else { return false }
        if exact.contains(ThreatList.canonical(n)) { return true }
        switch n {
        case .v4(let x): if let i = floorIndex(v4Starts, x) { return x <= v4[i].1 }
        case .v6(let hi, _): if let i = floorIndex(v6Starts, hi) { return hi <= v6[i].1 }
        }
        return false
    }
}

// MARK: Who this Mac talked to

/// Every public address the check saw this Mac talk to, with its country, network owner and
/// any list it is on: "Who this Mac talked to" in the network check.
public enum Contacts {
    /// "none" rather than "0 MB" for a connection that moved nothing (an attempt with no answer).
    public static func amount(_ b: UInt64) -> String { b == 0 ? "none" : NetWatch.bytes(b) }

    /// The default WatchCountries: countries under broad US or EU sanctions. An organisation
    /// sets its own with WatchCountries.
    public static let defaultWatchCountries: Set<String> = ["BY", "CU", "IR", "KP", "RU", "SY"]

    public struct Destination: Sendable, Identifiable {
        public let ip: String
        public var bytesIn: UInt64 = 0
        public var bytesOut: UInt64 = 0
        public var connections = 0
        /// Connection attempts that got no answer.
        public var failed = 0
        public var processes: [String] = []
        public var pids: [Int32] = []
        public var ports: [Int] = []
        public var first: Date
        public var last: Date
        public var place: GeoIP.Place?
        public var threats: [ThreatKind] = []
        public var watchedCountry = false
        public var id: String { ip }
        public var bytes: UInt64 { bytesIn &+ bytesOut }
        public var concern: Bool { !threats.isEmpty || watchedCountry }
        public var serious: Bool { threats.contains(where: \.serious) }
        /// Why it is listed, worst first.
        public var reasons: [String] {
            threats.sorted().map(\.title) + (watchedCountry ? ["Country on the watch list (\(GeoIP.countryName(place?.country)))"] : [])
        }
    }

    public struct Country: Sendable, Identifiable {
        public let code: String?
        public var bytes: UInt64 = 0
        public var addresses = 0
        public var connections = 0
        public var failed = 0
        public var watched = false
        /// Data and addresses by kind, for the map: what each circle is made of.
        public var byKind: [MapKind: (bytes: UInt64, addresses: Int)] = [:]
        public var id: String { code ?? "??" }
        public var name: String { GeoIP.countryName(code) }
    }

    /// The colour of a circle on the map: what kind of traffic it is.
    public enum MapKind: String, CaseIterable, Sendable, Comparable {
        case normal, watchedCountry, tor, threat
        public static func < (a: MapKind, b: MapKind) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
        public init(_ d: Destination) {
            if d.threats.contains(where: { $0 != .tor }) { self = .threat }
            else if d.threats.contains(.tor) { self = .tor }
            else if d.watchedCountry { self = .watchedCountry }
            else { self = .normal }
        }
        public var title: String {
            switch self {
            case .normal: "Normal traffic"
            case .watchedCountry: "Watched country"
            case .tor: "Tor relay"
            case .threat: "On a threat list"
            }
        }
    }

    public struct Network: Sendable, Identifiable {
        public let asn: UInt32?
        public var name: String
        public var country: String?
        public var bytes: UInt64 = 0
        public var addresses = 0
        public var connections = 0
        public var processes: [String] = []
        public var flagged = 0
        public var id: String { asn.map { "AS\($0)" } ?? "unknown" }
        public var label: String { asn.map { "AS\($0)" } ?? "Unknown" }
    }

    public struct Summary: Sendable {
        public var destinations: [Destination] = []
        public var countries: [Country] = []
        public var networks: [Network] = []
        /// Destinations on a list or in a watched country, worst first.
        public var concerns: [Destination] = []
        /// Private addresses (this network, the VPN) left out.
        public var privateAddresses = 0
        public var bytes: UInt64 { destinations.reduce(0) { $0 &+ $1.bytes } }
    }

    /// Traffic to one address from one program: a connection in the check, or a minute of the
    /// Network tab's last hour.
    public struct Traffic: Sendable {
        public var ip: String
        public var process: String
        public var pid: Int32
        public var port: Int?
        public var bytesIn: UInt64
        public var bytesOut: UInt64
        public var connections: Int
        /// Connection attempts that got no answer.
        public var failed: Int
        public var first: Date
        public var last: Date
        public init(ip: String, process: String, pid: Int32, port: Int?, bytesIn: UInt64, bytesOut: UInt64,
                    connections: Int = 1, failed: Int = 0, first: Date, last: Date) {
            self.ip = ip; self.process = process; self.pid = pid; self.port = port; self.bytesIn = bytesIn; self.bytesOut = bytesOut
            self.connections = connections; self.failed = failed; self.first = first; self.last = last
        }
    }

    /// Every connection the check watched.
    public static func traffic(_ w: NetWatch.Watch) -> [Traffic] {
        w.conns.values.map { c in
            let new = w.started.map { c.firstAt > $0 } ?? false
            let failed = !c.seenOpen && (c.vanishedConnecting || c.synSeconds >= 3)
            return Traffic(ip: c.first.remoteHost, process: c.first.process, pid: c.first.pid, port: c.first.remotePort,
                           bytesIn: c.received(new: new), bytesOut: c.sent(new: new), failed: failed ? 1 : 0, first: c.firstAt, last: c.lastAt)
        }
    }

    /// The Network tab's last hour: data per app and address per minute, and the attempts that got no answer.
    public static func traffic(flows: [ConnectionTracker.Flow], problems: [ConnectionProblem], now: Date = Date()) -> [Traffic] {
        var out = flows.map { f in
            Traffic(ip: f.host, process: f.process, pid: f.pid, port: nil, bytesIn: f.rx, bytesOut: f.tx, connections: 0,
                    first: Date(timeIntervalSince1970: Double(f.minute * 60)), last: Date(timeIntervalSince1970: Double(f.minute * 60 + 59)))
        }
        for p in problems where p.kind == .noAnswer {
            out.append(Traffic(ip: p.host, process: p.process, pid: p.pids.first ?? 0, port: p.port, bytesIn: 0, bytesOut: 0,
                               connections: 0, failed: p.count, first: p.last, last: p.last))
        }
        return out
    }

    public static func isPublic(_ ip: String) -> Bool {
        guard DNSMap.isIP(ip) else { return false }
        return !(DNSMap.isPrivate(ip) || ip.hasPrefix("fe80") || ip.hasPrefix("ff") || ip.hasPrefix("224.") || ip.hasPrefix("239.") || ip == "255.255.255.255")
    }

    /// The check's connections, by remote address, then by country and network owner.
    public static func summarize(_ w: NetWatch.Watch, geo: GeoIP?, lists: [ThreatList], watchCountries: Set<String>) -> Summary {
        summarize(traffic(w), geo: geo, lists: lists, watchCountries: watchCountries)
    }

    /// Traffic grouped by remote address, then by country and network owner.
    public static func summarize(_ traffic: [Traffic], geo: GeoIP?, lists: [ThreatList], watchCountries: Set<String>) -> Summary {
        var byIP: [String: Destination] = [:]
        var privates = Set<String>()
        for c in traffic {
            let ip = c.ip
            guard isPublic(ip) else { privates.insert(ip); continue }
            var d = byIP[ip] ?? Destination(ip: ip, first: c.first, last: c.last)
            d.bytesIn &+= c.bytesIn
            d.bytesOut &+= c.bytesOut
            d.connections += c.connections
            d.failed += c.failed
            if !d.processes.contains(c.process) { d.processes.append(c.process) }
            if !d.pids.contains(c.pid) { d.pids.append(c.pid) }
            if let p = c.port, !d.ports.contains(p) { d.ports.append(p) }
            d.first = min(d.first, c.first); d.last = max(d.last, c.last)
            byIP[ip] = d
        }
        var s = Summary()
        s.privateAddresses = privates.count
        var countries: [String: Country] = [:]
        var networks: [String: Network] = [:]
        for var d in byIP.values {
            d.place = geo?.lookup(d.ip)
            d.threats = lists.filter { $0.contains(d.ip) }.map(\.kind).sorted()
            d.watchedCountry = d.place?.country.map(watchCountries.contains) ?? false
            d.ports.sort()
            let ck = d.place?.country ?? "??"
            var c = countries[ck] ?? Country(code: d.place?.country, watched: d.watchedCountry)
            c.bytes &+= d.bytes; c.addresses += 1; c.connections += d.connections; c.failed += d.failed
            let mk = MapKind(d)
            var k = c.byKind[mk] ?? (0, 0)
            k.bytes &+= d.bytes; k.addresses += 1
            c.byKind[mk] = k
            countries[ck] = c
            let nk = d.place?.asn.map(String.init) ?? "?"
            var n = networks[nk] ?? Network(asn: d.place?.asn, name: d.place?.network ?? "Unknown owner", country: d.place?.country)
            n.bytes &+= d.bytes; n.addresses += 1; n.connections += d.connections
            for p in d.processes where !n.processes.contains(p) { n.processes.append(p) }
            if d.concern { n.flagged += 1 }
            networks[nk] = n
            s.destinations.append(d)
        }
        s.destinations.sort { ($0.bytes, $0.ip) > ($1.bytes, $1.ip) }
        s.countries = countries.values.sorted { ($0.bytes, $0.addresses, $0.id) > ($1.bytes, $1.addresses, $1.id) }
        s.networks = networks.values.sorted { ($0.bytes, $0.addresses, $0.id) > ($1.bytes, $1.addresses, $1.id) }
        s.concerns = s.destinations.filter(\.concern).sorted {
            ($0.serious ? 0 : 1, $0.threats.first ?? .tor, -Int(min($0.bytes, UInt64(Int.max)))) < ($1.serious ? 0 : 1, $1.threats.first ?? .tor, -Int(min($1.bytes, UInt64(Int.max))))
        }
        return s
    }

    /// The section of the plain-text report.
    public static func text(_ s: Summary, lists: [ThreatList], geoMonth: String?, watchCountries: Set<String>,
                            names: [String: String] = [:], programs: [Int32: (app: String?, program: String)] = [:]) -> String {
        let d = DateFormatter(); d.dateFormat = "d MMM yyyy"
        var t = "\n\n\(heading)\n" + String(repeating: "=", count: heading.count) + "\n"
        t += "Every public address this Mac's apps opened a TCP connection to during the check, with its country and network owner"
        t += " (DB-IP Lite\(geoMonth.map { " \($0)" } ?? ""), built into the app), checked on this Mac against public threat lists. No address is sent anywhere to be checked.\n"
        t += "\(s.destinations.count) public addresses, \(s.countries.count) countries, \(s.networks.count) networks, \(NetWatch.bytes(s.bytes)) moved"
        t += s.privateAddresses > 0 ? "; \(s.privateAddresses) private addresses (this network or the VPN) left out.\n" : ".\n"
        t += "\nWORTH A LOOK\n"
        if s.concerns.isEmpty { t += "Nothing: no address on a threat list, no Tor relay, no country on the watch list.\n" }
        for c in s.concerns.prefix(40) {
            let apps = c.pids.compactMap { p in programs[p].map { $0.app ?? $0.program } }
            let who = (apps.isEmpty ? c.processes : apps).joined(separator: ", ")
            t += "! \(c.ip)\(names[c.ip].map { " (\($0))" } ?? ""): \(c.reasons.joined(separator: "; "))\n"
            t += "  \(GeoIP.countryName(c.place?.country)), \(c.place?.asn.map { "AS\($0) " } ?? "")\(c.place?.network ?? "unknown owner")"
            t += " · apps: \(who) · ports \(c.ports.map(String.init).joined(separator: ", ")) · \(c.connections) connection\(c.connections == 1 ? "" : "s"), \(Contacts.amount(c.bytes))\n"
            for k in c.threats { t += "  \(k.title): \(k.meaning)\n" }
        }
        t += "\nCOUNTRIES\n"
        for c in s.countries.prefix(30) {
            t += "\(pad(c.name + (c.watched ? " (watched)" : ""), 34)) \(pad(Contacts.amount(c.bytes), 12)) \(c.addresses) address\(c.addresses == 1 ? "" : "es"), \(c.connections) connection\(c.connections == 1 ? "" : "s")\n"
        }
        t += "\nNETWORKS (AS NUMBERS)\n"
        for n in s.networks.prefix(40) {
            t += "\(pad(n.label, 10)) \(pad(n.name, 40)) \(pad(n.country ?? "--", 3)) \(pad(Contacts.amount(n.bytes), 12)) \(n.addresses) addr · \(n.processes.prefix(4).joined(separator: ", "))\(n.flagged > 0 ? " · \(n.flagged) flagged" : "")\n"
        }
        t += "\nLISTS CHECKED\n"
        for l in lists {
            t += "- \(l.kind.source): \(l.count) entries, \(l.origin)\(l.updated.map { " \(d.string(from: $0))" } ?? "")\n"
        }
        if lists.isEmpty { t += "- None available: only countries and networks were looked up.\n" }
        t += "- Watched countries: \(watchCountries.sorted().map { GeoIP.countryName($0) }.joined(separator: ", "))\n"
        t += "- Lists miss new threats and cloud addresses change hands, so a clean result is not a guarantee and a match is a lead to check, not proof. This complements EDR and web filtering; it does not replace them.\n"
        return t
    }

    public static let heading = "WHO THIS MAC TALKED TO"

    static func pad(_ s: String, _ w: Int) -> String {
        let t = s.count > w ? String(s.prefix(w - 1)) + "…" : s
        return t.padding(toLength: w, withPad: " ", startingAt: 0)
    }

    /// For summary.json: what IT's console and assistant need.
    public static func json(_ s: Summary) -> [String: Any] {
        [
            "addresses": s.destinations.count, "countries_count": s.countries.count, "networks_count": s.networks.count,
            "countries": s.countries.prefix(30).map { ["code": $0.code ?? "", "name": $0.name, "bytes": Int(min($0.bytes, UInt64(Int.max))), "addresses": $0.addresses, "watched": $0.watched] as [String: Any] },
            "networks": s.networks.prefix(40).map { ["asn": Int($0.asn ?? 0), "name": $0.name, "country": $0.country ?? "", "bytes": Int(min($0.bytes, UInt64(Int.max))), "addresses": $0.addresses, "processes": $0.processes, "flagged": $0.flagged] as [String: Any] },
            "concerns": s.concerns.prefix(50).map { c in
                ["ip": c.ip, "reasons": c.reasons, "lists": c.threats.map(\.rawValue), "country": c.place?.country ?? "", "asn": Int(c.place?.asn ?? 0),
                 "network": c.place?.network ?? "", "processes": c.processes, "ports": c.ports, "connections": c.connections,
                 "bytes": Int(min(c.bytes, UInt64(Int.max))), "serious": c.serious] as [String: Any]
            },
        ]
    }
}

// MARK: World map

/// The outline of the land and a point per country (Resources/world.json, scripts/make-world.py;
/// Natural Earth, public domain), for drawing traffic on a map without any map service.
public struct WorldMap: Sendable {
    public let land: [[(lon: Double, lat: Double)]]
    public let places: [String: (lon: Double, lat: Double)]
    /// The latitudes shown: Antarctica is left out.
    public static let north = 84.0
    public static let south = -58.0

    public init?(data: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let land = o["land"] as? [[[Double]]], let places = o["places"] as? [String: [Double]] else { return nil }
        self.land = land.map { $0.compactMap { $0.count == 2 ? (lon: $0[0], lat: $0[1]) : nil } }
        var p: [String: (lon: Double, lat: Double)] = [:]
        for (k, v) in places where v.count == 2 { p[k] = (v[0], v[1]) }
        self.places = p
    }

    public static func load(_ url: URL) -> WorldMap? { (try? Data(contentsOf: url)).flatMap(WorldMap.init(data:)) }

    /// Where a longitude and latitude fall in a box of `width` × `height` (equirectangular).
    public static func point(lon: Double, lat: Double, width: Double, height: Double) -> (x: Double, y: Double) {
        ((lon + 180) / 360 * width, (north - lat) / (north - south) * height)
    }

    /// Height for a width that keeps the map's proportions.
    public static func height(for width: Double) -> Double { width * (north - south) / 360 }
}
