import Darwin
import Foundation

// MARK: Connections

/// One socket from `netstat -anv`: who owns it, where it goes, how far it got.
public struct NetConn: Equatable, Sendable {
    public enum Proto: String, Sendable { case tcp, udp }
    public let proto: Proto
    public let local: String
    public let remoteHost: String
    public let remotePort: Int
    /// TCP state (ESTABLISHED, SYN_SENT, TIME_WAIT…); empty for UDP.
    public let state: String
    public let rx: UInt64
    public let tx: UInt64
    public let pid: Int32
    /// As netstat prints it: cut to 16 characters.
    public let process: String

    public init(proto: Proto, local: String, remoteHost: String, remotePort: Int, state: String,
                rx: UInt64, tx: UInt64, pid: Int32, process: String) {
        self.proto = proto; self.local = local; self.remoteHost = remoteHost; self.remotePort = remotePort
        self.state = state; self.rx = rx; self.tx = tx; self.pid = pid; self.process = process
    }

    /// The same socket from one sample to the next.
    public var key: String { "\(proto.rawValue) \(local) \(remoteHost).\(remotePort) \(pid)" }
    public var isOpen: Bool { proto == .udp || ["ESTABLISHED", "SYN_SENT", "SYN_RCVD"].contains(state) }
    /// Loopback and link-local: this Mac talking to itself, not the network.
    public var isLocal: Bool { NetParse.isLoopback(remoteHost) }
}

public enum NetParse {
    /// `netstat -anv -p tcp` or `-p udp`. Columns: proto, recv-q, send-q, local, foreign,
    /// [state], rxbytes, txbytes, rhiwat, shiwat, process:pid… UDP has no state column.
    public static func netstat(_ s: String) -> [NetConn] {
        var out: [NetConn] = []
        for line in s.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard f.count >= 10, let proto: NetConn.Proto = f[0].hasPrefix("tcp") ? .tcp : (f[0].hasPrefix("udp") ? .udp : nil) else { continue }
            let hasState = proto == .tcp
            let state = hasState ? f[5] : ""
            guard state != "LISTEN" else { continue }
            let base = hasState ? 6 : 5
            guard f.count > base + 4, let rx = UInt64(f[base]), let tx = UInt64(f[base + 1]) else { continue }
            // "process:pid": names can hold spaces ("Google Chrome He:8224"), so join until the
            // field that ends in ":digits".
            var i = base + 4
            var name = ""
            var pid: Int32?
            while i < f.count {
                name += (name.isEmpty ? "" : " ") + f[i]
                if let c = name.lastIndex(of: ":"), let p = Int32(name[name.index(after: c)...]) {
                    pid = p
                    name = String(name[..<c])
                    break
                }
                i += 1
            }
            guard let pid, let (host, port) = split(f[4]), host != "*" else { continue }
            out.append(NetConn(proto: proto, local: f[3], remoteHost: host, remotePort: port, state: state,
                               rx: rx, tx: tx, pid: pid, process: name))
        }
        return out
    }

    /// "142.251.155.119.443" or "2a00:1450::1.443" to host and port.
    static func split(_ addr: String) -> (String, Int)? {
        guard let dot = addr.lastIndex(of: "."), let port = Int(addr[addr.index(after: dot)...]) else { return nil }
        return (String(addr[..<dot]), port)
    }

    public static func isLoopback(_ host: String) -> Bool {
        host.hasPrefix("127.") || host == "::1" || host.hasPrefix("fe80") || host == "localhost"
    }

    /// `nettop -P -L 1 -n -x -J …`: the header names the columns, in nettop's own order.
    public static func nettop(_ s: String) -> [Int32: AppTraffic] {
        var cols: [String] = []
        var out: [Int32: AppTraffic] = [:]
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            var f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            if f.last == "" { f.removeLast() }
            if cols.isEmpty {
                if f.contains("bytes_in") { cols = f }
                continue
            }
            guard f.count >= cols.count, cols.count >= 2, connection(f[0]) == nil else { continue }
            // Process names may contain commas: the counters are the last columns.
            let n = cols.count - 1
            let values = Array(f.suffix(n))
            let ident = f.dropLast(n).joined(separator: ",")
            guard let dot = ident.lastIndex(of: "."), let pid = Int32(ident[ident.index(after: dot)...]) else { continue }
            var t = out[pid] ?? AppTraffic(pid: pid, name: String(ident[..<dot]))
            for (c, v) in zip(cols.dropFirst(), values) {
                let x = UInt64(v) ?? 0
                switch c {
                case "bytes_in": t.bytesIn += x
                case "bytes_out": t.bytesOut += x
                case "packets_in": t.packetsIn += x
                case "packets_out": t.packetsOut += x
                case "re-tx": t.resent += x
                default: break
                }
            }
            out[pid] = t
        }
        return out
    }

    /// A per-connection row of nettop without -P ("tcp4 10.0.0.2:51234<->1.2.3.4:443"):
    /// the remote host and the local port. nil for a process row.
    public static func connection(_ ident: String) -> (remote: String, localPort: Int?)? {
        guard ident.count > 5, ["tcp4 ", "tcp6 ", "udp4 ", "udp6 "].contains(String(ident.prefix(5))),
              let arrow = ident.range(of: "<->") else { return nil }
        let sep: Character = ident.hasPrefix("tcp4") || ident.hasPrefix("udp4") ? ":" : "."
        func hostPort(_ s: Substring) -> (String, Int?) {
            guard let i = s.lastIndex(of: sep) else { return (String(s), nil) }
            return (String(s[..<i]), Int(s[s.index(after: i)...]))
        }
        let local = hostPort(ident[ident.index(ident.startIndex, offsetBy: 5)..<arrow.lowerBound])
        let remote = hostPort(ident[arrow.upperBound...])
        return (remote.0, local.1)
    }

    /// Every socket from `nettop -L 1 -n -x -J state,bytes_in,bytes_out` (without -P), listeners
    /// included, in the same shape netstat gave. Since macOS 26.2 `netstat -anv` lists no
    /// internet sockets to an ordinary user; nettop still shows each one with its byte counters.
    public static func nettopSockets(_ s: String) -> [NetConn] {
        var out: [NetConn] = []
        var cols: [String] = []
        var owner: (pid: Int32, name: String)?
        for line in s.split(separator: "\n") {
            var f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            if f.last == "" { f.removeLast() }
            if cols.isEmpty { if f.contains("bytes_in") { cols = f }; continue }
            guard f.count >= cols.count, cols.count >= 2 else { continue }
            let n = cols.count - 1
            let values = Array(f.suffix(n))
            let ident = f.dropLast(n).joined(separator: ",")
            func col(_ name: String) -> String { cols.firstIndex(of: name).map { values[$0 - 1] } ?? "" }
            guard ident.count > 5, ["tcp4 ", "tcp6 ", "udp4 ", "udp6 "].contains(String(ident.prefix(5))) else {
                owner = ident.lastIndex(of: ".").flatMap { d in Int32(ident[ident.index(after: d)...]).map { ($0, String(ident[..<d])) } }
                continue
            }
            guard let owner, let arrow = ident.range(of: "<->") else { continue }
            let sep: Character = ident.hasPrefix("tcp4") || ident.hasPrefix("udp4") ? ":" : "."
            let local = String(ident[ident.index(ident.startIndex, offsetBy: 5)..<arrow.lowerBound])
            let remote = ident[arrow.upperBound...]
            let host = remote.lastIndex(of: sep).map { String(remote[..<$0]) } ?? String(remote)
            let port = remote.lastIndex(of: sep).flatMap { Int(remote[remote.index(after: $0)...]) } ?? 0
            let proto: NetConn.Proto = ident.hasPrefix("tcp") ? .tcp : .udp
            let state = proto == .tcp ? netstatState(col("state")) : ""
            guard state == "LISTEN" || host != "*" else { continue }
            out.append(NetConn(proto: proto, local: local, remoteHost: host, remotePort: port, state: state,
                               rx: UInt64(col("bytes_in")) ?? 0, tx: UInt64(col("bytes_out")) ?? 0,
                               pid: owner.pid, process: owner.name))
        }
        return out
    }

    /// Open and closing connections from nettop, without listeners: what netstat used to give.
    public static func nettopConnections(_ s: String) -> [NetConn] {
        nettopSockets(s).filter { $0.state != "LISTEN" }
    }

    /// nettop's "SynReceived" or "FinWait2" as netstat spelled it ("SYN_RCVD", "FIN_WAIT_2").
    static func netstatState(_ s: String) -> String {
        switch s {
        case "SynReceived": return "SYN_RCVD"
        case "FinWait1": return "FIN_WAIT_1"
        case "FinWait2": return "FIN_WAIT_2"
        default:
            var o = ""
            for ch in s { if ch.isUppercase, !o.isEmpty { o += "_" }; o += ch.uppercased() }
            return o
        }
    }

    /// The other end is this Mac or a private network: loopback, link-local, private and
    /// carrier-grade (VPN) ranges, multicast. Anything else is the internet.
    public static func isLocalAddress(_ raw: String) -> Bool {
        var h = raw.lowercased()
        if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }
        if h.hasPrefix("::ffff:") { h = String(h.dropFirst(7)) }
        if h.contains(":") {
            return h == "::1" || h.hasPrefix("fe8") || h.hasPrefix("fe9") || h.hasPrefix("fea") || h.hasPrefix("feb")
                || h.hasPrefix("fc") || h.hasPrefix("fd") || h.hasPrefix("ff")
        }
        let o = h.split(separator: ".").compactMap { Int($0) }
        guard o.count == 4 else { return false }
        switch o[0] {
        case 10, 127: return true
        case 172: return (16...31).contains(o[1])
        case 192: return o[1] == 168
        case 169: return o[1] == 254
        case 100: return (64...127).contains(o[1])
        case 224...255: return true
        default: return false
        }
    }

    /// Bytes in and out of each process's open connections whose other end is local, per
    /// connection, from nettop without -P. Unconnected sockets count only for mDNS (5353).
    public static func localConnections(_ s: String) -> [Int32: [String: (bytesIn: UInt64, bytesOut: UInt64)]] {
        var out: [Int32: [String: (bytesIn: UInt64, bytesOut: UInt64)]] = [:]
        var header = false
        var pid: Int32?
        for line in s.split(separator: "\n") {
            var f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            if f.last == "" { f.removeLast() }
            if !header { header = f.contains("bytes_in"); continue }
            guard f.count >= 3 else { continue }
            if let c = connection(f[0]) {
                guard let pid else { continue }
                let local = c.remote == "*" ? c.localPort == 5353 : isLocalAddress(c.remote)
                guard local, let i = UInt64(f[1]), let o = UInt64(f[2]), i + o > 0 else { continue }
                out[pid, default: [:]][f[0]] = (i, o)
            } else {
                let ident = f.dropLast(2).joined(separator: ",")
                pid = ident.lastIndex(of: ".").flatMap { Int32(ident[ident.index(after: $0)...]) }
            }
        }
        return out
    }

    /// The first resolver's nameservers from `scutil --dns`, in order, without repeats.
    public static func dnsServers(_ s: String) -> [String] {
        var out: [String] = []
        for line in s.split(separator: "\n") where line.contains("nameserver[") {
            guard let v = line.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces), !out.contains(v) else { continue }
            out.append(v)
        }
        return out
    }
}

