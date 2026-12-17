import Foundation
import IOKit
import SentinelCore

// System Sentinel MCP: lets an AI assistant (Claude Desktop, Claude Code, Cursor and others) ask
// this Mac what System Sentinel would tell you: how it is doing, why it is slow, what is using it,
// and what was flagged recently, and what is wrong with its network. Model Context Protocol over
// stdio, one JSON-RPC message a line. Read-only: it never kills, cleans or changes anything; the
// one thing it writes is a network check's report, into the app's "Network reports" folder. It
// sends nothing itself: the app sends those reports to IT support when the organisation set that up. Ships inside the app at Contents/MacOS/sentinel-mcp.

setvbuf(stdout, nil, _IOLBF, 0)
let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/SystemSentinel")
let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
let gb = 1_073_741_824.0

/// One decimal, written as such in the JSON (a Double would print 2.1000000000000001).
func r1(_ x: Double) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.1f", x)) }
func gbs(_ b: UInt64) -> NSDecimalNumber { r1(Double(b) / gb) }

// ---------------- readings ----------------

struct AppRow { var name: String; var path: String; var cpu: Double; var bytes: UInt64; var pids: [Int32] }

/// Processes grouped by app (helpers fold into their app), with CPU in percent of one core.
func apps() -> [AppRow] {
    let ps = (try? ProcessSampler.sample()) ?? []
    let usage = ProcessUsage.readAll(ps.map(\.pid))
    var g: [String: AppRow] = [:]
    for p in ps where p.pid != getpid() {
        let k = AppIdentity.groupKey(of: p.path)
        let name = AppIdentity.bundlePath(of: k) != nil ? AppIdentity.appName(of: k) : p.name
        let mem = usage[p.pid]?.footprint ?? UInt64(p.rssKB) * 1024
        g[k, default: AppRow(name: name, path: k, cpu: 0, bytes: 0, pids: [])].cpu += p.cpu
        g[k]!.bytes += mem
        g[k]!.pids.append(p.pid)
    }
    return Array(g.values)
}

func vitals(_ rows: [AppRow]) -> Vitals {
    var v = Vitals()
    let m = MemoryStatus.read()
    v.cpuBusy = min(100, rows.reduce(0) { $0 + $1.cpu } / cores)
    v.pressure = m?.pressure ?? .normal
    v.swap = m?.swapUsed ?? 0
    v.thermal = ProcessInfo.processInfo.thermalState.rawValue
    v.busyApps = rows.filter { $0.cpu >= 10 }.sorted { $0.cpu > $1.cpu }.map { AppLoad(name: $0.name, amount: $0.cpu, pids: $0.pids) }
    v.memoryApps = rows.sorted { $0.bytes > $1.bytes }.prefix(5).map { AppLoad(name: $0.name, amount: Double($0.bytes), pids: $0.pids) }
    v.battery = PowerReader.read()
    v.disk = DiskSpace.read()
    v.blockers = SleepBlockers.read()
    return v
}

func checkJSON(_ c: Check) -> [String: Any] {
    var o: [String: Any] = ["title": c.title, "status": ["ok", "info", "warning", "problem"][c.status.rawValue], "detail": c.detail]
    if let w = c.why { o["why"] = w }
    if !c.steps.isEmpty { o["what_to_do"] = c.steps }
    var seen = Set<String>()
    let items = c.items.filter { seen.insert($0).inserted }
    if !items.isEmpty { o["items"] = Array(items.prefix(10)) }
    let fixes = c.fixes.map(\.label)
    if !fixes.isEmpty { o["fixes_in_the_app"] = fixes }
    return o
}

