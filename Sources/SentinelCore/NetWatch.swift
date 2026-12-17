import Darwin
import Foundation

// MARK: Close watch (no admin)

/// "Something's wrong with my network": a minute of close watching, every connection read once a
/// second from nettop, which an ordinary user may run. Per connection it sees what a packet
/// capture would show IT, without root: connects that get no answer, a peer whose receive window
/// is full (zero window), resent and duplicate data, slow round trips, and connections that end
/// without a goodbye (most often a reset). Each one is tied to the app, address and port.
public enum NetWatch {
    /// The nettop columns the watch reads, in the order asked for.
    public static let columns = "state,bytes_in,bytes_out,rx_dupe,rx_ooo,re-tx,rtt_avg,tx_win"
    public static let nettopArgs = ["-L", "1", "-n", "-x", "-m", "tcp", "-J", columns]

    /// One TCP connection in one nettop reading.
    public struct Row: Equatable, Sendable {
        public let local: String
        public let localPort: Int
        public let remoteHost: String
        public let remotePort: Int
        /// As nettop spells it: "Established", "SynSent", "FinWait1"…
        public let state: String
        public let bytesIn: UInt64
        public let bytesOut: UInt64
        /// Data that came in twice (the other end resent it) and out of order (something before it was lost).
        public let dupeIn: UInt64
        public let outOfOrderIn: UInt64
        /// Data this Mac had to send again.
        public let resent: UInt64
        public let rttMS: Double?
        /// The other end's receive window: 0 means it can take no more.
        public let peerWindow: UInt64?
        public let pid: Int32
        public let process: String

        public var key: String { "\(local) \(remoteHost).\(remotePort) \(pid)" }
        public var endpoint: String { remoteHost.contains(":") ? "[\(remoteHost)]:\(remotePort)" : "\(remoteHost):\(remotePort)" }
    }

    /// `nettop -L 1 -n -x -m tcp -J <columns>`: process rows ("Teams.812") then their
    /// connections ("tcp4 10.0.0.2:51234<->1.2.3.4:443"). Listeners and loopback are left out.
    public static func parse(_ s: String) -> [Row] {
        var out: [Row] = []
        var cols: [String] = []
        var owner: (pid: Int32, name: String)?
        for line in s.split(separator: "\n") {
            var f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            if f.last == "" { f.removeLast() }
            if cols.isEmpty { if f.contains("state") { cols = f }; continue }
            if f.contains("state") && f.contains("bytes_in") { continue }   // a repeated header
            guard f.count >= cols.count, cols.count >= 2 else { continue }
            let n = cols.count - 1
            let values = Array(f.suffix(n))
            let ident = f.dropLast(n).joined(separator: ",")
            func col(_ name: String) -> String { cols.firstIndex(of: name).map { values[$0 - 1] } ?? "" }
            guard ident.hasPrefix("tcp4 ") || ident.hasPrefix("tcp6 ") else {
                owner = ident.lastIndex(of: ".").flatMap { d in Int32(ident[ident.index(after: d)...]).map { ($0, String(ident[..<d])) } }
                continue
            }
            guard let owner, let arrow = ident.range(of: "<->") else { continue }
            let sep: Character = ident.hasPrefix("tcp4") ? ":" : "."
            let local = String(ident[ident.index(ident.startIndex, offsetBy: 5)..<arrow.lowerBound])
            let remote = ident[arrow.upperBound...]
            guard let ri = remote.lastIndex(of: sep), let li = local.lastIndex(of: sep) else { continue }
            let host = String(remote[..<ri])
            let state = col("state")
            guard host != "*", state != "Listen", !NetParse.isLoopback(host) else { continue }
            let rtt = Double(col("rtt_avg").replacingOccurrences(of: " ms", with: "").trimmingCharacters(in: .whitespaces))
            out.append(Row(local: local, localPort: Int(local[local.index(after: li)...]) ?? 0,
                           remoteHost: host, remotePort: Int(remote[remote.index(after: ri)...]) ?? 0, state: state,
                           bytesIn: UInt64(col("bytes_in")) ?? 0, bytesOut: UInt64(col("bytes_out")) ?? 0,
                           dupeIn: UInt64(col("rx_dupe")) ?? 0, outOfOrderIn: UInt64(col("rx_ooo")) ?? 0,
                           resent: UInt64(col("re-tx")) ?? 0, rttMS: rtt, peerWindow: UInt64(col("tx_win")),
                           pid: owner.pid, process: owner.name))
        }
        return out
    }

    public enum Kind: String, CaseIterable, Sendable, Comparable {
        /// Worst first: the order findings are listed in.
        case noAnswer, reset, zeroWindow, resent, duplicates, slow

        public static func < (a: Kind, b: Kind) -> Bool {
            allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
        }

        /// What it is, in words for the user and for IT.
        public var title: String {
            switch self {
            case .noAnswer: "Connection attempts got no answer"
            case .reset: "Connections cut off (likely reset)"
            case .zeroWindow: "Server stopped accepting data (zero window)"
            case .resent: "Data had to be sent again (retransmits)"
            case .duplicates: "Data arrived twice or out of order"
            case .slow: "Very slow round trips"
            }
        }

        /// What it usually means, for whoever investigates.
        public var meaning: String {
            switch self {
            case .noAnswer: "SYN sent with no SYN-ACK back: a firewall or proxy dropping the connection, the server down, or a route that goes nowhere."
            case .reset: "The connection vanished while open, without the normal close: usually a TCP reset from the server, a firewall, proxy or security tool."
            case .zeroWindow: "The other end advertised a zero receive window: it, or a proxy in between, is not reading fast enough. The network itself is usually fine."
            case .resent: "Packets this Mac sent were lost on the way and sent again: loss on Wi-Fi, the link or further along the path."
            case .duplicates: "The other end resent data, or it arrived out of order: packets lost or reordered on the way in, or this Mac's acknowledgements lost on the way out."
            case .slow: "Round trips of 400 ms or more: congestion, a far-away server or a slow proxy or VPN in the way."
            }
        }
    }