/// Network totals for one process since it started, from nettop.
public struct AppTraffic: Equatable, Sendable {
    public let pid: Int32
    public let name: String
    public var bytesIn: UInt64 = 0
    public var bytesOut: UInt64 = 0
    public var packetsIn: UInt64 = 0
    public var packetsOut: UInt64 = 0
    /// TCP bytes sent again because the first copy was lost.
    public var resent: UInt64 = 0
    public init(pid: Int32, name: String, bytesIn: UInt64 = 0, bytesOut: UInt64 = 0, packetsIn: UInt64 = 0, packetsOut: UInt64 = 0, resent: UInt64 = 0) {
        self.pid = pid; self.name = name; self.bytesIn = bytesIn; self.bytesOut = bytesOut
        self.packetsIn = packetsIn; self.packetsOut = packetsOut; self.resent = resent
    }
}

// MARK: Following connections over time

/// Watches sockets come and go between samples, to see what a single look cannot: secure
/// connections that open and drop within seconds (a handshake refused, a proxy or certificate
/// problem, an app retrying in a loop), connections that never get answered, and which hosts
/// the traffic actually goes to.
public final class ConnectionTracker {
    /// Something that went wrong with a connection.
    public struct Event: Equatable, Sendable {
        public enum Kind: String, Sendable {
            /// HTTPS (or other TLS) that closed within seconds having received almost nothing.
            case shortTLS
            /// Stayed in SYN_SENT: the other side never answered.
            case noAnswer
        }
        public let kind: Kind
        public let at: Date
        public let pid: Int32
        public let process: String
        public let host: String
        public let port: Int
        /// How long it lasted, at most (between samples).
        public let seconds: TimeInterval
        public let rx: UInt64
        public let tx: UInt64
        public init(kind: Kind, at: Date, pid: Int32, process: String, host: String, port: Int, seconds: TimeInterval, rx: UInt64, tx: UInt64) {
            self.kind = kind; self.at = at; self.pid = pid; self.process = process; self.host = host
            self.port = port; self.seconds = seconds; self.rx = rx; self.tx = tx
        }
    }

    /// Bytes to and from one remote host, by one process, in one minute.
    public struct Flow: Equatable, Sendable {
        public let minute: Int
        public let pid: Int32
        public let process: String
        public let host: String
        public var rx: UInt64
        public var tx: UInt64
    }

    struct Seen {
        var conn: NetConn
        var first: Date
        var last: Date
        var closedAt: Date?
        var synSince: Date?
        var reportedNoAnswer = false
    }

    private var seen: [String: Seen] = [:]
    public private(set) var events: [Event] = []
    private var flows: [String: Flow] = [:]
    private var lastSample: Date?
    /// Kept for this long.
    public let window: TimeInterval
    /// Ports where a connection means TLS.
    public static let tlsPorts: Set<Int> = [443, 993, 995, 465, 587, 853, 8443]
    /// A TLS connection that closed in under this, with less than `shortBytes` received.
    public static let shortSeconds: TimeInterval = 10
    public static let shortBytes: UInt64 = 8_000

    public init(window: TimeInterval = 3600) { self.window = window }

    public func update(_ conns: [NetConn], at now: Date) {
        let gap = lastSample.map { now.timeIntervalSince($0) } ?? 0
        lastSample = now
        var current = Set<String>()
        for c in conns where !c.isLocal {
            current.insert(c.key)
            if var s = seen[c.key] {
                addFlow(c, previous: s.conn, at: now)
                s.conn = c
                s.last = now
                if !c.isOpen, s.closedAt == nil { s.closedAt = now; finish(s, at: now) }
                if c.state == "SYN_SENT" {
                    if let since = s.synSince, now.timeIntervalSince(since) >= 5, !s.reportedNoAnswer {
                        s.reportedNoAnswer = true
                        record(.noAnswer, c, seconds: now.timeIntervalSince(since), at: now)
                    }
                } else { s.synSince = nil }
                seen[c.key] = s
            } else {
                // New since the last look. Already closed (TIME_WAIT): it opened and ended
                // between two samples, so it lasted at most `gap` seconds.
                addFlow(c, previous: nil, at: now)
                var s = Seen(conn: c, first: now, last: now)
                if c.state == "SYN_SENT" { s.synSince = now }
                if !c.isOpen {
                    s.closedAt = now
                    if gap > 0 { judge(c, seconds: gap, at: now) }
                }
                seen[c.key] = s
            }
        }
        // Gone without a closing state seen: ended between samples.
        for (k, s) in seen where !current.contains(k) {
            if s.closedAt == nil { finish(s, at: now) }
            seen[k] = nil
        }
        let cutoff = now.addingTimeInterval(-window)
        events.removeAll { $0.at < cutoff }
        let minute = Int(cutoff.timeIntervalSince1970 / 60)
        flows = flows.filter { $0.value.minute >= minute }
    }

    private func finish(_ s: Seen, at now: Date) {
        judge(s.conn, seconds: now.timeIntervalSince(s.first), at: now)
    }

    private func judge(_ c: NetConn, seconds: TimeInterval, at now: Date) {
        // Nothing sent means no handshake was tried: a reachability probe (connect and close,
        // as network monitors and claude-burst's hotspot watch do), not a failed one. A real
        // attempt sends its ClientHello first, a few hundred bytes.
        guard c.proto == .tcp, Self.tlsPorts.contains(c.remotePort), c.tx > 0,
              seconds <= Self.shortSeconds, c.rx < Self.shortBytes else { return }
        record(.shortTLS, c, seconds: seconds, at: now)
    }

    private func record(_ kind: Event.Kind, _ c: NetConn, seconds: TimeInterval, at now: Date) {
        events.append(Event(kind: kind, at: now, pid: c.pid, process: c.process, host: c.remoteHost, port: c.remotePort,
                            seconds: seconds, rx: c.rx, tx: c.tx))
    }

    private func addFlow(_ c: NetConn, previous: NetConn?, at now: Date) {
        let rx = c.rx >= (previous?.rx ?? 0) ? c.rx - (previous?.rx ?? 0) : c.rx
        let tx = c.tx >= (previous?.tx ?? 0) ? c.tx - (previous?.tx ?? 0) : c.tx
        guard rx + tx > 0 else { return }
        let minute = Int(now.timeIntervalSince1970 / 60)
        let k = "\(minute) \(c.pid) \(c.remoteHost)"
        var f = flows[k] ?? Flow(minute: minute, pid: c.pid, process: c.process, host: c.remoteHost, rx: 0, tx: 0)
        f.rx += rx
        f.tx += tx
        flows[k] = f
    }