func status() -> [String: Any] {
    let rows = apps()
    var o: [String: Any] = [:]
    o["cpu_busy_percent_of_whole_mac"] = r1(min(100, rows.reduce(0) { $0 + $1.cpu } / cores))
    o["cores"] = Int(cores)
    if let m = MemoryStatus.read() {
        o["memory"] = ["pressure": m.pressure.label, "total_gb": gbs(m.total), "used_gb": gbs(m.used),
                       "compressed_gb": gbs(m.compressed), "swap_used_gb": gbs(m.swapUsed)]
    }
    if let g = GPUReader.utilization() { o["gpu_busy_percent"] = r1(g) }
    o["thermal"] = ["nominal", "fair", "serious", "critical"][min(3, ProcessInfo.processInfo.thermalState.rawValue)]
    if let t = ChipTemperature.read()?.die { o["chip_temperature_c"] = r1(t) }
    if let b = PowerReader.read(), b.present {
        var bo: [String: Any] = ["percent": b.percent, "on_battery": b.onBattery, "charging": b.charging]
        if let w = b.watts { bo["watts"] = r1(w) }
        if let m = b.minutesToEmpty { bo["minutes_to_empty"] = m }
        if let c = b.cycleCount { bo["cycles"] = c }
        o["battery"] = bo
    }
    if let d = DiskSpace.read() {
        o["disk"] = ["total_gb": gbs(d.total), "available_gb": gbs(d.available), "used_percent": r1(d.usedShare * 100)]
    }
    o["uptime_hours"] = r1(ProcessInfo.processInfo.systemUptime / 3600)
    // Whose installation this is, as the organisation's configuration profile says.
    let domain = "consulting.cloudscale.systemsentinel" as CFString
    func forced(_ k: String) -> String? {
        guard CFPreferencesAppValueIsForced(k as CFString, domain) else { return nil }
        return (CFPreferencesCopyAppValue(k as CFString, domain) as? String)?.trimmingCharacters(in: .whitespaces)
    }
    if let org = forced("OrganizationName"), !org.isEmpty { o["managed_by"] = org }
    if let c = forced("SupportContact"), !c.isEmpty { o["it_support_contact"] = c }
    o["busiest_apps"] = rows.sorted { $0.cpu > $1.cpu }.prefix(5).map { ["app": $0.name, "cpu_percent_of_one_core": r1($0.cpu)] }
    return o
}

func whySlow() -> [String: Any] {
    let v = vitals(apps())
    let found = Diagnose.found(v)
    if found.isEmpty {
        return ["summary": "Nothing wrong found right now: CPU \(Int(v.cpuBusy))% of the whole Mac, memory pressure \(v.pressure.label).",
                "findings": [Any]()]
    }
    return ["summary": "\(found.count) thing\(found.count == 1 ? "" : "s") found, worst first.",
            "findings": found.map { f -> [String: Any] in var c = checkJSON(f.check); c["symptom"] = f.symptom.rawValue; return c }]
}

let symptoms: [String: Symptom] = ["slow": .slow, "battery": .battery, "disk": .disk, "sleep": .sleep]
func checkup(_ s: String) -> [String: Any] {
    guard let sym = symptoms[s] else { return ["error": "symptom must be one of \(symptoms.keys.sorted().joined(separator: ", "))"] }
    return ["symptom": sym.rawValue, "checks": Diagnose.checks(sym, vitals(apps())).map(checkJSON)]
}

func top(by: String, limit: Int) -> [String: Any] {
    let rows = apps().sorted { by == "memory" ? $0.bytes > $1.bytes : $0.cpu > $1.cpu }.prefix(max(1, min(50, limit)))
    return ["sorted_by": by == "memory" ? "memory" : "cpu", "note": "CPU is in percent of one core (Activity Monitor's scale); 100 is one core flat out.",
            "apps": rows.map { ["app": $0.name, "path": $0.path, "cpu_percent_of_one_core": r1($0.cpu), "memory_gb": gbs($0.bytes), "processes": $0.pids.count] }]
}

