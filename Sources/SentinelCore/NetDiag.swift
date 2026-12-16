import Foundation

/// A finished network check as data: what the app and the MCP save next to report.txt
/// (summary.json), what the MCP answers with, and what goes to the fleet bucket for support.
/// Bucket layout: netdiag/<serial>/<stamp>/{report.txt, capture.pcapng, summary.json};
/// summary.json goes last, so its presence means the set is complete.
public enum NetDiag {
    public static let folderName = "Network reports"
    public static let reportFile = "report.txt"
    public static let summaryFile = "summary.json"
    public static let captureFile = "capture.pcapng"
    /// Written into a report's folder once it is in the fleet bucket.
    public static let sentMarker = ".sent"
    /// Reports older than this are not sent: support wants what is happening now.
    public static let sendWithin: TimeInterval = 7 * 86_400

    /// UTC, sortable, safe in a path: 20250611T093012Z.
    public static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: d)
    }

    public static func key(device: String, stamp: String, file: String) -> String { "netdiag/\(device)/\(stamp)/\(file)" }

    public static func contentType(_ file: String) -> String {
        switch file {
        case reportFile: return "text/plain; charset=utf-8"
        case summaryFile: return "application/json"
        default: return "application/octet-stream"
        }
    }

    /// Files to send from a report's folder, in order: summary.json last.
    public static func files(in dir: URL) -> [URL] {
        [reportFile, captureFile, summaryFile].map { dir.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Report folders not yet sent, oldest first, made within `sendWithin` and complete (summary.json there).
    public static func unsent(in root: URL, now: Date = Date()) -> [URL] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []
        return dirs.filter { d in
            guard fm.fileExists(atPath: d.appendingPathComponent(summaryFile).path),
                  !fm.fileExists(atPath: d.appendingPathComponent(sentMarker).path) else { return false }
            let made = (try? d.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return now.timeIntervalSince(made) < sendWithin
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// One line for a list: the worst trouble, or that none was seen.
    public static func headline(_ troubles: [NetWatch.Trouble], capture: NetCapture.Summary?) -> String {
        if let t = troubles.first {
            let n = troubles.count
            return "\(n) connection\(n == 1 ? "" : "s") in trouble; worst: \(t.process) to \(t.endpoint): \(t.worst.title.lowercased())"
        }
        if let c = capture, let f = c.flows.first {
            return "Packet capture: \(f.process.isEmpty ? "" : "\(f.process) to ")\(f.endpoint): \(f.lines.first ?? "trouble")"
        }
        if let d = capture?.dnsFailures.first { return "DNS lookups failed, e.g. \(d.name): \(d.rcode)" }
        return "No connection trouble seen"
    }

    /// summary.json, version 1 (metrics/README.md has the fields).
    public static func summary(watch w: NetWatch.Watch, link: NetworkLink, device: String?, macName: String, osVersion: String,
                               appVersion: String, source: String, full: Bool, names: [String: String], owners: [String: NetOwner],
                               capture: NetCapture.Summary?, captureNote: String?, hasCapture: Bool,
                               programs: [Int32: (app: String?, program: String)] = [:]) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        let troubles = w.troubles
        var o: [String: Any] = [
            "version": 1, "mac_name": macName, "os": osVersion, "app_version": appVersion, "source": source,
            "flavour": full ? "full" : "light", "headline": headline(troubles, capture: capture), "has_capture": hasCapture,
            "watched_connections": w.conns.count, "watched_apps": w.appCount,
        ]
        if let device { o["device"] = device }
        if let a = w.started { o["started"] = iso.string(from: a) }
        if let b = w.ended { o["ended"] = iso.string(from: b) }
        if let a = w.started, let b = w.ended { o["seconds"] = Int(b.timeIntervalSince(a).rounded()) }
        let tt = w.totals
        var totals: [String: Any] = ["new_connections": tt.new, "short_lived": tt.shortLived, "cut_off": tt.cutOff, "no_answer": tt.noAnswer,
                                     "bytes_in": Int(tt.bytesIn), "bytes_out": Int(tt.bytesOut), "bytes_resent": Int(tt.resent),
                                     "bytes_duplicate_or_out_of_order": Int(tt.duplicates), "most_zero_windows_at_once": tt.zeroWindow,
                                     "open_at_end": tt.open,
                                     "fragments_received": Int(tt.fragments.received), "fragments_lost": Int(tt.fragments.lost),
                                     "packets_fragmented_out": Int(tt.fragments.made), "too_big_to_send_unsplit": Int(tt.fragments.tooBig)]
        if let r = tt.rttMS { totals["middle_round_trip_ms"] = Int(r) }
        o["totals"] = totals
        var l: [String: Any] = ["dns": link.dns, "network": link.label]
        if let v = link.interface { l["interface"] = v }
        if let v = link.gateway { l["gateway"] = v }
        if let v = link.address { l["address"] = v }
        if let v = link.vpn { l["vpn"] = v }
        if let wifi = link.wifi { l["wifi_signal_dbm"] = wifi.rssi; l["wifi_noise_dbm"] = wifi.noise }
        o["link"] = l
        o["troubles"] = troubles.prefix(50).map { t -> [String: Any] in
            var x: [String: Any] = ["process": t.process, "pid": Int(t.pid), "host": t.host, "port": t.port,
                                    "worst": t.worst.rawValue, "kinds": t.counts.keys.sorted().map(\.rawValue),
                                    "lines": t.lines, "connections": t.connections, "meaning": t.worst.meaning]
            if let n = names[t.host] ?? capture?.names[t.host] { x["name"] = n }
            if let ow = owners[t.host] { x["owner"] = ow.label; x["owner_country"] = ow.country }
            let who = programs[t.pid] ?? NetWatch.identify(pid: t.pid, process: t.process)
            x["program"] = who.program
            if let a = who.app { x["app"] = a }
            if let svc = NetWatch.service(port: t.port) { x["service"] = svc }
            x["detail"] = NetWatch.detail(t)
            x["received_bytes"] = Int(t.received); x["sent_bytes"] = Int(t.sent); x["longest_open_seconds"] = t.longestSeconds
            if let a = t.from { x["from"] = iso.string(from: a) }
            if let b = t.to { x["to"] = iso.string(from: b) }
            return x
        }
        if let c = capture {
            o["capture"] = [
                "packets": c.packets, "seconds": (c.seconds * 10).rounded() / 10,
                "flows": c.flows.prefix(50).map { f -> [String: Any] in
                    var x: [String: Any] = ["process": f.process, "host": f.host, "port": f.port, "lines": f.lines]
                    if let p = f.pid { x["pid"] = Int(p) }
                    if let n = c.names[f.host] ?? names[f.host] { x["name"] = n }
                    return x
                },
                "dns_failures": c.dnsFailures.prefix(50).map { d -> [String: Any] in
                    var x: [String: Any] = ["name": d.name, "rcode": d.rcode]
                    if let p = d.process { x["process"] = p }
                    return x
                },
            ] as [String: Any]
        } else {
            o["capture"] = NSNull()
        }
        o["capture_note"] = captureNote ?? NSNull()
        return o
    }

    public static func json(_ o: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    }
}