    /// Open connections now.
    public var open: [NetConn] { seen.values.map(\.conn).filter(\.isOpen) }

    /// Bytes per (process, host) since `since`.
    public func flows(since: Date) -> [Flow] {
        let m = Int(since.timeIntervalSince1970 / 60)
        var acc: [String: Flow] = [:]
        for f in flows.values where f.minute >= m {
            let k = "\(f.pid) \(f.host)"
            if var a = acc[k] { a.rx += f.rx; a.tx += f.tx; acc[k] = a } else { acc[k] = f }
        }
        return acc.values.sorted { $0.rx + $0.tx > $1.rx + $1.tx }
    }

    /// Feeds sockets from a test or a replay.
    public func reset() { seen = [:]; events = []; flows = [:]; lastSample = nil }
}

/// Repeated failures folded by who and where: "Chrome to 1.2.3.4:443, 14 times".
public struct ConnectionProblem: Equatable, Sendable, Identifiable {
    public let kind: ConnectionTracker.Event.Kind
    public let process: String
    public let pids: [Int32]
    public let host: String
    public let port: Int
    public let count: Int
    public let last: Date
    public var id: String { "\(kind.rawValue) \(process) \(host) \(port)" }

    public static func group(_ events: [ConnectionTracker.Event], since: Date) -> [ConnectionProblem] {
        var acc: [String: [ConnectionTracker.Event]] = [:]
        for e in events where e.at >= since {
            acc["\(e.kind.rawValue)|\(e.process)|\(e.host)|\(e.port)", default: []].append(e)
        }
        return acc.values.compactMap { list in
            guard let f = list.first else { return nil }
            return ConnectionProblem(kind: f.kind, process: f.process, pids: Array(Set(list.map(\.pid))).sorted(),
                                     host: f.host, port: f.port, count: list.count, last: list.map(\.at).max() ?? f.at)
        }
        .sorted { ($0.count, $0.last) > ($1.count, $1.last) }
    }
}

// MARK: Whole-Mac traffic

/// Bytes through each interface since boot, 64-bit (getifaddrs' counters wrap at 4 GB).
public enum InterfaceCounters {
    public static func read() -> [String: (rx: UInt64, tx: UInt64)] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return [:] }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return [:] }
        var out: [String: (UInt64, UInt64)] = [:]
        var i = 0
        while i + MemoryLayout<if_msghdr>.size <= len {
            let (msglen, type): (Int, Int32) = buf.withUnsafeBytes { p in
                let h = p.load(fromByteOffset: i, as: if_msghdr.self)
                return (Int(h.ifm_msglen), Int32(h.ifm_type))
            }
            guard msglen > 0 else { break }
            if type == RTM_IFINFO2, i + MemoryLayout<if_msghdr2>.size <= len {
                let h = buf.withUnsafeBytes { $0.load(fromByteOffset: i, as: if_msghdr2.self) }
                var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                if if_indextoname(UInt32(h.ifm_index), &name) != nil {
                    out[String(cString: name)] = (h.ifm_data.ifi_ibytes, h.ifm_data.ifi_obytes)
                }
            }
            i += msglen
        }
        return out
    }

    /// Real traffic: Wi-Fi and Ethernet (en*), not loopback, VPN tunnels (which carry the same
    /// bytes again) or Apple's private links.
    public static func physical(_ name: String) -> Bool { name.hasPrefix("en") }
}

/// Download and upload speed, from interface counters read every few seconds.
public struct Throughput: Sendable {
    public struct Point: Equatable, Sendable {
        public let at: Date
        public let down: Double
        public let up: Double
    }
    public private(set) var points: [Point] = []
    private var last: (at: Date, rx: UInt64, tx: UInt64)?
    public let keep: TimeInterval

    public init(keep: TimeInterval = 3600) { self.keep = keep }

    public mutating func record(rx: UInt64, tx: UInt64, at now: Date) {
        defer { last = (now, rx, tx) }
        guard let l = last, now > l.at else { return }
        let dt = now.timeIntervalSince(l.at)
        // A counter that went backwards (an interface reset) gives no reading, not a negative one.
        guard rx >= l.rx, tx >= l.tx else { return }
        points.append(Point(at: now, down: Double(rx - l.rx) / dt, up: Double(tx - l.tx) / dt))
        let keep = self.keep
        points.removeAll { now.timeIntervalSince($0.at) > keep }
    }

    public var latest: Point? { points.last }
    public func peak(since: Date) -> Point? {
        points.filter { $0.at >= since }.max { $0.down + $0.up < $1.down + $1.up }
    }
}

// MARK: The connection itself

public struct WiFiInfo: Equatable, Sendable {
    public var ssid: String?
    public var rssi: Int
    public var noise: Int
    /// Mbit/s the link runs at now.
    public var txRate: Double
    public var channel: Int?
    /// 2.4, 5 or 6 (GHz).
    public var band: Double?
    public var width: Int?
    public init(ssid: String? = nil, rssi: Int, noise: Int, txRate: Double, channel: Int? = nil, band: Double? = nil, width: Int? = nil) {
        self.ssid = ssid; self.rssi = rssi; self.noise = noise; self.txRate = txRate
        self.channel = channel; self.band = band; self.width = width
    }

    /// Signal over noise, in dB: what decides speed and dropouts more than signal alone.
    public var snr: Int { rssi - noise }

    public enum Quality: Int, Sendable, Comparable {
        case poor, fair, good, excellent
        public static func < (a: Quality, b: Quality) -> Bool { a.rawValue < b.rawValue }
        public var label: String { ["Poor", "Fair", "Good", "Excellent"][rawValue] }
    }

    public var quality: Quality {
        if rssi >= -55 && snr >= 35 { return .excellent }
        if rssi >= -67 && snr >= 25 { return .good }
        if rssi >= -75 && snr >= 15 { return .fair }
        return .poor
    }
}

public struct LinkHealth: Equatable, Sendable {
    public var routerMs: Double?
    public var routerLoss: Double?
    public var internetMs: Double?
    public var internetLoss: Double?
    public var dnsMs: Double?
    public var dnsOK = true
    /// The largest packet that gets through in one piece, and what the interface allows.
    public var pathMTU: Int?
    public var interfaceMTU: Int?
    /// Pings to the internet got no answer but TCP did, so the internet figures are TCP handshakes:
    /// a zero trust network or firewall that drops ICMP.
    public var icmpBlocked = false
    /// Loss, resends and fragmentation judged together; nil until the first full test.
    public var packets: PacketHealth?
    /// A slow or failed lookup traced: each DNS server asked directly. Nil when lookups were quick.
    public var dnsProbe: DNSProbe?
    /// The packet size sweep in full, from the last time it ran.
    public var mtuTrace: MTUTrace?
    public var at: Date

    /// Packets bigger than the path allows get split or dropped: a path well short of the
    /// interface. A few bytes short (1492 on PPPoE lines) is normal; connections size to fit.
    public var fragments: Bool {
        guard let p = pathMTU, let i = interfaceMTU else { return false }
        return p < i && p < PacketHealth.normalPathMTU
    }
    public init(routerMs: Double? = nil, routerLoss: Double? = nil, internetMs: Double? = nil, internetLoss: Double? = nil,
                dnsMs: Double? = nil, dnsOK: Bool = true, pathMTU: Int? = nil, interfaceMTU: Int? = nil,
                icmpBlocked: Bool = false, packets: PacketHealth? = nil, at: Date) {
        self.routerMs = routerMs; self.routerLoss = routerLoss; self.internetMs = internetMs
        self.internetLoss = internetLoss; self.dnsMs = dnsMs; self.dnsOK = dnsOK
        self.pathMTU = pathMTU; self.interfaceMTU = interfaceMTU; self.icmpBlocked = icmpBlocked; self.packets = packets; self.at = at
    }
}

/// Are packets getting through whole and first time: resends, fragments, and whether full-size
/// packets fit the path, including through a tunnel such as Zscaler.
public struct PacketHealth: Equatable, Sendable {
    /// A path this size or more is normal (PPPoE takes 8 bytes, many VPNs 60-100): not a problem.
    public static let normalPathMTU = 1400
    /// TCP bytes sent again, as a percent of bytes sent, over the last few minutes (nettop re-tx).
    public var resentPercent: Double?
    /// Since the previous test: packets this Mac had to split, and pieces lost before reassembly.
    public var fragmentsMade: UInt64 = 0
    public var fragmentsLost: UInt64 = 0
    /// A tunnel interface carrying internet traffic, and the largest packet that reaches its server
    /// outside the tunnel. The tunnel's packets plus its wrapping must fit in that.
    public var tunnel: TunnelPath?

