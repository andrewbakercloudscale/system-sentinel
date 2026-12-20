import Foundation

/// "What is using the 2.4 GB in Chrome?": one process's memory split by kind, what the
/// process is, and what to do about it, in plain English.
///
/// The split comes from `/usr/bin/footprint`, which reads any process of the same user in
/// about 0.1 s and needs no permission. Root processes return nothing; the report then says so.
public enum MemoryDig {
    /// One kind of memory, with the categories macOS reports added up.
    public struct Part: Equatable, Sendable, Identifiable {
        public var name: String
        /// One line on what this kind of memory is.
        public var what: String
        public var bytes: UInt64
        /// Of `bytes`, what is compressed or in swap: not touched for a while.
        public var away: UInt64
        public var id: String { name }

        public init(name: String, what: String, bytes: UInt64, away: UInt64) {
            self.name = name
            self.what = what
            self.bytes = bytes
            self.away = away
        }
    }

    public struct Footprint: Equatable, Sendable {
        public var total: UInt64
        public var peak: UInt64
        /// Largest first.
        public var parts: [Part]
        public var away: UInt64 { parts.reduce(0) { $0 + $1.away } }

        public init(total: UInt64, peak: UInt64, parts: [Part]) {
            self.total = total
            self.peak = peak
            self.parts = parts
        }
    }

    /// What a process is, from its path and command line.
    public enum Role: Equatable, Sendable {
        case chromeTab, chromeExtension, chromeGraphics, chromeService(String), chromeUI, chrome
        /// node, python, ruby and the like, with the script it runs.
        case script(interpreter: String, what: String)
        case app(String)

        public var isChrome: Bool {
            switch self {
            case .chromeTab, .chromeExtension, .chromeGraphics, .chromeService, .chromeUI, .chrome: return true
            default: return false
            }
        }

        /// Chrome, Electron apps (Teams, Slack, VS Code) and node all keep JavaScript in V8.
        public var usesV8: Bool {
            if isChrome { return true }
            if case .script(let i, _) = self { return i == "node" || i == "deno" || i == "bun" }
            return false
        }

        public var label: String {
            switch self {
            case .chromeTab: return "a Chrome web page (one tab, or several tabs of the same site)"
            case .chromeExtension: return "a Chrome extension (an add-on)"
            case .chromeGraphics: return "Chrome's graphics process, which draws every tab"
            case .chromeService(let s): return "a Chrome background service (\(s))"
            case .chromeUI: return "part of Chrome's own window (its menus, side panels or settings)"
            case .chrome: return "Chrome itself: windows, tabs bar, downloads and history"
            case .script(let i, let w): return "a \(i) script: \(w)"
            case .app(let n): return n
            }
        }
    }

    static let interpreters: Set<String> = ["node", "python", "python3", "Python", "ruby", "perl", "java", "deno", "bun", "php"]

    public static func role(path: String, args: [String]) -> Role {
        let name = (path as NSString).lastPathComponent
        if path.contains("Google Chrome") {
            let type = args.first { $0.hasPrefix("--type=") }.map { String($0.dropFirst(7)) }
            switch type {
            case "renderer":
                if args.contains("--extension-process") { return .chromeExtension }
                if args.contains("--top-chrome-webui") { return .chromeUI }
                return .chromeTab
            case "gpu-process": return .chromeGraphics
            case "utility":
                let sub = args.first { $0.hasPrefix("--utility-sub-type=") }.map { String($0.dropFirst(19)) } ?? ""
                return .chromeService(serviceName(sub))
            case nil: if name == "Google Chrome" { return .chrome }
            default: break
            }
            if ProcessSample.isChromeRenderer(path: path) { return .chromeTab }
        }
        let base = name.split(separator: ".").first.map(String.init) ?? name
        if interpreters.contains(base) || interpreters.contains(name.lowercased()) || name.hasPrefix("python3") {
            let i = base.lowercased().hasPrefix("python") ? "Python" : base
            return .script(interpreter: i, what: ProcessDetail.describe(args))
        }
        return .app(name)
    }

    /// "network.mojom.NetworkService" as "network".
    static func serviceName(_ sub: String) -> String {
        let known = ["network": "network", "storage": "saved site data", "audio": "sound",
                     "video_capture": "camera", "proxy_resolver": "proxy settings",
                     "media": "video playback", "data_decoder": "reading web data", "printing": "printing"]
        let head = sub.split(separator: ".").first.map(String.init) ?? sub
        return known[head] ?? (head.isEmpty ? "service" : head.replacingOccurrences(of: "_", with: " "))
    }

    // MARK: Reading

    /// Runs `footprint`. Nil for processes it cannot read (another user's, or gone).
    public static func read(pid: Int32, role: Role) -> Footprint? {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("ss-footprint-\(pid)-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/footprint")
        p.arguments = ["-j", out.path, String(pid)]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        p.waitOffMain()
        guard p.terminationStatus == 0, let data = try? Data(contentsOf: out) else { return nil }
        return parse(data, pid: pid, role: role)
    }

