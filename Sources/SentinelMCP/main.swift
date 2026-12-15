import Foundation
import SentinelCore

// System Sentinel MCP: lets an AI assistant (Claude Desktop, Claude Code, Cursor and others) ask
// this Mac what System Sentinel would tell you: how it is doing, why it is slow, what is using it,
// and what was flagged recently. Model Context Protocol over stdio, one JSON-RPC message a line.
// Read-only: it never kills, cleans or changes anything. Nothing leaves the Mac except the
// answers the assistant asks for. Ships inside the app at Contents/MacOS/sentinel-mcp.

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
        ["process": String(k.split(separator: "|", maxSplits: 1)[1]), "kind": v.kind, "times": v.n,
         "highest_cpu_percent_of_one_core": r1(v.cpu), "last": fmt.string(from: Date(timeIntervalSinceReferenceDate: v.last))]
    }
    return ["days": days, "note": "flagged: used a lot of CPU for a long time; killed / killFailed: stopped by you or a rule.", "events": rows]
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
    default: return nil
    }
}

func send(_ o: [String: Any]) {
    guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
    FileHandle.standardOutput.write(d + Data("\n".utf8))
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
                           "instructions": "Read-only diagnostics for this Mac from System Sentinel. Start with why_is_it_slow or mac_status."]
    case "ping":
        reply["result"] = [String: Any]()
    case "tools/list":
        reply["result"] = ["tools": tools]
    case "tools/call":
        let name = params["name"] as? String ?? ""
        if let out = call(name, params["arguments"] as? [String: Any] ?? [:]),
           let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            reply["result"] = ["content": [["type": "text", "text": String(decoding: d, as: UTF8.self)]], "isError": out["error"] != nil]
        } else {
            reply["error"] = ["code": -32602, "message": "unknown tool \(name)"]
        }
    default:
        reply["error"] = ["code": -32601, "message": "method not found: \(method)"]
    }
    send(reply)
}