/// What the app flagged or killed: history.jsonl, one event a line, dates as seconds since 2001.
func events(days: Int) -> [String: Any] {
    let since = Date().addingTimeInterval(-Double(max(1, min(30, days))) * 86_400).timeIntervalSinceReferenceDate
    guard let text = try? String(contentsOf: support.appendingPathComponent("history.jsonl"), encoding: .utf8) else {
        return ["events": [Any](), "note": "No history: System Sentinel has not run on this Mac, or it was reset."]
    }
    let fmt = ISO8601DateFormatter()
    var counts: [String: (n: Int, kind: String, last: Double, cpu: Double)] = [:]
    for line in text.split(separator: "\n") {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let d = o["date"] as? Double, d >= since, let name = o["name"] as? String else { continue }
        let kind = o["kind"] as? String ?? "?"
        let k = "\(kind)|\(name)"
        let cpu = o["cpu"] as? Double ?? 0
        let c = counts[k] ?? (0, kind, 0, 0)
        counts[k] = (c.n + 1, kind, max(c.last, d), max(c.cpu, cpu))
    }
    let rows = counts.sorted { $0.value.n > $1.value.n }.prefix(30).map { k, v -> [String: Any] in
        // The key is "kind|name"; a name can be empty, so not split (it would have no second part).
        ["process": String(k.dropFirst(v.kind.count + 1)), "kind": v.kind, "times": v.n,
         "highest_cpu_percent_of_one_core": r1(v.cpu), "last": fmt.string(from: Date(timeIntervalSinceReferenceDate: v.last))]
    }
    return ["days": days, "note": "flagged: used a lot of CPU for a long time; killed / killFailed: stopped by you or a rule.", "events": rows]
}

// ---------------- network ----------------

/// The app's managed settings (MDM), read the same way the app does: only values the profile forces.
let appDomain = "consulting.cloudscale.systemsentinel" as CFString
func managedFlag(_ key: String) -> Bool? {
    guard CFPreferencesAppValueIsForced(key as CFString, appDomain) else { return nil }
    let v = CFPreferencesCopyAppValue(key as CFString, appDomain)
    if let n = v as? NSNumber { return n.boolValue }
    if let s = (v as? String)?.lowercased() { return ["1", "true", "yes"].contains(s) }
    return nil
}
func managedString(_ key: String) -> String? {
    guard CFPreferencesAppValueIsForced(key as CFString, appDomain) else { return nil }
    return (CFPreferencesCopyAppValue(key as CFString, appDomain) as? String).flatMap { $0.isEmpty ? nil : $0 }
}

/// Runs a tool as this user and returns what it printed, killing it after `timeout`.
func run(_ path: String, _ args: [String], timeout: TimeInterval = 10) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    guard (try? p.run()) != nil else { return "" }
    let timer = DispatchWorkItem {
        guard p.isRunning else { return }
        p.terminate()
        // A tool that ignores SIGTERM would otherwise hold this call (and the assistant) for good.
        let pid = p.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(pid, SIGKILL) } }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitOffMain()
    timer.cancel()
    return String(decoding: data, as: UTF8.self)
}

func reverseName(_ host: String) -> String? {
    var hints = addrinfo(ai_flags: AI_NUMERICHOST, ai_family: AF_UNSPEC, ai_socktype: 0, ai_protocol: 0,
                         ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
    var res: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &res) == 0, let ai = res else { return nil }
    defer { freeaddrinfo(res) }
    var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    guard getnameinfo(ai.pointee.ai_addr, ai.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NAMEREQD) == 0 else { return nil }
    let name = String(cString: buf)
    return name == host ? nil : name
}

/// The primary interface, router, address, DNS servers and VPN or security client, as this user sees them.
func currentLink() -> NetworkLink {
    let route = CheckParse.defaultRoute(run("/sbin/route", ["-n", "get", "default"], timeout: 4))
    let dns = NetParse.dnsServers(run("/usr/sbin/scutil", ["--dns"], timeout: 4))
    let address = route.interface.map { run("/usr/sbin/ipconfig", ["getifaddr", $0], timeout: 3).trimmingCharacters(in: .whitespacesAndNewlines) }
    let names = ((try? ProcessSampler.sample()) ?? []).map(\.name)
    return NetworkLink(interface: route.interface, gateway: route.gateway, address: address?.isEmpty == false ? address : nil,
                       dns: Array(dns.prefix(4)), vpn: NetworkLink.vpn(processNames: names))
}

let reportsDir = support.appendingPathComponent(NetDiag.folderName)