    public struct TunnelPath: Equatable, Sendable {
        public var name: String
        public var interface: String
        public var mtu: Int
        public var edge: String?
        public var underlayMTU: Int?
        public init(name: String, interface: String, mtu: Int, edge: String? = nil, underlayMTU: Int? = nil) {
            self.name = name; self.interface = interface; self.mtu = mtu; self.edge = edge; self.underlayMTU = underlayMTU
        }
        /// What the tunnel adds to each packet: room for the largest common wrapping
        /// (WireGuard over IPv6 80, IPsec 73, DTLS and GRE less).
        public static let overhead = 80
        /// The tunnel MTU that fits the path, never under 1280 (the IPv6 minimum).
        public var fittingMTU: Int? { underlayMTU.map { max(1280, $0 - Self.overhead) } }
        public var fits: Bool? { underlayMTU.map { mtu + Self.overhead <= $0 } }
    }

    public init(resentPercent: Double? = nil, fragmentsMade: UInt64 = 0, fragmentsLost: UInt64 = 0, tunnel: TunnelPath? = nil) {
        self.resentPercent = resentPercent; self.fragmentsMade = fragmentsMade; self.fragmentsLost = fragmentsLost; self.tunnel = tunnel
    }

    /// `netstat -s -p ip`: (packets split by this Mac, pieces dropped before reassembly).
    public static func fragmentCounters(_ s: String) -> (made: UInt64, lost: UInt64) {
        var made: UInt64 = 0, lost: UInt64 = 0
        for line in s.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard let n = UInt64(t.prefix { $0.isNumber }) else { continue }
            // netstat says "datagram" for 0 or 1 and "datagrams" otherwise.
            if t.contains("output datagram") && t.hasSuffix("fragmented") { made = n }
            else if t.contains("dropped (dup or out of space)") || t.contains("dropped after timeout") { lost += n }
        }
        return (made, lost)
    }

    /// Bytes sent and bytes resent between two nettop readings, from processes in both.
    public static func resent(from a: [Int32: AppTraffic], to b: [Int32: AppTraffic]) -> (sent: UInt64, resent: UInt64) {
        var sent: UInt64 = 0, again: UInt64 = 0
        for (pid, n) in b {
            guard let o = a[pid], n.bytesOut >= o.bytesOut, n.resent >= o.resent else { continue }
            sent += n.bytesOut - o.bytesOut
            again += n.resent - o.resent
        }
        return (sent, again)
    }
}

public struct NetworkLink: Equatable, Sendable {
    public var interface: String?
    public var gateway: String?
    public var address: String?
    public var dns: [String] = []
    /// A VPN or security tunnel by name, when one is running.
    public var vpn: String?
    public var wifi: WiFiInfo?
    public init(interface: String? = nil, gateway: String? = nil, address: String? = nil, dns: [String] = [], vpn: String? = nil, wifi: WiFiInfo? = nil) {
        self.interface = interface; self.gateway = gateway; self.address = address; self.dns = dns; self.vpn = vpn; self.wifi = wifi
    }

    /// An iPhone or iPad sharing its connection: data may be metered.
    public var isHotspot: Bool { gateway == "172.20.10.1" }

    /// The network by name, for the issue log: "Wi-Fi “Office” via Zscaler", "Personal Hotspot".
    public var label: String {
        var s = kind
        // macOS gives the Wi-Fi name only with Location access; the router's address tells networks apart otherwise.
        if !isHotspot, let n = wifi?.ssid, !n.isEmpty { s += " “\(n)”" } else if !isHotspot, let g = gateway { s += " (router \(g))" }
        if let v = vpn { s += " via \(v)" }
        return s
    }

    public var kind: String {
        guard let i = interface else { return "Offline" }
        if isHotspot { return "Personal Hotspot" }
        if wifi != nil { return "Wi-Fi" }
        if i.hasPrefix("utun") || i.hasPrefix("ipsec") || i.hasPrefix("ppp") { return "VPN" }
        return i.hasPrefix("en") ? "Ethernet" : i
    }

    /// VPN and security clients by process name.
    public static let vpnClients: [String: String] = [
        "ZscalerTunnel": "Zscaler", "GlobalProtect": "GlobalProtect", "PanGPS": "GlobalProtect", "vpnagentd": "Cisco AnyConnect",
        "acwebsecagent": "Cisco Umbrella", "openvpn": "OpenVPN", "wireguard-go": "WireGuard", "tailscaled": "Tailscale",
        "NordVPN": "NordVPN", "ExpressVPN": "ExpressVPN", "FortiClient": "FortiClient", "nesessionmanager": "VPN",
        "Cloudflare WARP": "Cloudflare WARP", "warp-svc": "Cloudflare WARP", "netskope": "Netskope", "stAgentSvc": "Netskope",
    ]

    /// Zero trust clients: they carry traffic to their own cloud, filter it there and drop pings.
    public static let zeroTrustClients: Set<String> = ["Zscaler", "Netskope", "Cloudflare WARP"]

    /// On a zero trust network: pings get no answer and the client, not the Mac, is the firewall.
    public var zeroTrust: Bool { vpn.map(Self.zeroTrustClients.contains) ?? false }

    /// A zero trust client wins, then a named client over macOS's generic VPN service, which runs
    /// alongside most of them.
    /// Every zero trust client running, in a fixed order: some companies run two (Zscaler
    /// for web traffic, Netskope for data loss prevention), and both should be named. Matched
    /// by exact process name and by name contained (Netskope's app proxy runs as
    /// com.netskope.client.Netskope-Client.NetskopeClientMacAppProxy).
    public static func zeroTrust(processNames: [String]) -> [String] {
        var found = Set(processNames.compactMap { vpnClients[$0] })
        for n in processNames { if let v = DNSMap.tunnelApps.first(where: { n.localizedCaseInsensitiveContains($0.0) })?.1 { found.insert(v) } }
        return zeroTrustClients.sorted().filter(found.contains)
    }

    public static func vpn(processNames: [String]) -> String? {
        var found = processNames.compactMap { vpnClients[$0] }
        // A client whose process has another name ("Zscaler", "FortiTray"): the tunnel apps list.
        if found.allSatisfy({ $0 == "VPN" }) {
            found += processNames.compactMap { n in DNSMap.tunnelApps.first { n.localizedCaseInsensitiveContains($0.0) }?.1 }
        }
        return found.first(where: zeroTrustClients.contains) ?? found.first { $0 != "VPN" } ?? found.first
    }
}

// MARK: Packet size

/// The largest packet that crosses the path whole. Pings with the don't-fragment flag at
/// decreasing sizes: the biggest that gets an answer, plus 28 bytes of IP and ICMP headers.
public enum PathMTU {
    /// Binary search between 1200 and the interface's own limit. `probe(payload)` says whether
    /// a ping of that payload got through. Returns the path MTU, or nil if nothing got through.
    public static func find(interfaceMTU: Int, probe: (Int) -> Bool) -> Int? {
        var lo = 1200, hi = min(interfaceMTU - 28, 1472), best = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if probe(mid) { best = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return best > 0 ? best + 28 : nil
    }

    /// The same search, keeping every size tried and whether it got through, so the steps can be shown.
    public static func trace(interfaceMTU: Int, probe: (Int) -> Bool) -> (mtu: Int?, trials: [MTUTrace.Trial]) {
        var trials: [MTUTrace.Trial] = []
        let mtu = find(interfaceMTU: interfaceMTU) { size in
            let ok = probe(size)
            trials.append(MTUTrace.Trial(payload: size, ok: ok))
            return ok
        }
        return (mtu, trials)
    }
}

/// The do-not-split ping sweep to several hosts, as `ping -D -s size host` by hand, plus whether
/// split packets still get through and what TCP segment size connections actually agree.
public struct MTUTrace: Equatable, Sendable {
    public struct Trial: Equatable, Sendable {
        /// Ping data bytes; the packet is 28 more (IP and ICMP headers).
        public let payload: Int
        public let ok: Bool
        public init(payload: Int, ok: Bool) { self.payload = payload; self.ok = ok }
    }
    public struct Host: Equatable, Sendable {
        public let host: String
        public let pathMTU: Int?
        public let trials: [Trial]
        /// Who said "too big" (ICMP frag needed), and the size it gave: path MTU discovery working.
        public var tooBigFrom: String?
        public var tooBigMTU: Int?
        public init(host: String, pathMTU: Int?, trials: [Trial], tooBigFrom: String? = nil, tooBigMTU: Int? = nil) {
            self.host = host; self.pathMTU = pathMTU; self.trials = trials; self.tooBigFrom = tooBigFrom; self.tooBigMTU = tooBigMTU
        }
    }