    /// One connection's story over the watch.
    public struct Conn: Equatable, Sendable {
        public var first: Row
        public var last: Row
        public var firstAt: Date
        public var lastAt: Date
        public var seenOpen = false
        public var synSeconds = 0
        public var zeroWindowSeconds = 0
        public var worstRTT: Double?
        public var vanishedOpen = false
        public var vanishedConnecting = false

        public var resent: UInt64 { last.resent &- first.resent }
        public var sent: UInt64 { last.bytesOut &- first.bytesOut }
        public var received: UInt64 { last.bytesIn &- first.bytesIn }
        public var duplicates: UInt64 { (last.dupeIn &- first.dupeIn) &+ (last.outOfOrderIn &- first.outOfOrderIn) }
        /// A connection opened during the watch counts all its data; one already open, only what moved since.
        public func received(new: Bool) -> UInt64 { new ? last.bytesIn : received }
        public func sent(new: Bool) -> UInt64 { new ? last.bytesOut : sent }

        /// What went wrong with it, if anything.
        public var kinds: Set<Kind> {
            var k = Set<Kind>()
            if !seenOpen && (vanishedConnecting || synSeconds >= 3) { k.insert(.noAnswer) }
            if vanishedOpen { k.insert(.reset) }
            if zeroWindowSeconds > 0 { k.insert(.zeroWindow) }
            if resent >= 3000 && Double(resent) >= Double(max(sent, 1)) * 0.03 { k.insert(.resent) }
            if duplicates >= 3000 && Double(duplicates) >= Double(max(received, 1)) * 0.03 { k.insert(.duplicates) }
            if let r = worstRTT, r >= 400 { k.insert(.slow) }
            return k
        }
    }

    /// The live graphs, each with the connections behind it.
    public enum Metric: String, CaseIterable, Sendable, Identifiable {
        case open, new, shortLived, cutOff, noAnswer, bytesIn, bytesOut, resent, duplicates, zeroWindow, rtt, fragments
        public var id: String { rawValue }
    }

    /// The Mac's own IP fragment counters (`netstat -s -p ip`), running totals since it started.
    /// Not per connection: the system keeps them for every app together.
    public struct Fragments: Equatable, Sendable {
        /// Pieces of split packets that arrived.
        public var received: UInt64 = 0
        /// Pieces thrown away before the packet could be put back together.
        public var lost: UInt64 = 0
        /// Packets this Mac split to send.
        public var made: UInt64 = 0
        /// Packets marked do-not-split that were too big for the link: what breaks a VPN or tunnel
        /// whose packet size is wrong.
        public var tooBig: UInt64 = 0
        public init(received: UInt64 = 0, lost: UInt64 = 0, made: UInt64 = 0, tooBig: UInt64 = 0) {
            self.received = received; self.lost = lost; self.made = made; self.tooBig = tooBig
        }
        public var any: UInt64 { received &+ made &+ tooBig }

        public static func parse(_ s: String) -> Fragments {
            var f = Fragments()
            for line in s.split(separator: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                guard let n = UInt64(t.prefix { $0.isNumber }) else { continue }
                // netstat writes the singular for 0 or 1 ("0 output datagram fragmented").
                if t.hasSuffix("fragments received") || t.hasSuffix("fragment received") { f.received = n }
                else if t.contains("dropped (dup or out of space)") || t.contains("dropped after timeout") { f.lost &+= n }
                else if t.contains("output datagram") && t.hasSuffix("fragmented") { f.made = n }
                else if t.hasSuffix("can't be fragmented") { f.tooBig = n }
            }
            return f
        }

        /// What changed between two readings (counters only grow; a reset reads as nothing).
        public func since(_ a: Fragments) -> Fragments {
            Fragments(received: received &- min(received, a.received), lost: lost &- min(lost, a.lost),
                      made: made &- min(made, a.made), tooBig: tooBig &- min(tooBig, a.tooBig))
        }

        public static func + (a: Fragments, b: Fragments) -> Fragments {
            Fragments(received: a.received &+ b.received, lost: a.lost &+ b.lost, made: a.made &+ b.made, tooBig: a.tooBig &+ b.tooBig)
        }
    }

    static let openStates: Set<String> = ["Established", "SynReceived"]
    /// States a normal close passes through: a connection last seen in one of these closed itself.
    static let closingStates: Set<String> = ["FinWait1", "FinWait2", "TimeWait", "CloseWait", "LastAck", "Closing", "Closed"]

    /// One reading's figures, for the live graphs: what happened since the reading before.
    public struct Sample: Equatable, Sendable {
        public var at: Date
        public var seconds = 1
        /// Connections open (established) now, and the ones waiting on a connection attempt.
        public var open = 0
        public var connecting = 0
        public var new = 0
        public var closed = 0
        /// Opened and gone within 2 seconds, both seen during the watch.
        public var shortLived = 0
        public var cutOff = 0
        public var noAnswer = 0
        public var bytesIn: UInt64 = 0
        public var bytesOut: UInt64 = 0
        public var resent: UInt64 = 0
        public var duplicates: UInt64 = 0
        /// Open connections whose other end takes no more data right now.
        public var zeroWindow = 0
        /// The middle round trip of the open connections, ms.
        public var rttMS: Double?
        /// IP fragments since the reading before, for the whole Mac.
        public var fragments = Fragments()
        public init(at: Date) { self.at = at }
    }