/// Whether the app will send a saved check to IT support, in words.
func supportUpload() -> String {
    let setUp = ["MetricsBucket", "MetricsRegion", "MetricsTrustAnchorARN", "MetricsProfileARN", "MetricsRoleARN", "MetricsCertificateIssuer"]
        .allSatisfy { managedString($0) != nil }
    if !setUp { return "not_set_up: this Mac does not send to a fleet console; the person can attach report.txt (and capture.pcapng) to a ticket" }
    if managedFlag("MetricsSendNetworkReports") == false { return "off: the organisation keeps network reports on the Mac" }
    if managedFlag("MetricsAnonymous") == true { return "off: fleet reports are anonymous here, and a network report names the Mac" }
    if managedFlag("MetricsPaused") == true { return "paused by the organisation" }
    return "on: the System Sentinel app sends it to IT support's console within a few minutes (when the app is running)"
}

/// A Light check, the one anyone can run: every TCP connection read from nettop once a second
/// for `seconds`, then names, network owners and a route test to the worst address. Saved where
/// the app keeps its checks, so the app sends it to IT support like its own.
func diagnoseNetwork(seconds asked: Int, trace: Bool) -> [String: Any] {
    let seconds = max(10, min(120, asked))
    let link = currentLink()
    var watch = NetWatch.Watch()
    let began = Date()
    var previous: Date?
    while Date().timeIntervalSince(began) < Double(seconds) {
        let t0 = Date()
        let rows = NetWatch.parse(run("/usr/bin/nettop", NetWatch.nettopArgs, timeout: 4))
        watch.add(rows, at: t0, interval: previous.map { max(1, Int(t0.timeIntervalSince($0).rounded())) } ?? 1)
        previous = t0
        let wait = 1 - Date().timeIntervalSince(t0)
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
    }
    let troubles = watch.troubles
    var programs: [Int32: (app: String?, program: String)] = [:]
    for t in troubles where programs[t.pid] == nil { programs[t.pid] = NetWatch.identify(pid: t.pid, process: t.process) }
    let hosts = Array(NSOrderedSet(array: troubles.map(\.host)).array as! [String]).prefix(20)
    var names: [String: String] = [:], owners: [String: NetOwner] = [:]
    let lock = NSLock()
    let noPublic = managedFlag("DisablePublicDNSLookups") == true
    DispatchQueue.concurrentPerform(iterations: hosts.count) { i in
        let h = hosts[hosts.startIndex + i]
        let n = reverseName(h)
        var o: NetOwner?
        if !noPublic, !DNSMap.isPrivate(h), let q = DNSMap.cymruQuery(h) {
            o = NetParse.cymruOrigin(run("/usr/bin/dig", [q, "TXT", "+short", "+time=2", "+tries=1"], timeout: 5))
        }
        lock.withLock { if let n { names[h] = n }; if let o { owners[h] = o } }
    }
    var routes: [String] = []
    if trace, let worst = hosts.first(where: { !DNSMap.isPrivate($0) }) {
        let six = worst.contains(":")
        let out = run(six ? "/usr/sbin/traceroute6" : "/usr/sbin/traceroute", ["-n", "-w", "1", "-q", "1", "-m", "20", worst], timeout: 30)
        let hops = NetParse.traceroute(out)
        routes.append("Route to \(worst):\n" + hops.map { "\($0.n). \($0.address ?? "*")\($0.ms.map { String(format: "  %.0f ms", $0) } ?? "")" }.joined(separator: "\n") + "\n")
    }
    let note = "Light check from an AI assistant: no packet capture. A Full check (headers-only capture of resets, connection attempts, ICMP errors and DNS) runs from the System Sentinel app, Network tab, Diagnose my network, with the capture helper set up."
    let mac = Host.current().localizedName ?? "this Mac"
    let os = ProcessInfo.processInfo.operatingSystemVersionString
    let text = NetFaultReport.text(watch: watch, link: link, macName: mac, osVersion: os, names: names, owners: owners,
                                   routes: routes, capture: nil, captureFile: nil, captureNote: note, programs: programs)
    var summary = NetDiag.summary(watch: watch, link: link, device: serialNumber(), macName: mac, osVersion: os, appVersion: version,
                                  source: "assistant", full: false, names: names, owners: owners, capture: nil, captureNote: note, hasCapture: false, programs: programs)
    // Saved like the app's own checks: report first, summary last (it marks the folder complete).
    let dir = reportsDir.appendingPathComponent(NetDiag.stamp(began))
    var saved: String?
    if (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil,
       (try? text.write(to: dir.appendingPathComponent(NetDiag.reportFile), atomically: true, encoding: .utf8)) != nil,
       (try? NetDiag.json(summary).write(to: dir.appendingPathComponent(NetDiag.summaryFile), options: .atomic)) != nil {
        saved = dir.path
    }
    summary["saved_to"] = saved ?? NSNull()
    summary["id"] = dir.lastPathComponent
    summary["sent_to_it_support"] = supportUpload()
    summary["routes"] = routes
    summary["how_to_read"] = "troubles: app-to-server connections in trouble, worst first; each has what was seen (lines) and what it usually means. An empty list means nothing went wrong while it watched: ask the person to run it again while the problem is happening."
    return summary
}

func serialNumber() -> String? {
    let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
    defer { IOObjectRelease(s) }
    return IORegistryEntryCreateCFProperty(s, "IOPlatformSerialNumber" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
}

/// The network checks saved on this Mac (from the app, Full ones with packet capture, and from
/// assistants), newest first; with `id`, one in full with its report text.
func networkReports(id: String?, limit: Int) -> [String: Any] {
    let fm = FileManager.default
    let dirs = ((try? fm.contentsOfDirectory(at: reportsDir, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? [])
        .sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return da > db
        }
    func info(_ d: URL, full: Bool) -> [String: Any] {
        var o = (try? Data(contentsOf: d.appendingPathComponent(NetDiag.summaryFile)))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        if !full { o = o.filter { ["started", "seconds", "flavour", "source", "headline", "has_capture"].contains($0.key) } }
        o["id"] = d.lastPathComponent
        o["folder"] = d.path
        if o["started"] == nil, let c = try? d.resourceValues(forKeys: [.creationDateKey]).creationDate { o["made"] = ISO8601DateFormatter().string(from: c) }
        let pcap = d.appendingPathComponent(NetDiag.captureFile)
        if fm.fileExists(atPath: pcap.path) { o["capture_file"] = pcap.path; o["has_capture"] = true }
        o["sent_to_it_support"] = fm.fileExists(atPath: d.appendingPathComponent(NetDiag.sentMarker).path)
        if full, let t = try? String(contentsOf: d.appendingPathComponent(NetDiag.reportFile), encoding: .utf8) {
            o["report_text"] = t.count > 40_000 ? String(t.prefix(40_000)) + "\n…(cut; the full report is in the folder)" : t
        }
        return o
    }
    if let id, !id.isEmpty {
        guard let d = dirs.first(where: { $0.lastPathComponent == id }) else { return ["error": "no network report \(id); call network_reports without id for the list"] }
        return info(d, full: true)
    }
    if dirs.isEmpty {
        return ["reports": [Any](), "note": "No network checks saved on this Mac yet. Run diagnose_network, or ask the person to use Diagnose my network in the System Sentinel app."]
    }
    return ["reports": dirs.prefix(max(1, min(20, limit))).map { info($0, full: false) }, "sending_to_it_support": supportUpload(),
            "note": "Pass an id to read one in full. Full checks (has_capture) include what a packet capture saw."]
}

/// Right now, in a few seconds: the link, router and DNS answering, and a name lookup.
func networkNow() -> [String: Any] {
    let link = currentLink()
    var o: [String: Any] = ["network": link.label, "dns_servers": link.dns]
    if let i = link.interface { o["interface"] = i } else { o["offline"] = true; return o }
    if let a = link.address { o["address"] = a }
    if let v = link.vpn { o["vpn_or_security_client"] = v; o["zero_trust"] = link.zeroTrust }
    if let g = link.gateway {
        let out = run("/sbin/ping", ["-n", "-c", "3", "-i", "0.3", "-W", "1000", g], timeout: 6)
        let loss = out.range(of: #"([\d.]+)% packet loss"#, options: .regularExpression).map { String(out[$0]).split(separator: "%").first.map(String.init) ?? "" }
        let avg = out.range(of: #"= [\d.]+/([\d.]+)/"#, options: .regularExpression).map { String(out[$0]).split(separator: "/")[1] }
        o["router"] = ["address": g, "packet_loss_percent": loss.flatMap { Double($0) }.map(r1) ?? NSNull(), "average_ms": avg.flatMap { Double($0) }.map(r1) ?? NSNull()] as [String: Any]
    }
    for host in ["apple.com", "microsoft.com"] {
        let t0 = Date()
        var res: UnsafeMutablePointer<addrinfo>?
        let ok = getaddrinfo(host, "443", nil, &res) == 0
        if res != nil { freeaddrinfo(res) }
        o["dns_lookup_\(host.replacingOccurrences(of: ".", with: "_"))"] = ok ? "\(Int(Date().timeIntervalSince(t0) * 1000)) ms" : "failed"
    }
    o["next"] = "For connection-level trouble (no answer, resets, retransmits, slow round trips per app), run diagnose_network while the problem happens."
    return o
}

// ---------------- MCP ----------------

let tools: [[String: Any]] = [
    ["name": "mac_status",
     "description": "How this Mac is doing right now: CPU, memory pressure and swap, GPU, heat, battery, disk space, uptime and the busiest apps.",
     "inputSchema": ["type": "object", "properties": [String: Any]()]],
    ["name": "why_is_it_slow",
     "description": "System Sentinel's diagnosis: what is wrong with this Mac right now (slow or hot, battery draining, disk filling, won't sleep), worst first, each with why it matters and what to do.",
     "inputSchema": ["type": "object", "properties": [String: Any]()]],
    ["name": "checkup",
     "description": "Every check behind one symptom, with what to do. Use when the person says what feels wrong.",
     "inputSchema": ["type": "object", "required": ["symptom"],
                     "properties": ["symptom": ["type": "string", "enum": ["slow", "battery", "disk", "sleep"],
                                                "description": "slow (slow or hot), battery (drains), disk (full), sleep (won't sleep)"]]]],
    ["name": "top_apps",
     "description": "The apps using the most CPU or memory now, helpers folded into their app.",
     "inputSchema": ["type": "object", "properties": [
        "by": ["type": "string", "enum": ["cpu", "memory"], "default": "cpu"],
        "limit": ["type": "integer", "minimum": 1, "maximum": 50, "default": 10]]]],
    ["name": "network_now",
     "description": "The network right now, in a few seconds: connection type, VPN or security client (Zscaler, Netskope...), router reachability and delay, DNS servers and whether names resolve.",
     "inputSchema": ["type": "object", "properties": [String: Any]()]],
    ["name": "diagnose_network",
     "description": "Network fault check, no admin needed: watches every TCP connection on this Mac for some seconds while the person reproduces the problem (opens the app, joins the call, loads the page), then names each app-to-server connection in trouble: attempts with no answer, connections cut off (resets), server not accepting data (zero window), retransmits, duplicate data, slow round trips; with server names, network owners and a route test to the worst address. Tell the person to make the problem happen while it runs. The report is saved on the Mac and, where the organisation set it up, the System Sentinel app sends it to IT support.",
     "inputSchema": ["type": "object", "properties": [
        "seconds": ["type": "integer", "minimum": 10, "maximum": 120, "default": 30, "description": "How long to watch. Keep it under the assistant's tool timeout."],
        "trace": ["type": "boolean", "default": true, "description": "Trace the route to the worst address (adds up to 30 s)."]]]],
    ["name": "network_reports",
     "description": "Network checks saved on this Mac, newest first: from the System Sentinel app (Full ones include a packet capture's findings: resets, unanswered connection attempts, ICMP errors, failed DNS lookups, by app) and from diagnose_network. Pass id to read one in full, with its report text. Says whether each went to IT support.",
     "inputSchema": ["type": "object", "properties": [
        "id": ["type": "string", "description": "A report's id from the list"],
        "limit": ["type": "integer", "minimum": 1, "maximum": 20, "default": 5]]]],
    ["name": "recent_events",
     "description": "What System Sentinel flagged or killed on this Mac over the last days: runaway processes and how often.",
     "inputSchema": ["type": "object", "properties": ["days": ["type": "integer", "minimum": 1, "maximum": 30, "default": 7]]]],
]

func call(_ name: String, _ a: [String: Any]) -> [String: Any]? {
    switch name {
    case "mac_status": return status()
    case "why_is_it_slow": return whySlow()
    case "checkup": return checkup(a["symptom"] as? String ?? "")
    case "top_apps": return top(by: a["by"] as? String ?? "cpu", limit: (a["limit"] as? Int) ?? 10)
    case "recent_events": return events(days: (a["days"] as? Int) ?? 7)
    case "network_now": return networkNow()
    case "diagnose_network": return diagnoseNetwork(seconds: (a["seconds"] as? Int) ?? 30, trace: (a["trace"] as? Bool) ?? true)
    case "network_reports": return networkReports(id: a["id"] as? String, limit: (a["limit"] as? Int) ?? 5)
    default: return nil
    }
}

let sendLock = NSLock()
/// Tool calls still running: stdin closing waits for them.
let pending = DispatchGroup()
func send(_ o: [String: Any]) {
    guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
    sendLock.withLock { FileHandle.standardOutput.write(d + Data("\n".utf8)) }
}

if CommandLine.arguments.contains("--version") { print("sentinel-mcp \(version)"); exit(0) }
// --call TOOL [JSON]: run one tool and print the answer, for testing without an assistant.
if let i = CommandLine.arguments.firstIndex(of: "--call"), i + 1 < CommandLine.arguments.count {
    let args = i + 2 < CommandLine.arguments.count
        ? (try? JSONSerialization.jsonObject(with: Data(CommandLine.arguments[i + 2].utf8)) as? [String: Any]) ?? [:] : [:]
    let out = call(CommandLine.arguments[i + 1], args) ?? ["error": "unknown tool"]
    let d = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    print(String(decoding: d, as: UTF8.self))
    exit(0)
}

while let line = readLine(strippingNewline: true) {
    guard let msg = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
          let method = msg["method"] as? String else { continue }
    let id = msg["id"]
    if id == nil { continue }   // notifications (initialized, cancelled) need no answer
    let params = msg["params"] as? [String: Any] ?? [:]
    var reply: [String: Any] = ["jsonrpc": "2.0", "id": id!]
    switch method {
    case "initialize":
        let asked = params["protocolVersion"] as? String
        reply["result"] = ["protocolVersion": asked ?? "2025-06-18", "capabilities": ["tools": [String: Any]()],
                           "serverInfo": ["name": "system-sentinel", "version": version],
                           "instructions": "Diagnostics for this Mac from System Sentinel, read-only. Slow, hot, battery or disk: start with why_is_it_slow or mac_status. Network trouble: network_now for a quick look, then diagnose_network while the person makes the problem happen; network_reports reads earlier checks, including Full ones with a packet capture run from the app."]
    case "ping":
        reply["result"] = [String: Any]()
    case "tools/list":
        reply["result"] = ["tools": tools]
    case "tools/call":
        // Off the reading loop: a network check takes a minute or two, and pings must still be answered.
        let name = params["name"] as? String ?? ""
        let args = params["arguments"] as? [String: Any] ?? [:]
        let r = reply
        pending.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            var reply = r
            if let out = call(name, args),
               let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
                reply["result"] = ["content": [["type": "text", "text": String(decoding: d, as: UTF8.self)]], "isError": out["error"] != nil]
            } else {
                reply["error"] = ["code": -32602, "message": "unknown tool \(name)"]
            }
            send(reply)
            pending.leave()
        }
        continue
    default:
        reply["error"] = ["code": -32601, "message": "method not found: \(method)"]
    }
    send(reply)
}
pending.wait()