    /// ping's "556 bytes from router.lan (10.71.0.1): frag needed and DF set (MTU 1492)".
    public static func tooBig(_ ping: String) -> (from: String, mtu: Int?)? {
        for line in ping.split(separator: "\n") where line.contains("frag needed") {
            guard let r = line.range(of: "bytes from ") else { continue }
            let rest = line[r.upperBound...]
            let from = String(rest.prefix { $0 != ":" })
            var mtu: Int?
            if let m = line.range(of: "(MTU ") { mtu = Int(line[m.upperBound...].prefix { $0.isNumber }) }
            return (from, mtu)
        }
        return nil
    }
    /// One TCP connection's agreed segment size (TCP_CONNECTION_INFO): the smaller of what each
    /// side announced, so a router clamping MSS shows here.
    public struct MSS: Equatable, Sendable {
        public let host: String
        public let address: String
        /// Data bytes per segment, after TCP options.
        public let maxseg: Int
        public let timestamps: Bool
        public init(host: String, address: String, maxseg: Int, timestamps: Bool) {
            self.host = host; self.address = address; self.maxseg = maxseg; self.timestamps = timestamps
        }
        /// The MSS announced, before the 12 bytes timestamps take from each segment.
        public var mss: Int { maxseg + (timestamps ? 12 : 0) }
    }
    public var hosts: [Host] = []
    /// A 1600-byte ping that must be split: did it get through? Nil if not tried.
    public var splitGetsThrough: Bool?
    public var mss: [MSS] = []
    public var interfaceMTU: Int
    public init(interfaceMTU: Int, hosts: [Host] = [], splitGetsThrough: Bool? = nil, mss: [MSS] = []) {
        self.interfaceMTU = interfaceMTU; self.hosts = hosts; self.splitGetsThrough = splitGetsThrough; self.mss = mss
    }

    /// The smallest path found: what every connection must fit.
    public var pathMTU: Int? { hosts.compactMap(\.pathMTU).min() }
    /// The largest MSS any server agreed: servers that announce 1460 show what the line allows.
    public var agreedMSS: Int? { mss.map(\.mss).max() }

    public enum Clamp: Equatable, Sendable {
        /// The path is the full interface size: nothing to clamp.
        case notNeeded
        /// Connections agree segments that fit the path (the router or provider clamps MSS).
        case clamped(mss: Int, fits: Int)
        /// Connections agree segments too big for the path: they lean on "too big" messages.
        case notClamped(mss: Int, fits: Int)
        case unknown
    }
    public var clamp: Clamp {
        guard let pm = pathMTU else { return .unknown }
        if pm >= interfaceMTU { return .notNeeded }
        guard let m = agreedMSS else { return .unknown }
        return m + 40 <= pm ? .clamped(mss: m, fits: pm - 40) : .notClamped(mss: m, fits: pm - 40)
    }

    /// The steps of one host's sweep, as "1472 no, 1336 yes … → 1492".
    public static func steps(_ h: Host) -> String {
        let t = h.trials.map { "\($0.payload) \($0.ok ? "yes" : "no")" }.joined(separator: ", ")
        return "\(h.host): \(t) → " + (h.pathMTU.map { "\($0 - 28) + 28 bytes of headers = \($0)" } ?? "nothing got through")
    }

    /// Lines for the card and the report: each sweep, the split test, the MSS and how to repeat it.
    public func lines() -> [String] {
        var out: [String] = []
        out.append("Do-not-split ping sweep (ping -D -s size host), largest data size that got through, per host:\n" + hosts.map(Self.steps).joined(separator: "\n"))
        if let pm = pathMTU {
            let payload = pm - 28
            let h = hosts.first { $0.pathMTU == pm }?.host ?? "1.1.1.1"
            out.append("Try it in Terminal: ping -D -c 3 -s \(payload) \(h) gets through; ping -D -c 3 -s \(payload + 1) \(h) does not.")
        }
        let told = hosts.filter { $0.tooBigFrom != nil }
        if let t = told.first, let from = t.tooBigFrom {
            out.append("\"Too big\" messages work: \(from) answered the oversized pings with \"frag needed and DF set\"\(t.tooBigMTU.map { " (MTU \($0))" } ?? ""). That message is how connections learn to send smaller (path MTU discovery), so oversized packets are resent smaller, not lost for good.")
        } else if let pm = pathMTU, pm < interfaceMTU {
            out.append("\"Too big\" messages: none came back. Oversized packets vanish silently (a black hole), so connections only cope if MSS is clamped.")
        }
        if let s = splitGetsThrough {
            out.append(s ? "Split packets: a 1600-byte ping, which must be split in two, got through, so the network passes fragments."
                         : "Split packets: a 1600-byte ping, which must be split in two, got no answer. Something drops fragments: anything too big is lost, not split.")
        }
        if !mss.isEmpty {
            out.append("TCP segment size agreed with real servers: " + mss.map { "\($0.host) \($0.mss)" }.joined(separator: ", ")
                       + ". A server announces 1460 on a normal line; a router clamping MSS lowers it to fit the line.")
        }
        switch clamp {
        case .clamped(let m, let f):
            out.append("MSS clamping is on: connections use up to \(m)-byte segments (\(m + 40)-byte packets), which fit the \(f + 40)-byte path. The router or the provider lowers it, so TCP never sends packets too big for the line.")
        case .notClamped(let m, let f):
            out.append("MSS clamping is off: connections use \(m)-byte segments (\(m + 40)-byte packets), but only \(f + 40) bytes fit. Each connection relies on a \"too big\" message coming back and resends smaller; where that message is blocked, big downloads and uploads stall. Clamp MSS to \(f) on the router.")
        case .notNeeded, .unknown: break
        }
        return out
    }
}

// MARK: TCP ping

/// Round trip from the TCP handshake, like tcping: for zero trust networks (Zscaler and the like),
/// which carry TCP but drop pings (ICMP). Opens a connection, times SYN to SYN-ACK, then resets it.
public enum TCPPing {
    /// Milliseconds for one handshake with a numeric IPv4 address, or nil when refused or timed out.
    public static func handshake(_ host: String, port: UInt16 = 443, timeout: TimeInterval = 2) -> Double? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return nil }
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let t0 = DispatchTime.now().uptimeNanoseconds
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if r != 0 {
            guard errno == EINPROGRESS else { return nil }
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&p, 1, Int32(timeout * 1000)) == 1 else { return nil }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == 0 else { return nil }
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
        // Close with a reset rather than a goodbye, so the far end holds nothing open.
        var lg = linger(l_onoff: 1, l_linger: 0)
        setsockopt(fd, SOL_SOCKET, SO_LINGER, &lg, socklen_t(MemoryLayout<linger>.size))
        return ms
    }

    /// Opens a connection and reads the segment size both ends agreed. Resolves names itself.
    public static func agreedSegment(_ host: String, port: UInt16 = 443, timeout: TimeInterval = 3) -> MTUTrace.MSS? {
        var hints = addrinfo()
        hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let ai = res else { return nil }
        defer { freeaddrinfo(res) }
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        if connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) != 0 {
            guard errno == EINPROGRESS else { return nil }
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&p, 1, Int32(timeout * 1000)) == 1 else { return nil }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == 0 else { return nil }
        }
        var info = tcp_connection_info()
        var len = socklen_t(MemoryLayout<tcp_connection_info>.size)
        guard getsockopt(fd, IPPROTO_TCP, TCP_CONNECTION_INFO, &info, &len) == 0, info.tcpi_maxseg > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: 64)
        let address: String = ai.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sa in
            var a = sa.pointee.sin_addr
            return inet_ntop(AF_INET, &a, &buf, 64).map { String(cString: $0) } ?? host
        }
        var lg = linger(l_onoff: 1, l_linger: 0)
        setsockopt(fd, SOL_SOCKET, SO_LINGER, &lg, socklen_t(MemoryLayout<linger>.size))
        return MTUTrace.MSS(host: host, address: address, maxseg: Int(info.tcpi_maxseg),
                            timestamps: info.tcpi_options & UInt32(TCPCI_OPT_TIMESTAMPS) != 0)
    }

    /// Servers that announce the full 1460 themselves (Akamai, Cloudflare, Netflix), so what is
    /// agreed shows the line's limit, not the server's.
    public static let mssHosts = ["www.apple.com", "1.1.1.1", "www.netflix.com"]

    /// Addresses tried when 1.1.1.1 gets no answer: some networks block Cloudflare's resolver
    /// (Zscaler on a phone hotspot does) while the internet works. Google DNS, then Apple.
    public static let fallbacks = ["8.8.8.8", "17.253.144.10"]

    /// The internet as TCP handshakes: 1.1.1.1 first, then each fallback until one answers.
    /// Down only when none does. Returns which address answered.
    public static func internet(count: Int = 5) -> (loss: Double, avg: Double?, host: String) {
        let first = ping("1.1.1.1", count: count)
        if first.loss < 100 { return (first.loss, first.avg, "1.1.1.1") }
        for h in fallbacks {
            let r = ping(h, count: 3)
            if r.loss < 100 { return (r.loss, r.avg, h) }
        }
        return (100, nil, "1.1.1.1")
    }

    /// `count` handshakes: loss and average, the same shape as a parsed ping.
    public static func ping(_ host: String, port: UInt16 = 443, count: Int = 5, interval: TimeInterval = 0.2,
                            timeout: TimeInterval = 2) -> (loss: Double, avg: Double?) {
        var times: [Double] = []
        for n in 0..<count {
            if n > 0 { Thread.sleep(forTimeInterval: interval) }
            if let ms = handshake(host, port: port, timeout: timeout) { times.append(ms) }
        }
        return (Double(count - times.count) / Double(count) * 100, times.isEmpty ? nil : times.reduce(0, +) / Double(times.count))
    }
}