    /// The watch itself: feed it a reading a second, then ask for the findings.
    public struct Watch: Sendable {
        public private(set) var samples: [Sample] = []
        public private(set) var conns: [String: Conn] = [:]
        public private(set) var readings = 0
        public private(set) var started: Date?
        public private(set) var ended: Date?
        /// Every app's connections by local port, for naming packets in a capture that lacks the app.
        public private(set) var portOwner: [Int: (pid: Int32, process: String)] = [:]
        private var lastFragments: Fragments?

        public init() {}

        /// `interval`: seconds since the previous reading (longer watches read less often).
        /// `fragments`: the Mac's IP fragment counters at this reading, when read.
        public mutating func add(_ rows: [Row], at now: Date, interval: Int = 1, fragments: Fragments? = nil) {
            let firstReading = started == nil
            if started == nil { started = now }
            ended = now
            readings += 1
            var sample = Sample(at: now)
            sample.seconds = interval
            if let f = fragments {
                if let a = lastFragments { sample.fragments = f.since(a) }
                lastFragments = f
            }
            var rtts: [Double] = []
            var seen = Set<String>()
            for r in rows {
                seen.insert(r.key)
                portOwner[r.localPort] = (r.pid, r.process)
                if let old = conns[r.key], old.last.state != "Gone" {
                    sample.bytesIn &+= r.bytesIn &- min(r.bytesIn, old.last.bytesIn)
                    sample.bytesOut &+= r.bytesOut &- min(r.bytesOut, old.last.bytesOut)
                    sample.resent &+= r.resent &- min(r.resent, old.last.resent)
                    sample.duplicates &+= (r.dupeIn &+ r.outOfOrderIn) &- min(r.dupeIn &+ r.outOfOrderIn, old.last.dupeIn &+ old.last.outOfOrderIn)
                } else if !firstReading {
                    sample.new += 1
                    sample.bytesIn &+= r.bytesIn; sample.bytesOut &+= r.bytesOut
                    sample.resent &+= r.resent; sample.duplicates &+= r.dupeIn &+ r.outOfOrderIn
                }
                if NetWatch.openStates.contains(r.state) { sample.open += 1 }
                if r.state == "SynSent" { sample.connecting += 1 }
                if r.state == "Established", r.peerWindow == 0 { sample.zeroWindow += 1 }
                if r.state == "Established", let t = r.rttMS { rtts.append(t) }
                var c = conns[r.key] ?? Conn(first: r, last: r, firstAt: now, lastAt: now)
                c.last = r
                c.lastAt = now
                if NetWatch.openStates.contains(r.state) { c.seenOpen = true }
                if r.state == "SynSent" { c.synSeconds += interval }
                if r.state == "Established", r.peerWindow == 0 { c.zeroWindowSeconds += interval }
                if let t = r.rttMS, r.state == "Established" { c.worstRTT = max(c.worstRTT ?? 0, t) }
                c.vanishedOpen = false
                c.vanishedConnecting = false
                conns[r.key] = c
            }
            // Gone since the last reading: how it was last seen says how it ended.
            for (k, c) in conns where !seen.contains(k) && c.last.state != "Gone" {
                var c = c
                if NetWatch.openStates.contains(c.last.state) { c.vanishedOpen = true; sample.cutOff += 1 }
                else if c.last.state == "SynSent" { c.vanishedConnecting = true; sample.noAnswer += 1 }
                else { sample.closed += 1 }
                if let s0 = started, c.firstAt > s0, c.lastAt.timeIntervalSince(c.firstAt) <= 2 { sample.shortLived += 1 }
                c.last = Row(local: c.last.local, localPort: c.last.localPort, remoteHost: c.last.remoteHost, remotePort: c.last.remotePort,
                             state: "Gone", bytesIn: c.last.bytesIn, bytesOut: c.last.bytesOut, dupeIn: c.last.dupeIn,
                             outOfOrderIn: c.last.outOfOrderIn, resent: c.last.resent, rttMS: c.last.rttMS,
                             peerWindow: c.last.peerWindow, pid: c.last.pid, process: c.last.process)
                conns[k] = c
            }
            if !rtts.isEmpty { rtts.sort(); sample.rttMS = rtts[rtts.count / 2] }
            samples.append(sample)
        }

        /// The connections behind one graph, the ones that count most first.
        public func details(_ m: Metric) -> [Conn] {
            let all = Array(conns.values)
            let isNew: (Conn) -> Bool = { c in started.map { c.firstAt > $0 } ?? false }
            let gone: (Conn) -> Bool = { $0.last.state == "Gone" }
            switch m {
            case .open: return all.filter { NetWatch.openStates.contains($0.last.state) }.sorted { $0.sent &+ $0.received > $1.sent &+ $1.received }
            case .new: return all.filter(isNew).sorted { $0.firstAt > $1.firstAt }
            case .shortLived: return all.filter { isNew($0) && gone($0) && $0.lastAt.timeIntervalSince($0.firstAt) <= 2 }.sorted { $0.lastAt > $1.lastAt }
            case .cutOff: return all.filter(\.vanishedOpen).sorted { $0.lastAt > $1.lastAt }
            case .noAnswer: return all.filter { !$0.seenOpen && ($0.vanishedConnecting || $0.last.state == "SynSent") }.sorted { $0.synSeconds > $1.synSeconds }
            case .bytesIn: return all.filter { $0.received > 0 || (isNew($0) && $0.last.bytesIn > 0) }.sorted { $0.received(new: isNew($0)) > $1.received(new: isNew($1)) }
            case .bytesOut: return all.filter { $0.sent > 0 || (isNew($0) && $0.last.bytesOut > 0) }.sorted { $0.sent(new: isNew($0)) > $1.sent(new: isNew($1)) }
            case .resent: return all.filter { $0.resent > 0 }.sorted { $0.resent > $1.resent }
            case .duplicates: return all.filter { $0.duplicates > 0 }.sorted { $0.duplicates > $1.duplicates }
            case .zeroWindow: return all.filter { $0.zeroWindowSeconds > 0 }.sorted { $0.zeroWindowSeconds > $1.zeroWindowSeconds }
            case .rtt: return all.filter { $0.worstRTT != nil }.sorted { ($0.worstRTT ?? 0) > ($1.worstRTT ?? 0) }
            case .fragments: return []   // counted for the whole Mac, not per connection
            }
        }