    public static func parse(_ data: Data, pid: Int32, role: Role) -> Footprint? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let procs = root["processes"] as? [[String: Any]],
              let p = procs.first(where: { ($0["pid"] as? NSNumber)?.int32Value == pid }) ?? procs.first,
              let cats = p["categories"] as? [String: [String: Any]] else { return nil }
        let num: (Any?) -> UInt64 = { ($0 as? NSNumber)?.uint64Value ?? 0 }
        var groups: [String: Part] = [:]
        for (cat, v) in cats {
            let dirty = num(v["dirty"]), swapped = num(v["swapped"])
            guard dirty > 0 else { continue }
            let (name, what) = plain(cat, role: role)
            var g = groups[name] ?? Part(name: name, what: what, bytes: 0, away: 0)
            g.bytes += dirty
            g.away += min(swapped, dirty)
            groups[name] = g
        }
        let aux = p["auxiliary"] as? [String: Any]
        let total = num(p["footprint"]) > 0 ? num(p["footprint"]) : groups.values.reduce(0) { $0 + $1.bytes }
        let peak = max(num(aux?["phys_footprint_peak"]), total)
        return Footprint(total: total, peak: peak, parts: groups.values.sorted { $0.bytes > $1.bytes })
    }

    /// footprint's category names in plain English, grouped.
    public static func plain(_ category: String, role: Role) -> (String, String) {
        let c = category
        // Chromium tags its own memory with the last four app-specific tags (240 + 12...15):
        // V8 is 255, PartitionAlloc 253, Blink's garbage collector 252, Chromium 254.
        if c.hasPrefix("App-Specific Tag ") {
            if role.usesV8 {
                switch c.dropFirst("App-Specific Tag ".count) {
                case "16": return ("JavaScript", "Objects the page's or program's JavaScript created and still holds")
                case "14": return ("Page content", "Text, layout, images and buffers behind what is on screen")
                case "13": return ("Page structure", "The page's elements (the DOM), kept by Chrome's own garbage collector")
                case "15": return ("Chrome's own", "Chrome's bookkeeping for this process")
                default: break
                }
            }
            return ("Program-labelled memory", "Memory the program labelled for itself (\(c.lowercased()))")
        }
        if c.hasPrefix("Malloc") || c == "MALLOC" || c.hasPrefix("WebKit Malloc") {
            return ("Program data", "Everyday working memory the program asked for and has not given back")
        }
        switch c {
        case "IOSurface", "IOAccelerator", "IOAccelerator (graphics)", "CoreAnimation", "CoreUI image data", "CG image", "Image IO", "CG raster data", "CoreImage":
            return ("Graphics", "Pictures of windows, video frames and images, ready for the screen")
        case "Untagged", "VM_ALLOCATE":
            return ("Unlabelled", "Memory the program reserved directly, without saying what for")
        case "Stack":
            return ("Thread stacks", "Scratch space for each thread the program runs")
        case "JS JIT generated code", "JavaScriptCore", "JS garbage collector":
            return ("JavaScript", "Objects the page's or program's JavaScript created and still holds")
        case "SQLite page cache":
            return ("Database cache", "Recently read database pages, kept for speed")
        case "page table":
            return ("Kernel bookkeeping", "What macOS needs to track this much memory")
        default:
            if c.hasPrefix("__") { return ("Code's data", "Settings and tables loaded with the program and its libraries") }
            return ("Other", "Smaller kinds of memory added together")
        }
    }

    // MARK: Report

    public struct Fact: Equatable, Sendable, Identifiable {
        public var label: String
        public var value: String
        public var id: String { label }
    }

    public struct Report: Equatable, Sendable {
        public var headline: String
        public var facts: [Fact]
        public var parts: [Part]
        /// What it most likely means. An inference, and labelled as one.
        public var likely: String
        public var steps: [String]
    }

    /// `cpu`: percent of one core now. `started`: when the process started.
    public static func report(name: String, pid: Int32, role: Role, footprint f: Footprint?, rssBytes: UInt64,
                              cpu: Double, started: Date?, folder: String, now: Date = Date()) -> Report {
        let gb = ReportDocument.bytes
        let total = f?.total ?? rssBytes
        var facts = [Fact(label: "Process", value: "\(name), PID \(pid)"),
                     Fact(label: "What it is", value: role.label.prefix(1).uppercased() + role.label.dropFirst())]
        if let started {
            let f = DateFormatter()
            f.dateFormat = Calendar.current.isDate(started, inSameDayAs: now) ? "'today at' HH:mm" : "EEE d MMM 'at' HH:mm"
            facts.append(Fact(label: "Running since", value: "\(f.string(from: started)) (\(age(now.timeIntervalSince(started))))"))
        }
        facts.append(Fact(label: "Processor now", value: cpu < 1 ? "Idle (\(Int(cpu.rounded()))%)" : "\(Int(cpu.rounded()))% of one core"))
        if let f {
            let inRAM = f.total > f.away ? f.total - f.away : 0
            facts.append(Fact(label: "Memory", value: "\(gb(f.total)): \(gb(inRAM)) in RAM, \(gb(f.away)) compressed or in swap"))
            if f.peak > f.total + (64 << 20) { facts.append(Fact(label: "Highest so far", value: gb(f.peak))) }
        } else {
            facts.append(Fact(label: "Memory", value: "\(gb(total)) in RAM (the split needs a process of your own)"))
        }
        if !folder.isEmpty, case .script = role { facts.append(Fact(label: "Started in", value: folder)) }

        let parts = f.map { top($0.parts) } ?? []
        let lead = parts.first
        let leadShare = lead.map { Double($0.bytes) / Double(max(total, 1)) } ?? 0
        var headline = "\(gb(total)) in \(role.label)"
        if let lead, leadShare >= 0.5 { headline += ", \(Int(leadShare * 100))% of it \(lead.name == "JavaScript" ? lead.name : lead.name.lowercased())" }
        headline += "."

        let idle = cpu < 1
        let old = started.map { now.timeIntervalSince($0) >= 86_400 } ?? false
        let mostlyAway = f.map { Double($0.away) >= Double($0.total) * 0.6 } ?? false
        var likely: String
        switch (lead?.name, role) {
        case ("JavaScript", _) where role.isChrome || role.usesV8:
            likely = "Most of it is JavaScript memory. That usually means a web app left open for a long time that keeps building up data (chat, mail, dashboards, endless feeds), or one that leaks: holds on to data it no longer needs."
        case ("Graphics", _):
            likely = "Most of it is graphics: pictures of windows, video or images ready for the screen. Big or many windows, video and screen sharing raise it."
        case ("Page content", _), ("Page structure", _):
            likely = "Most of it is the page itself: a very long page, many images, or a page that keeps adding content as you scroll."
        default:
            likely = "Most of it is the program's own working data."
        }
        if idle && (old || mostlyAway) {
            likely += " It is idle now but still holding the memory\(mostlyAway ? ", and macOS has already compressed or swapped most of it because nothing is using it" : "")."
        }
        likely += " This is a reading of the memory types, not a certainty."

        var steps: [String]
        switch role {
        case .chromeTab:
            steps = ["In Chrome, open Window > Task Manager (the button below does it).",
                     "Sort by Memory footprint. The top row, about \(gb(total)), names the tab. Process ID \(pid) is this one.",
                     "Select it and click End process. The tab goes blank and reloads fresh when you click it; anything unsaved on that page is lost."]
        case .chromeExtension:
            steps = ["In Chrome, open Window > Task Manager. Rows starting with Extension: name each add-on; Process ID \(pid) is this one.",
                     "If you do not need it, turn it off in Chrome's Extensions page (button below). Company-installed ones cannot be turned off.",
                     "If you need it, End process in Task Manager restarts it with its memory freed."]
        case .chromeGraphics:
            steps = ["Close tabs playing video or with heavy animation, and stop screen sharing if any.",
                     "Still high: in Chrome's Task Manager, End process on GPU Process. Chrome redraws its windows in a second; nothing is lost."]
        case .chromeService, .chromeUI:
            steps = ["Usually small and harmless. If it stays large, quit and reopen Chrome: tabs come back."]
        case .chrome:
            steps = ["Quit and reopen Chrome. It reopens your tabs (Settings > On start-up > Continue where you left off).",
                     "Many windows and tabs keep this part large; Settings > Performance > Memory Saver unloads tabs you are not using."]
        case .script(_, let what):
            steps = ["This is \(what)\(folder.isEmpty ? "" : ", started in \(folder)"). If you did not mean to leave it running, quit it: its memory comes straight back.",
                     "If it is yours and should not need this much, it is holding on to data: look for something that keeps adding to a list, cache or buffer without clearing it."]
        case .app(let n):
            steps = ["Save your work in \(n), then quit and reopen it: all of this comes back.",
                     "If it climbs again every day, check for an update: leaks are bugs and get fixed."]
        }
        return Report(headline: headline, facts: facts, parts: parts, likely: likely, steps: steps)
    }

    /// The largest five, the rest as one "Other".
    static func top(_ parts: [Part]) -> [Part] {
        let sorted = parts.sorted { $0.bytes > $1.bytes }
        guard sorted.count > 5 else { return sorted }
        let head = Array(sorted.filter { $0.name != "Other" }.prefix(4))
        let rest = sorted.filter { p in !head.contains { $0.name == p.name } }
        let other = rest.reduce(Part(name: "Other", what: "Smaller kinds of memory added together", bytes: 0, away: 0)) {
            Part(name: $0.name, what: $0.what, bytes: $0.bytes + $1.bytes, away: $0.away + $1.away)
        }
        return head + [other]
    }

    static func age(_ s: TimeInterval) -> String {
        if s >= 2 * 86_400 { return "\(Int(s / 86_400)) days" }
        if s >= 3600 { return "\(Int(s / 3600)) hours" }
        return "\(max(Int(s / 60), 1)) minutes"
    }
}