// MARK: What is worth saying

public enum NetworkAnalysis {
    public struct AppRow: Equatable, Sendable {
        public let key: String
        public let name: String
        public let pids: [Int32]
        public let down: Double
        public let up: Double
        public let totalIn: UInt64
        public let totalOut: UInt64
        public let connections: Int
        /// Sent and received over the last hour, from the connections followed.
        public var hourIn: UInt64 = 0
        public var hourOut: UInt64 = 0
        public init(key: String, name: String, pids: [Int32], down: Double, up: Double, totalIn: UInt64, totalOut: UInt64, connections: Int,
                    hourIn: UInt64 = 0, hourOut: UInt64 = 0) {
            self.key = key; self.name = name; self.pids = pids; self.down = down; self.up = up
            self.totalIn = totalIn; self.totalOut = totalOut; self.connections = connections
            self.hourIn = hourIn; self.hourOut = hourOut
        }

        /// A VPN, zero trust client or web proxy: it carries every other app's traffic, so its
        /// volume, rate and connection count say nothing about it. Security agents too: their
        /// network filter (CrowdStrike Falcon, SentinelOne…) has other apps' inspected flows
        /// counted under it. Falcon showed 14 GB sent on a Mac whose Zscaler tunnel, which
        /// carries everything, had sent 4.7 GB in all. Never offered a Quit either.
        public var carriesOthers: Bool { NetworkAnalysis.isTunnel(name) || SecurityAgents.product(key + " " + name) != nil }
    }

    /// Names (or parts of names) of apps that carry other apps' traffic.
    static let tunnelNames: [String] = Array(Set(NetworkLink.vpnClients.keys).union(NetworkLink.vpnClients.values.filter { $0 != "VPN" })
        .union(DNSMap.tunnelApps.map(\.0)).union(DNSMap.tunnelApps.map(\.1))
        .union(["Zscaler", "Netskope", "Forcepoint", "Umbrella", "Palo Alto", "Twingate", "Proxyman", "Charles", "Squid", "Privoxy", "mitmproxy"]))

    public static func isTunnel(_ name: String) -> Bool {
        tunnelNames.contains { name.range(of: $0, options: .caseInsensitive) != nil }
    }

    static func gb(_ b: UInt64) -> String { ReportDocument.bytes(b) }

    /// One line on loss, resends and fragmentation: healthy, or what is wrong and the packet
    /// size to set, with the command.
    public static func packetInsight(link: NetworkLink, health h: LinkHealth, packets p: PacketHealth) -> Insight {
        let iface = link.interface ?? "en0"
        var bad: [String] = [], fine: [String] = [], why: [String] = [], steps: [String] = []
        var fixes: [FixAction] = []
        var unknown = false
        var tables: [InsightTable] = []

        if let loss = h.internetLoss {
            if loss >= 1 {
                bad.append("\(Int(loss.rounded()))% packet loss")
                steps.append("Loss: compare To the router in Quality. Loss there is the Wi-Fi or cable; loss only beyond it is the line, the provider\(link.vpn.map { " or \($0)" } ?? "").")
            } else { fine.append("no packet loss") }
            why.append(h.icmpBlocked ? "Loss: \(Int(loss.rounded()))% of TCP handshakes to 1.1.1.1 failed (pings are blocked here)."
                                     : "Loss: \(Int(loss.rounded()))% of pings to 1.1.1.1 got no answer.")
        }
        if let r = p.resentPercent {
            let pct = String(format: "%.1f", r)
            if r >= 2 {
                bad.append("\(pct)% of data resent")
                steps.append("Resends: usually a weak Wi-Fi signal, a busy link or a struggling \(link.vpn ?? "router"). Move closer to the router or use Ethernet and see if it drops.")
            } else { fine.append("\(pct)% resent") }
            why.append("Retries: \(pct)% of the data this Mac sent over TCP in the last few minutes had to be sent again. Under 1% is normal, over 2% slows everything down.")
        }

        var split = false
        if let t = p.tunnel, let fits = t.fits, let u = t.underlayMTU, let f = t.fittingMTU {
            why.append("Fragmentation: \(t.name) sends through \(t.interface) in packets up to \(t.mtu) bytes. Wrapped for the tunnel that is up to \(t.mtu + PacketHealth.TunnelPath.overhead), and the path to its server\(t.edge.map { " (\($0))" } ?? "") carries \(u), measured with do-not-split pings outside the tunnel.")
            if !fits {
                split = true
                bad.append("\(t.name) packets too big for the path")
                steps.append("Set the \(t.name) tunnel MTU to \(f) (TCP MSS \(f - 40)). It is IT's setting: the adapter or tunnel MTU in the client's profile.")
                steps.append("To test now, until the tunnel reconnects: sudo ifconfig \(t.interface) mtu \(f)")
                steps.append("Leave the Wi-Fi MTU at \(h.interfaceMTU ?? 1500): it is the tunnel's packets that must shrink.")
                fixes.append(.copy(text: "sudo ifconfig \(t.interface) mtu \(f)", label: "Copy tunnel MTU command"))
            } else {
                why.append("Correct values here: tunnel MTU \(f) or less (now \(t.mtu)), Wi-Fi or Ethernet MTU \(h.interfaceMTU ?? 1500). Nothing to change.")
            }
        } else if let pm = h.pathMTU, let i = h.interfaceMTU {
            let hosts = h.mtuTrace.map { $0.hosts.map(\.host).joined(separator: ", ") } ?? "1.1.1.1"
            why.append("Fragmentation: the largest packet that gets through in one piece is \(pm) bytes; this Mac sends up to \(i). Measured with do-not-split pings to \(hosts) (the tables above).")
            if let t = h.mtuTrace {
                why.append("How it is measured: pings marked do-not-split, at sizes halving the gap each time, show the biggest packet the line carries. A 1600-byte ping must be split, so it shows whether pieces get through. Opening real connections shows the TCP segment size (MSS) both ends agree: a server announces 1460 on a full 1500-byte line, and a router clamping MSS lowers it to fit a smaller one.")
                tables = Self.mtuTables(t)
                if let pm = t.pathMTU, let host = t.hosts.first(where: { $0.pathMTU == pm })?.host {
                    why.append("Try it in Terminal: ping -D -c 3 -s \(pm - 28) \(host) gets through; ping -D -c 3 -s \(pm - 27) \(host) does not.")
                }
            }
            let clamp = h.mtuTrace?.clamp
            let noSplit = h.mtuTrace?.splitGetsThrough == false
            if case .notClamped(let m, let f)? = clamp {
                split = true
                bad.append("MSS not clamped (\(m), needs \(f))")
                steps.append("Clamp TCP MSS to \(f) on the router (often \"MSS clamping\" or \"TCP MSS\" under WAN or PPPoE settings; on Linux routers: iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu). If the provider supplied the router, ask them to.")
                steps.append("Until then, for this Mac only: set its MTU to \(pm), so its own connections fit: sudo networksetup -setMTU \(iface) \(pm) (undo: sudo networksetup -setMTU \(iface) \(i)).")
                fixes.append(.copy(text: "sudo networksetup -setMTU \(iface) \(pm)", label: "Copy MTU command"))
                fixes.append(.openSettings(.network))
            }
            if noSplit {
                split = true
                bad.append("split packets dropped")
                steps.append("Something on the way drops split packets (often a firewall). Large UDP traffic (calls, VPNs, DNS) fails; ask the network owner to allow IP fragments, or lower the MTU to \(pm).")
            }
            // A path a few bytes short of the interface (1492 on PPPoE fibre and DSL, a little less
            // through some VPNs) is normal when MSS is clamped. Only a much smaller path, no
            // clamping, or pieces actually lost, is a problem.
            if split {
            } else if pm < i && pm >= PacketHealth.normalPathMTU && p.fragmentsLost == 0 {
                let clamped: Bool = { if case .clamped? = clamp { return true }; return false }()
                why.append("Why 1492 is normal: \(i - pm) bytes of each packet go to the line or a tunnel along the way (PPPoE fibre and DSL lines carry 1492). "
                           + (clamped ? "MSS is clamped, so connections fit and nothing is split or lost."
                                      : "Connections should size their packets to fit; whether MSS is clamped is checked every 30 minutes."))
            } else if pm < i {
                split = true
                bad.append("packets over \(pm) bytes get split")
                steps.append("Set this Mac's MTU to \(pm): System Settings, Network, Wi-Fi or Ethernet, Details, Hardware, Configure Manually, MTU Custom \(pm).")
                steps.append("Or in Terminal: sudo networksetup -setMTU \(iface) \(pm) (undo: sudo networksetup -setMTU \(iface) \(i)).")
                steps.append("Better for every device: clamp TCP MSS on the router or firewall to \(pm - 40) (IPv6: \(pm - 60)).")
                fixes.append(.copy(text: "sudo networksetup -setMTU \(iface) \(pm)", label: "Copy MTU command"))
                fixes.append(.openSettings(.network))
            } else {
                why.append("Correct values here: MTU \(i), TCP MSS \(i - 40). Nothing to change.")
            }
        } else {
            unknown = true
            why.append("Fragmentation: not measured. It needs do-not-split pings to 1.1.1.1 or to the tunnel's server, and neither answered.")
        }
        if p.fragmentsLost > 0 {
            split = true
            bad.append("\(p.fragmentsLost) packet pieces lost")
            why.append("Since the last test \(p.fragmentsLost) pieces of split packets never arrived, so whole packets were lost.")
        }
        if p.fragmentsMade > 0 {
            why.append("This Mac split \(p.fragmentsMade) outgoing packets since the last test. A few are normal for large UDP messages; many mean the MTU is set too high somewhere.")
        }
        if !split && !unknown { fine.append("no fragmentation") }
        if unknown { fine.append("fragmentation not measured") }

        var x: Insight
        if bad.isEmpty {
            x = Insight(id: "net-packets", tone: unknown ? .info : .good, symbol: "checkmark.seal",
                        title: unknown ? "Packets: " + fine.joined(separator: ", ") : "Packets healthy: " + fine.joined(separator: ", "),
                        detail: "Nothing lost, little resent, and full-size packets get through in one piece.")
        } else {
            x = Insight(id: "net-packets", tone: .warning, symbol: "exclamationmark.triangle",
                        title: "Packets not healthy: " + bad.joined(separator: ", "),
                        detail: split ? "Big transfers can stall and some sites hang half-loaded. The fix is the packet size below."
                                      : "Pages load slowly and calls stutter while packets are lost or resent.")
        }
        x.why = why.joined(separator: "\n\n")
        x.tables = tables
        if !bad.isEmpty {
            x.verdict = (false, bad.joined(separator: ", ").prefix(1).uppercased() + bad.joined(separator: ", ").dropFirst() + "." + (steps.first.map { " First: " + $0 } ?? ""))
        } else if unknown {
            x.verdict = (true, "Nothing wrong seen, but the packet size could not be measured: pings that test it get no answer on this network.")
        } else {
            var t = "Nothing lost, little resent, and full-size packets get through in one piece."
            if let pm = h.pathMTU, let i = h.interfaceMTU, pm < i {
                t = "Your line carries packets up to \(pm) bytes, \(i - pm) fewer than this Mac sends (\(i)): normal for PPPoE fibre and DSL."
                if let tr = h.mtuTrace {
                    if case .clamped(let m, _) = tr.clamp { t += " The router clamps MSS to \(m), so every connection's packets fit the line." }
                    if tr.hosts.contains(where: { $0.tooBigFrom != nil }) { t += " It also answers oversized packets with \"too big\", so anything that does not fit is resent smaller." }
                    if tr.splitGetsThrough == true { t += " Split packets get through." }
                }
            }
            x.verdict = (true, t + " Nothing to change.")
            x.steps = ["Nothing to change for packet size.",
                       "If big downloads or uploads still stall, or sites hang half-loaded, run Diagnose my network while it happens: it records what fails and where."]
        }
        if !bad.isEmpty { x.steps = steps }
        x.fixes = fixes
        return x
    }