        /// Totals over the watch, for the figures beside the graphs.
        public var totals: Sample {
            var t = Sample(at: ended ?? Date())
            for x in samples {
                t.new += x.new; t.closed += x.closed; t.shortLived += x.shortLived; t.cutOff += x.cutOff; t.noAnswer += x.noAnswer
                t.bytesIn &+= x.bytesIn; t.bytesOut &+= x.bytesOut; t.resent &+= x.resent; t.duplicates &+= x.duplicates
                t.zeroWindow = max(t.zeroWindow, x.zeroWindow)
                t.fragments = t.fragments + x.fragments
            }
            t.open = samples.last?.open ?? 0
            t.connecting = samples.last?.connecting ?? 0
            let r = samples.compactMap(\.rttMS).sorted()
            t.rttMS = r.isEmpty ? nil : r[r.count / 2]
            return t
        }

        /// Connections with trouble, grouped by app and remote address and port, worst first.
        public var troubles: [Trouble] {
            var groups: [String: Trouble] = [:]
            for c in conns.values {
                let kinds = c.kinds
                guard !kinds.isEmpty else { continue }
                let k = "\(c.first.pid) \(c.first.endpoint)"
                var t = groups[k] ?? Trouble(process: c.first.process, pid: c.first.pid, host: c.first.remoteHost, port: c.first.remotePort)
                t.connections += 1
                for kind in kinds { t.counts[kind, default: 0] += 1 }
                t.resent += c.resent
                t.sent += c.sent
                t.duplicates += c.duplicates
                t.zeroWindowSeconds += c.zeroWindowSeconds
                if let r = c.worstRTT { t.worstRTT = max(t.worstRTT ?? 0, r) }
                t.localPorts.append(c.first.localPort)
                t.received += c.received
                t.longestSeconds = max(t.longestSeconds, Int(c.lastAt.timeIntervalSince(c.firstAt).rounded()))
                t.from = min(t.from ?? c.firstAt, c.firstAt)
                t.to = max(t.to ?? c.lastAt, c.lastAt)
                groups[k] = t
            }
            return groups.values.sorted { ($0.worst, -$0.score, $0.process) < ($1.worst, -$1.score, $1.process) }
        }

        public var appCount: Int { Set(conns.values.map(\.first.pid)).count }
    }

    /// Trouble between one app and one remote address and port.
    public struct Trouble: Equatable, Sendable, Identifiable {
        public let process: String
        public let pid: Int32
        public let host: String
        public let port: Int
        public var connections = 0
        public var counts: [Kind: Int] = [:]
        public var resent: UInt64 = 0
        public var sent: UInt64 = 0
        public var duplicates: UInt64 = 0
        public var zeroWindowSeconds = 0
        public var worstRTT: Double?
        public var localPorts: [Int] = []
        /// Bytes received over the troubled connections while watched, and the longest one was seen.
        public var received: UInt64 = 0
        public var longestSeconds = 0
        /// When the connections in trouble were first and last seen: in a long watch, when it happened.
        public var from: Date?
        public var to: Date?

        public init(process: String, pid: Int32, host: String, port: Int) {
            self.process = process; self.pid = pid; self.host = host; self.port = port
        }

        public var id: String { "\(pid) \(host) \(port)" }
        public var worst: Kind { counts.keys.min() ?? .slow }
        var score: Int { counts.values.reduce(0, +) }
        public var endpoint: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

        /// One line per kind, with the numbers behind it.
        public var lines: [String] {
            counts.keys.sorted().map { k in
                let n = counts[k] ?? 0
                let of = n == connections ? (n == 1 ? "1 connection" : "all \(n) connections") : "\(n) of \(connections) connections"
                switch k {
                case .noAnswer: return "\(k.title): \(of)"
                case .reset: return "\(k.title): \(of)"
                case .zeroWindow: return "\(k.title): \(of), \(zeroWindowSeconds) s in all"
                case .resent: return "\(k.title): \(NetWatch.bytes(resent)) resent of \(NetWatch.bytes(sent)) sent (\(NetWatch.percent(resent, sent)))"
                case .duplicates: return "\(k.title): \(NetWatch.bytes(duplicates))"
                case .slow: return "\(k.title): up to \(Int(worstRTT ?? 0)) ms"
                }
            }
        }
    }

    /// What a well-known port is for, to say what the app was doing.
    public static func service(port: Int) -> String? {
        switch port {
        case 443: "HTTPS"
        case 80, 8080: "HTTP"
        case 53: "DNS"
        case 853: "DNS over TLS"
        case 22: "SSH"
        case 445: "file sharing (SMB)"
        case 548: "file sharing (AFP)"
        case 993, 143: "mail (IMAP)"
        case 587, 465, 25: "mail (SMTP)"
        case 5223: "Apple push notifications"
        case 3478...3481: "calls (Teams / STUN)"
        case 8801, 8802: "Zoom"
        case 1433: "SQL Server"
        case 3389: "Remote Desktop"
        case 5228: "Google push"
        case 8443: "HTTPS (alternate)"
        default: nil
        }
    }