    /// The packet size results as tables: one verdict per check, then every size the sweep tried.
    static func mtuTables(_ t: MTUTrace) -> [InsightTable] {
        let pm = t.pathMTU
        var rows: [[String]] = []
        for h in t.hosts {
            if let m = h.pathMTU {
                let note = m >= t.interfaceMTU ? "✓ Full size" : m >= PacketHealth.normalPathMTU ? "✓ Normal (PPPoE or tunnel)" : "✗ Small: packets split or lost"
                rows.append(["Biggest packet in one piece, to \(h.host)", "\(m) bytes (\(m - 28) data + 28 headers)", note])
            } else {
                rows.append(["Biggest packet in one piece, to \(h.host)", "No answer", "! Not measured"])
            }
        }
        rows.append(["This Mac's MTU", "\(t.interfaceMTU) bytes",
                     pm.map { $0 >= t.interfaceMTU ? "✓ Matches the line" : "✓ \(t.interfaceMTU - $0) more than the line: fine when MSS is clamped" } ?? "–"])
        if let told = t.hosts.first(where: { $0.tooBigFrom != nil }), let from = told.tooBigFrom {
            rows.append(["\"Too big\" reply (path MTU discovery)", "From \(from)\(told.tooBigMTU.map { ", MTU \($0)" } ?? "")", "✓ Works"])
        } else if let pm, pm < t.interfaceMTU {
            rows.append(["\"Too big\" reply (path MTU discovery)", "None came back", "! Oversized packets vanish silently"])
        }
        if let s = t.splitGetsThrough {
            rows.append(["1600-byte packet, split in two", s ? "Got through" : "Lost", s ? "✓ Fragments pass" : "✗ Fragments dropped"])
        }
        for m in t.mss {
            let fits = pm.map { m.mss + 40 <= $0 } ?? true
            rows.append(["TCP segment size (MSS) with \(m.host)", "\(m.mss) bytes (\(m.mss + 40)-byte packets)",
                         fits ? (pm.map { $0 < t.interfaceMTU } == true && m.mss + 40 == pm ? "✓ Clamped to fit" : "✓ Fits") : "✗ Too big for the line: not clamped"])
        }
        var out = [InsightTable(title: "Packet size checks", columns: ["Check", "Result", "Verdict"], rows: rows)]
        let sizes = Array(Set(t.hosts.flatMap { $0.trials.map(\.payload) })).sorted(by: >)
        if !sizes.isEmpty {
            let sweep = sizes.map { size -> [String] in
                ["\(size)", "\(size + 28)"] + t.hosts.map { h in
                    h.trials.first { $0.payload == size }.map { $0.ok ? "✓ Through" : "Too big, dropped" } ?? "–"
                }
            }
            out.append(InsightTable(title: "Sizes tried (ping -D -s data-bytes host)", columns: ["Data bytes", "Packet"] + t.hosts.map(\.host), rows: sweep))
        }
        return out
    }

    public static func insights(link: NetworkLink, health: LinkHealth?, problems: [ConnectionProblem],
                                apps: [AppRow], closeWait: [String: Int] = [:], at now: Date) -> [Insight] {
        var out: [Insight] = []
        if link.interface == nil {
            out.append(Insight(id: "net-offline", tone: .critical, symbol: "wifi.slash", title: "Not connected",
                               detail: "No Wi-Fi or Ethernet connection."))
            return out
        }
        if let w = link.wifi {
            if w.quality == .poor {
                var x = Insight(id: "net-wifi-weak", tone: .warning, symbol: "wifi.exclamationmark",
                                title: "Weak Wi-Fi: signal \(w.rssi) dBm, \(w.snr) dB above the noise",
                                detail: "Expect slow pages, dropped calls and retries.")
                x.why = "Signal under about -75 dBm, or less than 15 dB above the background noise, forces the link to slow down and resend. Walls, distance, microwaves and crowded channels all cost signal."
                x.steps = ["Move closer to the router, or into the same room.", "Use 5 GHz or 6 GHz if the router offers it.", "Wired Ethernet for calls and big transfers."]
                x.fixes = [.openSettings(.wifi)]
                out.append(x)
            }
            if let b = w.band, b < 3, w.quality < .excellent {
                out.append(Insight(id: "net-wifi-24", tone: .info, symbol: "antenna.radiowaves.left.and.right",
                                   title: "On 2.4 GHz Wi-Fi",
                                   detail: "Reaches further but is slower and more crowded than 5 GHz. If the router has a 5 GHz network, join it when nearby.",
                                   fixes: [.openSettings(.wifi)]))
            }
            if w.txRate > 0, w.txRate < 50 {
                out.append(Insight(id: "net-wifi-rate", tone: .info, symbol: "speedometer",
                                   title: "Wi-Fi link is slow: \(Int(w.txRate)) Mbit/s",
                                   detail: "The radio link itself caps real transfers at about \(max(1, Int(w.txRate * 0.6))) Mbit/s, whatever the internet plan."))
            }
        }
        if let h = health {
            let routerBad = (h.routerLoss ?? 0) >= 5 || (h.routerMs ?? 0) >= 50
            let netBad = (h.internetLoss ?? 0) >= 5 || (h.internetMs ?? 0) >= 150
            if h.internetLoss == 100 {
                out.append(Insight(id: "net-down", tone: .critical, symbol: "icloud.slash",
                                   title: "Internet is not reachable",
                                   detail: link.zeroTrust && (h.routerLoss ?? 100) < 100
                                    ? "Neither pings nor connections to 1.1.1.1, Google or Apple get through, yet the router answers. Check \(link.vpn ?? "the zero trust client") is connected and signed in."
                                    : h.routerLoss.map { $0 < 100 ? "The router answers, so the problem is beyond it: the internet line, the provider or the VPN." : "The router does not answer either: reconnect Wi-Fi or check the cable." } ?? "Pings and connections to 1.1.1.1, Google and Apple get no answer."))
            } else if routerBad {
                var x = Insight(id: "net-router", tone: .warning, symbol: "wifi.router",
                                title: "The link to the router is poor: \(Int(h.routerMs ?? 0)) ms, \(Int(h.routerLoss ?? 0))% loss",
                                detail: "The problem is in the room, not the internet: Wi-Fi signal, interference, or a busy router.")
                x.steps = ["Move closer to the router or use Ethernet.", "Restart Wi-Fi (Checkup, Quick fixes).", "Restart the router."]
                out.append(x)
            } else if netBad {
                var x = Insight(id: "net-internet", tone: .warning, symbol: "globe",
                                title: "The internet is slow beyond the router: \(Int(h.internetMs ?? 0)) ms, \(Int(h.internetLoss ?? 0))% loss",
                                detail: link.vpn.map { "The router link is fine. \($0) routes everything through its servers, which often adds this." }
                                    ?? "The router link is fine, so it is the line or the provider.")
                x.steps = link.vpn != nil ? ["Try with the VPN off, if allowed, to compare."] : ["Restart the router.", "If it persists, check with the provider."]
                out.append(x)
            }
            if h.icmpBlocked && h.internetLoss != 100 {
                var x = Insight(id: "net-ztn", tone: .info, symbol: "lock.shield",
                                title: link.zeroTrust ? "On a zero trust network (\(link.vpn ?? ""))" : "Pings are blocked on this network",
                                detail: "Pings (ICMP) get no answer, so the internet is measured with TCP handshakes to port 443 instead, like tcping. The connection itself is fine.")
                x.why = link.zeroTrust
                    ? "Zero trust clients carry only TCP and UDP to their own cloud and drop pings by design, so ping and traceroute show nothing past the Mac. The client filters traffic there, so it also stands in for the Mac's own firewall."
                    : "Some company and guest networks drop ICMP at the firewall. A TCP handshake times the same round trip a web page sees."
                out.append(x)
            }
            // Internet down: every packet is lost and every lookup fails. That is the outage
            // above, not two more problems, so they are not listed again.
            let down = h.internetLoss == 100
            if down {
            } else if let p = h.packets {
                out.append(packetInsight(link: link, health: h, packets: p))
            } else if h.fragments, let p = h.pathMTU, let i = h.interfaceMTU {
                var x = Insight(id: "net-mtu", tone: p < 1400 ? .warning : .info, symbol: "square.split.2x1",
                                title: "Packets over \(p) bytes get split up (this Mac sends up to \(i))",
                                detail: (link.vpn.map { "Usually the VPN: \($0) wraps each packet in its own, leaving less room. " } ?? "Usually a VPN or a PPPoE internet line. ")
                                    + "Large downloads and uploads can stall, and some sites hang half-loaded.")
                x.why = "Found by sending pings marked do-not-split at decreasing sizes: \(p) bytes is the largest that got through. When a full \(i)-byte packet does not fit, it is split in two or dropped; if the message saying so is blocked, connections freeze on big transfers while small requests work."
                x.steps = ["If transfers stall on this network, set the MTU to \(p) in System Settings, Network, Details, Hardware (Configure: Manually).",
                           "On a VPN, ask IT: the VPN normally handles this itself."]
                x.fixes = [.openSettings(.network)]
                out.append(x)
            }
            if !down, !h.dnsOK || (h.dnsMs ?? 0) >= 300 {
                out.append(Insight(id: "net-dns", tone: .warning, symbol: "text.magnifyingglass",
                                   title: h.dnsOK ? "Name lookups are slow: \(Int(h.dnsMs ?? 0)) ms" : "Name lookups are failing",
                                   detail: "Every new website waits for this first. Flushing the DNS cache (Checkup, Quick fixes) often helps; otherwise try DNS 1.1.1.1."))
                if let p = h.dnsProbe {
                    let e = p.explain(gateway: link.gateway, vpn: link.vpn, at: h.at)
                    out[out.count - 1].detail = e.detail
                    out[out.count - 1].why = e.why
                    out[out.count - 1].steps = e.steps
                    out[out.count - 1].fixes = [.openSettings(.network)]
                    out[out.count - 1].tables = p.tables(gateway: link.gateway, vpn: link.vpn)
                }
            }
        }
        // Secure connections that keep failing: the clearest sign of a broken app, a proxy or
        // certificate problem, or something blocked.
        // One insight per app, however many hosts it fails against.
        let tls = Dictionary(grouping: problems.filter { $0.kind == .shortTLS }, by: \.process)
            .map { (process: $0.key, list: $0.value, count: $0.value.reduce(0) { $0 + $1.count }) }
            .filter { $0.count >= 8 }
            .sorted { $0.count > $1.count }
        for g in tls.prefix(3) {
            let hosts = g.list.sorted { $0.count > $1.count }.map(\.host)
            let p = (process: g.process, count: g.count, pids: Array(Set(g.list.flatMap(\.pids))).sorted())
            let to = hosts.count == 1 ? hosts[0] : "\(hosts.count) hosts"
            var x = Insight(id: "net-tls-\(p.process)", tone: p.count >= 30 ? .warning : .info, symbol: "lock.trianglebadge.exclamationmark",
                            title: "\(p.process) keeps dropping secure connections to \(to)",
                            detail: "\(p.count) secure connections closed within seconds, having received almost nothing, in the last hour"
                                + (hosts.count > 1 ? ": \(hosts.prefix(4).joined(separator: ", "))\(hosts.count > 4 ? "…" : "")." : "."))
            x.why = "A TLS connection that closes before any real data arrives usually means the handshake failed: a certificate the app does not trust (often a corporate proxy or VPN inspecting traffic), a blocked address, a wrong clock, or a server refusing the app. Apps then retry in a loop, which wastes battery and can make the app hang."
            x.steps = ["Check the app works; if not, quit and reopen it.", "If a VPN or security proxy is on, it may be blocking this host: ask IT.", "Check the clock is right (Checkup, Sync clock)."]
            x.fixes = p.pids.isEmpty ? [] : [.quit(pids: p.pids, name: p.process)]
            out.append(x)
        }
        for p in problems.filter({ $0.kind == .noAnswer && $0.count >= 5 }).prefix(2) {
            out.append(Insight(id: "net-noanswer-\(p.process)-\(p.host)", tone: .info, symbol: "network.slash",
                               title: "\(p.process) cannot reach \(p.host):\(p.port)",
                               detail: "\(p.count) attempts got no answer in the last hour. A firewall, VPN or server that is down."))
        }
        for (name, n) in closeWait where n >= 20 {
            out.append(Insight(id: "net-closewait-\(name)", tone: .info, symbol: "rectangle.stack.badge.minus",
                               title: "\(name) is not closing \(n) finished connections",
                               detail: "The other side hung up but the app has not let go. A bug that slowly uses up resources; restarting the app clears it."))
        }
        // Who is moving data.
        // VPNs, zero trust clients and proxies carry everyone's traffic: leave them out, or they
        // always top these and hide the app that actually sends.
        let apps = apps.filter { !$0.carriesOthers }
        if let up = apps.filter({ $0.up >= 1_000_000 }).max(by: { $0.up < $1.up }) {
            var x = Insight(id: "net-uploading", tone: link.isHotspot ? .warning : .info, symbol: "arrow.up.circle.fill",
                            title: "\(up.name) is uploading \(IORow.netRate(up.up))",
                            detail: link.isHotspot ? "You are on a phone hotspot: this uses mobile data." : "Uploads slow everything else on the connection, calls first.")
            x.fixes = [.quit(pids: up.pids, name: up.name)]
            out.append(x)
        }
        if let big = apps.filter({ $0.hourOut >= 500 << 20 }).max(by: { $0.hourOut < $1.hourOut }) {
            var x = Insight(id: "net-bigsender", tone: .info, symbol: "arrow.up.doc.fill",
                            title: "\(big.name) sent \(gb(big.hourOut)) in the last hour",
                            detail: "Received \(gb(big.hourIn)). Backup, sync and cloud storage apps send a lot; anything else sending this much is worth knowing about.")
            x.fixes = [.quit(pids: big.pids, name: big.name)]
            out.append(x)
        }
        if let many = apps.filter({ $0.connections >= 300 }).max(by: { $0.connections < $1.connections }) {
            out.append(Insight(id: "net-manyconns", tone: .info, symbol: "point.3.connected.trianglepath.dotted",
                               title: "\(many.name) has \(many.connections) connections open",
                               detail: "Far more than an app normally needs: a leak or a runaway retry loop. Restarting the app clears it.",
                               fixes: [.quit(pids: many.pids, name: many.name)]))
        }
        return out
    }
}