    /// The program's full name (nettop cuts it to 15 characters) and the app it belongs to, from
    /// its pid while it still runs: ("Company Portal", "UPMServiceController").
    public static func identify(pid: Int32, process: String) -> (app: String?, program: String) {
        guard let path = ProcessSampler.executablePath(of: pid) else { return (nil, process) }
        let program = (path as NSString).lastPathComponent
        let key = AppIdentity.groupKey(of: path)
        let app = AppIdentity.bundlePath(of: key) != nil ? AppIdentity.appName(of: key) : nil
        return (app == program ? nil : app, program)
    }

    /// "Open 12 s · 3.2 KB in, 1.1 KB out", for the one line under a trouble.
    public static func detail(_ t: Trouble) -> String {
        var parts: [String] = []
        if t.longestSeconds > 0 { parts.append("seen open \(t.longestSeconds) s") }
        parts.append("\(bytes(t.received)) in, \(bytes(t.sent)) out while watched")
        if t.localPorts.count > 1 { parts.append("\(t.localPorts.count) connections") }
        return parts.joined(separator: " · ")
    }

    static func bytes(_ b: UInt64) -> String { ReportDocument.bytes(b) }
    static func percent(_ a: UInt64, _ b: UInt64) -> String {
        b == 0 ? "all" : String(format: "%.1f%%", Double(a) / Double(b) * 100)
    }
}

// MARK: Packet capture (admin helper)

/// The admin helper's capture: only the packets that mark trouble, headers only, for a minute.
public enum NetCapture {
    /// The XPC service of the helper daemon (Contents/Library/LaunchDaemons).
    public static let machService = "consulting.cloudscale.systemsentinel.capture"
    public static let daemonPlist = "consulting.cloudscale.systemsentinel.capture.plist"
    /// How long a check may run: a minute by default, up to half an hour for trouble that comes and goes.
    public static let durations = [60, 120, 300, 600, 900, 1800]
    public static let seconds = 60
    /// Bytes kept of each packet: every header, a DNS answer's names, and no more than a few
    /// dozen bytes of anything else (encrypted, in practice).
    public static let snaplen = 192
    /// The capture stops early at this size.
    public static let maxBytes = 32_000_000

    /// A requested length, held to the ones on offer: the helper never runs longer than half an hour.
    public static func allowed(_ seconds: Int) -> Int {
        durations.min { abs($0 - seconds) < abs($1 - seconds) } ?? 60
    }
    /// How often the watch reads nettop: every second for a short check, every 2 s for long ones.
    public static func interval(for seconds: Int) -> Int { seconds > 300 ? 2 : 1 }

    /// Fixed, never taken from the caller: resets, connection attempts (SYN and SYN-ACK, so an
    /// unanswered one shows), zero windows, ICMP unreachable / too big / time exceeded, and DNS.
    public static let filter = [
        "(tcp and (tcp[tcpflags] & (tcp-rst|tcp-syn) != 0 or (tcp[14:2] = 0 and tcp[tcpflags] & tcp-fin = 0)))",
        "(ip6 and ip6[6] = 6 and (ip6[53] & 0x06 != 0 or (ip6[54:2] = 0 and ip6[53] & 0x01 = 0)))",
        "(icmp and (icmp[icmptype] = icmp-unreach or icmp[icmptype] = icmp-timxceed))",
        "(icmp6 and ip6[40] < 4)",
        "port 53",
    ].joined(separator: " or ")

    /// tcpdump's arguments: every interface through pktap, so each packet carries its app.
    public static func tcpdumpArgs(to file: String) -> [String] {
        ["-i", "pktap,all", "-P", "-n", "-Z", "root", "-s", String(snaplen), "-w", file, filter]
    }

    /// This Mac's own addresses, to tell sent packets from received ones.
    public static func localAddresses() -> Set<String> {
        var out = Set<String>()
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return out }
        defer { freeifaddrs(list) }
        var p = list
        while let i = p {
            if let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) || a.pointee.sa_family == UInt8(AF_INET6) {
                var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(a, socklen_t(a.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                    out.insert(String(cString: buf).split(separator: "%").first.map(String.init) ?? "")
                }
            }
            p = i.pointee.ifa_next
        }
        return out
    }

    /// How a saved capture is read back as text, with each packet's app: no root needed.
    public static func readArgs(_ file: String) -> [String] { ["-r", file, "-n", "-tt", "-k", "INPD"] }

    public struct Packet: Equatable, Sendable {
        public enum Kind: String, Sendable {
            case syn, synAck, reset, zeroWindow, icmp, dnsQuery, dnsAnswer, dnsFailure, other
        }
        public let time: Double
        public let kind: Kind
        public let src: String
        public let srcPort: Int?
        public let dst: String
        public let dstPort: Int?
        public let process: String?
        public let pid: Int32?
        public let outbound: Bool?
        /// The ICMP message, the DNS name and failure, or the addresses a name gave.
        public let detail: String
        public let addresses: [String]
    }

    static let proc = try! NSRegularExpression(pattern: #"(?:^|[ ,(])proc ([^,)]+?):(\d+)"#)
    static let hostPort = try! NSRegularExpression(pattern: #"^(?:IP6?) (\S+) > (\S+?):? "#)

    /// One line of `tcpdump -r … -n -tt -k INPD`:
    /// "1797413248.03 (en0, proc Teams:812, svc BE, out) IP 10.0.0.2.5123 > 1.2.3.4.443: Flags [R.], …"
    public static func parse(_ line: String) -> Packet? {
        guard let sp = line.firstIndex(of: " "), let t = Double(line[..<sp]) else { return nil }
        var rest = Substring(line[line.index(after: sp)...])
        var process: String?, pid: Int32?, outbound: Bool?
        if rest.hasPrefix("("), let close = rest.firstIndex(of: ")") {
            let meta = String(rest[rest.index(after: rest.startIndex)..<close])
            let ns = meta as NSString
            if let m = proc.firstMatch(in: meta, range: NSRange(location: 0, length: ns.length)) {
                process = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                pid = Int32(ns.substring(with: m.range(at: 2)))
            }
            let parts = meta.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.contains("out") { outbound = true } else if parts.contains("in") { outbound = false }
            rest = rest[rest.index(after: close)...].drop { $0 == " " }
        }
        let body = String(rest)
        let ns = body as NSString
        guard let m = hostPort.firstMatch(in: body, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let (src, sport) = split(ns.substring(with: m.range(at: 1)))
        let (dst, dport) = split(ns.substring(with: m.range(at: 2)))
        func packet(_ k: Packet.Kind, _ d: String = "", _ a: [String] = []) -> Packet {
            Packet(time: t, kind: k, src: src, srcPort: sport, dst: dst, dstPort: dport, process: process, pid: pid,
                   outbound: outbound, detail: d, addresses: a)
        }
        if body.contains(": ICMP") {
            let msg = body.components(separatedBy: ": ICMP").last.map { "ICMP" + $0 } ?? "ICMP"
            return packet(.icmp, String(msg.prefix(160)).trimmingCharacters(in: .whitespaces))
        }
        if let f = body.range(of: "Flags [") {
            let flags = body[f.upperBound...].prefix { $0 != "]" }
            if flags.contains("R") { return packet(.reset) }
            if flags.contains("S") { return packet(flags.contains(".") ? .synAck : .syn) }
            if body.contains(", win 0,") || body.hasSuffix(", win 0") { return packet(.zeroWindow) }
            return packet(.other)
        }
        if sport == 53 || dport == 53 { return dns(body, packet) }
        return packet(.other)
    }

    /// A DNS line: a question ("12345+ A? teams.microsoft.com. (37)") or an answer
    /// ("12345 NXDomain 0/1/0 (98)", "12345 3/0/0 CNAME x., A 1.2.3.4, A 1.2.3.5 (120)").
    static func dns(_ body: String, _ packet: (Packet.Kind, String, [String]) -> Packet) -> Packet {
        guard let colon = body.range(of: ": ") else { return packet(.other, "", []) }
        let msg = String(body[colon.upperBound...])
        let words = msg.split(separator: " ").map(String.init)
        if let q = words.firstIndex(where: { $0.hasSuffix("?") }), q + 1 < words.count {
            return packet(.dnsQuery, words[q + 1].trimmingCharacters(in: CharacterSet(charactersIn: ".")), [])
        }
        for bad in ["NXDomain", "ServFail", "Refused", "FormErr", "NotImp"] where words.contains(where: { $0.hasPrefix(bad) }) {
            return packet(.dnsFailure, bad, [])
        }
        var addrs: [String] = []
        for (i, w) in words.enumerated() where (w == "A" || w == "AAAA") && i + 1 < words.count {
            let a = words[i + 1].trimmingCharacters(in: CharacterSet(charactersIn: ",()"))
            if DNSMap.isIP(a) { addrs.append(a) }
        }
        return packet(.dnsAnswer, "", addrs)
    }

    /// "10.0.0.2.51234" → ("10.0.0.2", 51234); IPv6 "fe80::1.51234" likewise; ICMP has no port.
    static func split(_ s: String) -> (String, Int?) {
        guard let d = s.lastIndex(of: "."), let p = Int(s[s.index(after: d)...]) else { return (s, nil) }
        let host = String(s[..<d])
        // An IPv4 address on its own ("1.2.3.4") also ends in ".digits": only split when what is left is still an address.
        return DNSMap.isIP(host) ? (host, p) : (s, nil)
    }

    /// What the capture found, by app and remote address and port.
    public struct Summary: Equatable, Sendable {
        public struct Flow: Equatable, Sendable, Identifiable {
            public let process: String
            public let pid: Int32?
            public let host: String
            public let port: Int
            public var resetsIn = 0
            public var resetsOut = 0
            public var synsUnanswered = 0
            public var synRetries = 0
            public var zeroWindowIn = 0
            public var zeroWindowOut = 0
            public var icmp: [String] = []
            public var id: String { "\(pid ?? 0) \(host) \(port)" }
            public var endpoint: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }
            public var lines: [String] {
                var l: [String] = []
                if synsUnanswered > 0 { l.append("\(synsUnanswered) connection attempt\(synsUnanswered == 1 ? "" : "s") never answered (SYN, no SYN-ACK)") }
                if synRetries > 0 { l.append("\(synRetries) SYN retransmit\(synRetries == 1 ? "" : "s")") }
                if resetsIn > 0 { l.append("\(resetsIn) reset\(resetsIn == 1 ? "" : "s") received (RST from the far side or something in between)") }
                if resetsOut > 0 { l.append("\(resetsOut) reset\(resetsOut == 1 ? "" : "s") sent by this Mac") }
                if zeroWindowIn > 0 { l.append("\(zeroWindowIn) zero window\(zeroWindowIn == 1 ? "" : "s") from the far side (it stopped taking data)") }
                if zeroWindowOut > 0 { l.append("\(zeroWindowOut) zero window\(zeroWindowOut == 1 ? "" : "s") from this Mac (the app stopped reading)") }
                for i in Set(icmp).sorted() { l.append(i) }
                return l
            }
            var score: Int { synsUnanswered * 3 + resetsIn * 2 + zeroWindowIn + zeroWindowOut + resetsOut + icmp.count * 2 }
        }
        public var flows: [Flow] = []
        public var dnsFailures: [(name: String, rcode: String, process: String?)] = []
        public var names: [String: String] = [:]
        public var packets = 0
        public var seconds: Double = 0

        public static func == (a: Summary, b: Summary) -> Bool {
            a.flows == b.flows && a.names == b.names && a.packets == b.packets
                && a.dnsFailures.map { "\($0.name) \($0.rcode)" } == b.dnsFailures.map { "\($0.name) \($0.rcode)" }
        }
    }

    /// Reads the decoded capture: pairs SYNs with their answers and DNS questions with theirs.
    /// `owners` names the app by local port when a packet came without one.
    public static func summarize(_ text: String, localAddresses: Set<String>, owners: [Int: (pid: Int32, process: String)] = [:]) -> Summary {
        let packets = text.split(separator: "\n").compactMap { parse(String($0)) }
        var s = Summary()
        s.packets = packets.count
        if let a = packets.first?.time, let b = packets.last?.time { s.seconds = b - a }
        var flows: [String: Summary.Flow] = [:]
        // A connection attempt by its local end: SYNs sent and whether any SYN-ACK came back.
        var attempts: [String: (syns: Int, answered: Bool, flowKey: String)] = [:]
        var questions: [String: (name: String, process: String?)] = [:]

        func isLocal(_ p: Packet) -> Bool { p.outbound ?? localAddresses.contains(p.src) }
        func flowKey(_ p: Packet) -> (key: String, flow: Summary.Flow)? {
            let out = isLocal(p)
            let host = out ? p.dst : p.src
            guard let port = out ? p.dstPort : p.srcPort else { return nil }
            let lport = out ? p.srcPort : p.dstPort
            let owner = lport.flatMap { owners[$0] }
            let name = p.process ?? owner?.process ?? "unknown app"
            let pid = p.pid ?? owner?.pid
            let k = "\(pid ?? 0) \(host) \(port)"
            return (k, flows[k] ?? Summary.Flow(process: name, pid: pid, host: host, port: port))
        }

        for p in packets {
            switch p.kind {
            case .syn, .synAck, .reset, .zeroWindow:
                guard var (k, f) = flowKey(p) else { continue }
                let out = isLocal(p)
                let conn = out ? "\(p.src).\(p.srcPort ?? 0)>\(p.dst).\(p.dstPort ?? 0)" : "\(p.dst).\(p.dstPort ?? 0)>\(p.src).\(p.srcPort ?? 0)"
                switch p.kind {
                case .syn where out:
                    var a = attempts[conn] ?? (0, false, k)
                    a.syns += 1
                    attempts[conn] = a
                case .synAck where !out:
                    attempts[conn]?.answered = true
                case .reset: if out { f.resetsOut += 1 } else { f.resetsIn += 1 }
                case .zeroWindow: if out { f.zeroWindowOut += 1 } else { f.zeroWindowIn += 1 }
                default: break
                }
                flows[k] = f
            case .icmp:
                // An ICMP error is about a packet this Mac sent: the original's destination is in the message.
                let about = p.detail.split(separator: " ").map(String.init).first { DNSMap.isIP($0.trimmingCharacters(in: CharacterSet(charactersIn: ",:"))) && !localAddresses.contains($0) }
                let host = about?.trimmingCharacters(in: CharacterSet(charactersIn: ",:")) ?? p.src
                let k = "0 \(host) 0"
                var f = flows[k] ?? Summary.Flow(process: "", pid: nil, host: host, port: 0)
                f.icmp.append("\(p.detail) (from \(p.src))")
                flows[k] = f
            case .dnsQuery:
                if let port = isLocal(p) ? p.srcPort : p.dstPort {
                    let owner = owners[port]
                    questions["\(port)"] = (p.detail, p.process ?? owner?.process)
                }
            case .dnsAnswer, .dnsFailure:
                guard let port = isLocal(p) ? p.srcPort : p.dstPort, let q = questions[String(port)] else { continue }
                if p.kind == .dnsFailure {
                    if !s.dnsFailures.contains(where: { $0.name == q.name && $0.rcode == p.detail }) {
                        s.dnsFailures.append((q.name, p.detail, q.process))
                    }
                } else {
                    for a in p.addresses where s.names[a] == nil { s.names[a] = q.name }
                }
            case .other: break
            }
        }
        for (_, a) in attempts where !a.answered {
            flows[a.flowKey]?.synsUnanswered += 1
            flows[a.flowKey]?.synRetries += max(0, a.syns - 1)
        }
        for (_, a) in attempts where a.answered && a.syns > 1 { flows[a.flowKey]?.synRetries += a.syns - 1 }
        s.flows = flows.values.filter { !$0.lines.isEmpty }.sorted { ($0.score, $0.host) > ($1.score, $1.host) }
        return s
    }
}

/// The helper daemon's calls. Only the duration is chosen, from a fixed list: the filter, packet
/// length and size cap are fixed in the daemon, so a caller can never ask for a wider capture.
@objc public protocol CaptureService {
    /// Captures for `seconds` (held to `NetCapture.durations`) and replies with the pcapng
    /// file's bytes, or why not. The length is the only thing a caller chooses.
    func capture(seconds: Int, withReply reply: @escaping (Data?, String?) -> Void)
    /// Ends a running capture early; it replies with what it has.
    func stop()
}

// MARK: Report for IT

public enum NetFaultReport {
    /// The report the user hands to IT: plain text, everything needed to start looking.
    public static func text(watch w: NetWatch.Watch, link: NetworkLink, macName: String, osVersion: String,
                            names: [String: String], owners: [String: NetOwner], routes: [String],
                            capture: NetCapture.Summary?, captureFile: String?, captureNote: String?,
                            programs: [Int32: (app: String?, program: String)] = [:]) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm:ss"
        func host(_ h: String) -> String {
            var s = h
            if let n = names[h] ?? capture?.names[h], !n.isEmpty, n != h { s = "\(n) (\(h))" }
            if let o = owners[h] { s += ", " + o.label }
            return s
        }
        var s = "SYSTEM SENTINEL NETWORK FAULT REPORT\n\n"
        s += "Mac: \(macName), macOS \(osVersion)\n"
        if let a = w.started, let b = w.ended {
            s += "When: \(f.string(from: a)) to \(f.string(from: b)) (\(Int(b.timeIntervalSince(a).rounded())) s, \(w.readings) readings)\n"
        }
        s += "Network: \(link.label)"
        if let i = link.interface { s += ", interface \(i)" }
        if let a = link.address { s += ", address \(a)" }
        if let g = link.gateway { s += ", router \(g)" }
        s += "\n"
        if let wifi = link.wifi {
            s += "Wi-Fi: signal \(wifi.rssi) dBm, noise \(wifi.noise) dBm" + (wifi.channel.map { ", channel \($0)" } ?? "") + ", rate \(Int(wifi.txRate)) Mb/s\n"
        }
        if !link.dns.isEmpty { s += "DNS servers: \(link.dns.joined(separator: ", "))\n" }
        s += "Watched: \(w.conns.count) TCP connections from \(w.appCount) apps\n"
        let tt = w.totals
        s += "Totals: \(tt.new) new, \(tt.shortLived) short-lived (under 2 s), \(tt.cutOff) cut off, \(tt.noAnswer) attempts with no answer, "
        s += "\(NetWatch.bytes(tt.bytesIn)) in, \(NetWatch.bytes(tt.bytesOut)) out, \(NetWatch.bytes(tt.resent)) resent (\(NetWatch.percent(tt.resent, tt.bytesOut))), "
        s += "\(NetWatch.bytes(tt.duplicates)) duplicate or out of order, up to \(tt.zeroWindow) zero windows at once"
        s += tt.rttMS.map { ", middle round trip \(Int($0)) ms" } ?? ""
        s += "\n"
        let fr = tt.fragments
        s += "Fragmentation (whole Mac): \(fr.received) fragments received, \(fr.lost) lost before reassembly, \(fr.made) packets split to send, \(fr.tooBig) too big to send unsplit"
        s += fr.lost > 0 || fr.tooBig > 0 ? ". Lost pieces or too-big packets point to a packet size (MTU) problem, often a VPN or tunnel.\n\n" : "\n\n"

        let troubles = w.troubles
        s += "CONNECTION PROBLEMS (from the system's per-connection counters, no packet capture)\n"
        if troubles.isEmpty { s += "- None seen in this minute.\n" }
        for (i, t) in troubles.enumerated() {
            let who = programs[t.pid].map { p in p.app.map { "\($0) (\(p.program), pid \(t.pid))" } ?? "\(p.program) (pid \(t.pid))" } ?? "\(t.process) (pid \(t.pid))"
            s += "\(i + 1). \(who) -> \(host(t.host)) port \(t.port)\(NetWatch.service(port: t.port).map { " (\($0))" } ?? "")\n"
            for l in t.lines { s += "   - \(l)\n" }
            s += "   - \(NetWatch.detail(t))\n"
            if let a = t.from, let b = t.to { s += "   Seen: \(clock.string(from: a)) to \(clock.string(from: b))\n" }
            s += "   Local ports: \(t.localPorts.sorted().prefix(12).map(String.init).joined(separator: ", "))\n"
        }
        let kinds = Set(troubles.flatMap { $0.counts.keys }).sorted()
        if !kinds.isEmpty {
            s += "\nWHAT THESE MEAN\n"
            for k in kinds { s += "- \(k.title): \(k.meaning)\n" }
        }
        let known = NetGlossary.programs(in: troubles.map(\.process))
        if !known.isEmpty {
            s += "\nPROGRAMS IN THIS REPORT\n"
            for p in known { s += "- \(p.name): \(p.meaning)\n" }
        }

        if let c = capture {
            s += "\nPACKET CAPTURE (headers only: resets, connection attempts, zero windows, ICMP errors, DNS)\n"
            if let file = captureFile { s += "File: \(file) (pcapng, opens in Wireshark; each packet is tagged with its app)\n" }
            s += "\(c.packets) packets kept over \(Int(c.seconds)) s\n"
            if c.flows.isEmpty && c.dnsFailures.isEmpty { s += "- Nothing wrong in the capture.\n" }
            for (i, fl) in c.flows.prefix(25).enumerated() {
                let who = fl.process.isEmpty ? "" : "\(fl.process)\(fl.pid.map { " (pid \($0))" } ?? "") -> "
                s += "\(i + 1). \(who)\(host(fl.host))\(fl.port == 0 ? "" : " port \(fl.port)")\n"
                for l in fl.lines { s += "   - \(l)\n" }
            }
            if !c.dnsFailures.isEmpty {
                s += "DNS lookups that failed:\n"
                for d in c.dnsFailures.prefix(30) { s += "   - \(d.name): \(d.rcode)\(d.process.map { " (asked by \($0))" } ?? "")\n" }
            }
        } else if let note = captureNote {
            s += "\nPACKET CAPTURE\n- \(note)\n"
        }

        if !routes.isEmpty {
            s += "\nROUTES TO THE WORST ADDRESSES\n"
            s += routes.joined(separator: "\n")
        }
        return s
    }
}
