import Foundation

/// Plain-English notes on the processes people most often find chewing their CPU and do
/// not recognise. The question is never "what is this binary" but "should I worry, and
/// what do I do", so every entry answers that.
public enum ProcessGuide {
    public enum Verdict: String, Sendable {
        /// Normal background work that finishes on its own.
        case wait
        /// Fine to quit or kill; it comes back when needed.
        case safe
        /// Do not kill: the Mac depends on it.
        case avoid
        /// Something you started; your call.
        case yours
    }

    public struct Note: Equatable, Sendable {
        public let headline: String
        public let detail: String
        public let verdict: Verdict
    }

    public static func note(for name: String) -> Note? {
        if name.hasPrefix("mdworker") { return notes["mdworker"] }
        if name.hasPrefix("Google Chrome Helper") { return notes["Google Chrome Helper"] }
        if name.hasPrefix("com.apple.WebKit.WebContent") { return notes["com.apple.WebKit.WebContent"] }
        if name.hasPrefix("com.apple.WebKit.Networking") { return notes["com.apple.WebKit.Networking"] }
        if name.hasPrefix("com.apple.WebKit.GPU") { return notes["com.apple.WebKit.GPU"] }
        return notes[name] ?? notes[(name as NSString).lastPathComponent]
    }

    /// What a process is, in a sentence or two: the note when there is one, otherwise what
    /// its location says about it (part of macOS, part of an app, a tool you installed).
    public static func about(name: String, path: String) -> String {
        let exe = (path as NSString).lastPathComponent
        if let n = note(for: name) ?? note(for: exe) { return "\(n.headline). \(n.detail)" }
        let p = path.hasPrefix("/") ? path : ""
        if let dext = p.range(of: ".dext/") {
            let driver = (String(p[..<dext.lowerBound]) as NSString).lastPathComponent
            return "A hardware driver that is part of macOS (\(driver)). It runs a chip or device inside or attached to your Mac; its power use follows how busy that hardware is. It cannot be quit."
        }
        if let xpc = p.range(of: ".xpc/") {
            let before = String(p[..<xpc.lowerBound])
            let owner = before.components(separatedBy: "/").last(where: { $0.hasSuffix(".app") || $0.hasSuffix(".framework") })
                .map { ($0 as NSString).deletingPathExtension } ?? (before as NSString).lastPathComponent
            return p.hasPrefix("/System/")
                ? "A background helper of \(owner), part of macOS. Apps call on it for work; it starts and stops by itself."
                : "A background helper of \(owner). It does work for that app and stops when the app quits."
        }
        if let app = p.range(of: ".app/") {
            let bundle = (String(p[..<app.lowerBound]) as NSString).lastPathComponent
            let system = p.hasPrefix("/System/")
            return system
                ? "A helper inside \(bundle), part of macOS. It does work for that app in the background."
                : "A helper inside the \(bundle) app. It does work for that app; quitting the app stops it."
        }
        if p.hasPrefix("/System/") || p.hasPrefix("/usr/libexec/") || p.hasPrefix("/usr/sbin/") || p.hasPrefix("/usr/bin/") || p.hasPrefix("/sbin/") {
            return "Part of macOS (it lives in \((p as NSString).deletingLastPathComponent)). Apple background services like this usually finish their job and settle; killing one rarely helps, as launchd restarts it."
        }
        if p.hasPrefix("/opt/homebrew/") || p.hasPrefix("/usr/local/") {
            return "A command-line tool you installed (Homebrew or similar), at \(p). Something you or a script started runs it."
        }
        if p.contains("/Library/") {
            return "A background service an installed app added, at \(p). The app that installed it controls it; see Settings, then Rules, under Starts by itself."
        }
        return p.isEmpty
            ? "System Sentinel has no notes on \(name) yet. Explain asks for a full answer."
            : "A program at \(p). System Sentinel has no notes on it yet; Explain asks for a full answer."
    }

    static let notes: [String: Note] = {
        let spotlight = Note(
            headline: "Spotlight is indexing",
            detail: "Spotlight reads new and changed files so search can find them. It spikes after a macOS update, a big download or a new disk, and settles once it catches up.",
            verdict: .wait)
        return [
            "mds": spotlight, "mds_stores": spotlight, "mdworker": spotlight, "corespotlightd": Note(
                headline: "Spotlight is indexing app content",
                detail: "Indexes what apps (Mail, Notes, Messages) hand to Spotlight. Busy after big syncs; settles by itself.",
                verdict: .wait),
            "mediaanalysisd": Note(
                headline: "Photos is analysing your library",
                detail: "Finds faces, scenes and text in photos and videos. It runs while the Mac is idle and plugged in, and stops when the library is done. Killing it only postpones the work.",
                verdict: .wait),
            "photoanalysisd": Note(
                headline: "Photos is building People and Memories",
                detail: "Runs after imports or a Photos upgrade and finishes on its own. Leaving Photos closed and the Mac on power lets it finish sooner.",
                verdict: .wait),
            "knowledgeconstructiond": Note(
                headline: "macOS is building its on-device knowledge",
                detail: "Feeds Siri, Spotlight suggestions and Apple Intelligence from your mail, messages and calendar. Heavy after updates; it calms down within hours.",
                verdict: .wait),
            "kernel_task": Note(
                headline: "Your Mac is cooling itself",
                detail: "macOS reserves CPU time under kernel_task to slow everything else down when it is too hot. It is a symptom, not a culprit: find what else is busy, check airflow, unplug a warm charger.",
                verdict: .avoid),
            "WindowServer": Note(
                headline: "Drawing everything on your screens",
                detail: "It composites every window on every display. It rises with screen capture (screenshot tools, screen sharing, AI computer-use agents that take screenshots), scaled resolutions on external displays, high refresh rates, transparency and animated content. Killing it logs you out at once.",
                verdict: .avoid),
            "com.apple.WebKit.WebContent": Note(
                headline: "A web page or web view",
                detail: "Each Safari tab, and each app window that shows web content (Mail, help pages, many apps), runs in one of these. Lots of them, or a busy one, means a heavy page: close tabs or reload the one that is busy.",
                verdict: .safe),
            "com.apple.WebKit.Networking": Note(
                headline: "Network traffic for Safari and web views",
                detail: "Downloads pages, images and files for Safari and apps that show web content. Busy while something is loading or downloading.",
                verdict: .wait),
            "com.apple.WebKit.GPU": Note(
                headline: "Graphics and video for Safari and web views",
                detail: "Draws pages and plays video for Safari and web views. Rises with video, animation and many open tabs.",
                verdict: .safe),
            "com.apple.StreamingUnzipService": Note(
                headline: "Unpacking a download or install",
                detail: "Expands app installs and updates (App Store, macOS updates, installers) as they download. Busy only while something installs; it stops by itself.",
                verdict: .wait),
            "backupd": Note(
                headline: "Time Machine is backing up",
                detail: "Busy while a backup runs, especially the first one. Finishes on its own.",
                verdict: .wait),
            "softwareupdated": Note(
                headline: "macOS is preparing an update",
                detail: "Downloading or unpacking an update. It settles once the update is staged.",
                verdict: .wait),
            "cloudd": Note(
                headline: "iCloud is syncing",
                detail: "Uploads and downloads iCloud data. Busy after adding many files or signing in on a new Mac.",
                verdict: .wait),
            "bird": Note(
                headline: "iCloud Drive is syncing",
                detail: "Keeps iCloud Drive files in step. A large folder change keeps it busy for a while.",
                verdict: .wait),
            "fileproviderd": Note(
                headline: "Cloud files are syncing",
                detail: "Serves iCloud Drive, Dropbox, OneDrive and Google Drive files to Finder. Busy during big syncs.",
                verdict: .wait),
            "trustd": Note(
                headline: "Checking certificates",
                detail: "Verifies security certificates for apps and websites. Brief spikes are normal.",
                verdict: .wait),
            "syspolicyd": Note(
                headline: "Gatekeeper is checking an app",
                detail: "Scans apps the first time they open, so a new or updated app can keep it busy briefly.",
                verdict: .wait),
            "XprotectService": Note(
                headline: "Scanning for malware",
                detail: "Apple's built-in malware scan. Short bursts after downloads and updates are normal.",
                verdict: .wait),
            "PerfPowerServices": Note(
                headline: "Energy logging",
                detail: "Records battery and energy use. It occasionally gets stuck at high CPU for hours; killing it as admin is safe, launchd restarts it.",
                verdict: .safe),
            "nsurlsessiond": Note(
                headline: "Background downloads",
                detail: "Downloads for apps while they are in the background (updates, podcasts, iCloud).",
                verdict: .wait),
            "photolibraryd": Note(
                headline: "Photos library service",
                detail: "Reads and writes the Photos library. Busy during imports and iCloud Photos syncs.",
                verdict: .wait),
            "ReportCrash": Note(
                headline: "Something crashed",
                detail: "Writing a crash report. If it keeps coming back, an app is crashing repeatedly; check Console > Crash Reports.",
                verdict: .wait),
            "com.apple.Virtualization.VirtualMachine": Note(
                headline: "A virtual machine",
                detail: "CPU used inside a VM (Docker, Rancher Desktop, UTM, Parallels). Look at the containers or guest OS, not the Mac.",
                verdict: .yours),
            "screencaptureui": Note(
                headline: "Screenshot or recording tools",
                detail: "The screenshot toolbar and recording overlay. Busy while recording the screen.",
                verdict: .safe),
            "screencapture": Note(
                headline: "Taking a screenshot or recording",
                detail: "Busy while a screen recording runs. Stopping the recording stops it.",
                verdict: .safe),
            "Google Chrome Helper": Note(
                headline: "Chrome tabs and extensions",
                detail: "Chrome runs each site and extension in its own helper. Chrome's Task Manager (Window menu) shows which tab is which.",
                verdict: .yours),
            "claude": Note(
                headline: "A Claude Code session",
                detail: "Each terminal running Claude Code is one process. Several idle sessions add up.",
                verdict: .yours),
            "node": Note(
                headline: "A Node.js program",
                detail: "Dev servers, build tools, language servers and many CLIs run on Node.",
                verdict: .yours),
            "swift-frontend": Note(headline: "Compiling Swift", detail: "Xcode or swift build is compiling. Stops when the build ends.", verdict: .yours),
            "clang": Note(headline: "Compiling C or Objective-C", detail: "A build is running. Stops when it ends.", verdict: .yours),
            "coreaudiod": Note(headline: "Sound", detail: "Mixes all audio. High CPU usually means an audio app or plug-in is busy.", verdict: .avoid),
            "suggestd": Note(headline: "Siri Suggestions", detail: "Scans mail and messages for contacts and events to suggest. Settles on its own.", verdict: .wait),
            "tccd": Note(headline: "Privacy permissions", detail: "Answers apps asking for camera, screen, files and automation access. A busy tccd means some app is asking very often.", verdict: .wait),
            "log": Note(headline: "Reading the system log", detail: "Apple's log tool (/usr/bin/log), run by a script, an IT tool or a support command to read or follow the system log (log show, log stream). Filtering every log message costs CPU while it runs. Safe to stop: it only reads; whatever started it may run it again.", verdict: .safe),
            "logd": Note(headline: "System logging", detail: "Busy when some process logs heavily. Find the noisy process rather than logd.", verdict: .avoid),
            "lsd": Note(headline: "Launch Services", detail: "Keeps the list of which app opens which file type and link. It works after you install, update or move apps, and when an app asks it to open files often. Settles on its own; killing it just restarts it.", verdict: .wait),
            "cfprefsd": Note(headline: "Preferences", detail: "Reads and writes app settings. A busy cfprefsd means an app is writing settings in a loop.", verdict: .avoid),
            "ZscalerService": Note(headline: "Zscaler network security", detail: "Your company's security agent inspects network traffic. Heavy browsing or downloads raise it. Managed by IT.", verdict: .avoid),
        ]
    }()
}

/// One observation for the Overview: what is going on and what to do about it.
public struct Insight: Equatable, Sendable, Identifiable {
    public enum Tone: Int, Sendable, Comparable {
        case good, info, warning, critical
        public static func < (a: Tone, b: Tone) -> Bool { a.rawValue < b.rawValue }
    }

    public let id: String
    public let tone: Tone
    /// An SF Symbol name.
    public let symbol: String
    public let title: String
    public var detail: String
    /// What the process at the heart of it is, for insights about one process.
    public var about: String?
    /// The longer explanation shown when the insight is expanded.
    public var why: String?
    /// What to do, in order.
    public var steps: [String] = []
    /// The processes involved, each with what it is and who started it.
    public var related: [Related] = []

    public struct Related: Equatable, Sendable, Identifiable {
        public let sample: ProcessSample
        public let about: String?
        public let parent: String?
        /// Set where the insight is about memory: the row shows this, not CPU.
        public var memoryBytes: UInt64?
        /// The app's name, where the row stands for a whole app rather than one process.
        public var title: String?
        /// Every process of that app, so its button quits all of them, not just this one.
        public var pids: [Int32]?
        public var id: Int32 { sample.pid }

        public init(sample: ProcessSample, about: String?, parent: String?) {
            self.sample = sample
            self.about = about
            self.parent = parent
        }
    }

    /// Is there a problem, in one sentence, shown first when expanded. `ok` colours it.
    public var verdict: (ok: Bool, text: String)? {
        get { verdictText.map { (verdictOK, $0) } }
        set { verdictText = newValue?.text; verdictOK = newValue?.ok ?? true }
    }
    private var verdictText: String?
    private var verdictOK = true
    /// Results laid out as tables, shown under the verdict.
    public var tables: [InsightTable] = []

    /// One-click fixes, shown as buttons.
    public var fixes: [FixAction] = []
    /// The processes involved get a Force kill button (the polite kill already failed).
    public var offersForceKill = false
    public var expandable: Bool { about != nil || why != nil || !steps.isEmpty || !related.isEmpty || verdictText != nil || !tables.isEmpty }

    public init(id: String, tone: Tone, symbol: String, title: String, detail: String) {
        self.id = id
        self.tone = tone
        self.symbol = symbol
        self.title = title
        self.detail = detail
    }

    public init(id: String, tone: Tone, symbol: String, title: String, detail: String, fixes: [FixAction]) {
        self.init(id: id, tone: tone, symbol: symbol, title: title, detail: detail)
        self.fixes = fixes
    }
}

/// Everything the insights look at, gathered by the app on each refresh.
public struct InsightInput: Sendable {
    public var cores: Double
    /// The latest sample.
    public var samples: [ProcessSample]
    /// Machine total, in percent of one core, averaged over 1, 15 and 60 minutes.
    public var total1m: Double
    public var total15m: Double
    public var total60m: Double
    /// 15 minute average per pid.
    public var avg15m: [Int32: Double]
    /// Minutes of history behind the 15 minute averages.
    public var recordedMinutes: Double
    /// By app, last 24 hours, heaviest first.
    public var daily: [DailyUsage.Summary]
    public var dailySampled: TimeInterval
    /// Machine total per hour over the last 24 hours, oldest first, with each hour's start.
    public var totalHourly: [Double]
    public var hourStarts: [Date]
    public var events: [HistoryEntry]
    /// ProcessInfo.ThermalState raw value: 0 nominal, 1 fair, 2 serious, 3 critical.
    public var thermal: Int
    public var lowPower: Bool
    /// pid to the name of the process that started it, for the busy ones.
    public var parents: [Int32: String] = [:]
    /// nil on a Mac without a battery.
    public var battery: BatteryStatus?
    public var blockers: [SleepBlocker] = []
    /// By app, heaviest first.
    public var energy: [EnergyRow] = []
    /// The usual machine total over the last week, in percent of one core.
    public var typicalTotal: Double?
    public var memory: MemoryStatus?
    /// Sleep over the last 24 hours.
    public var sleep: SleepReport?
    /// Charging over the last 7 days.
    public var charge: ChargeHabits?
    /// When battery health is projected to reach 80%.
    public var healthProjection: Date?
    /// Apps far above their own usual.
    public var unusual: [UnusualApp] = []
    /// Apps using the graphics chip, averaged over the last 5 minutes, heaviest first.
    public var gpuApps: [GPUApp] = []
    /// Minutes of graphics readings behind those averages.
    public var gpuMinutes: Double = 0

    public init(cores: Double, samples: [ProcessSample], total1m: Double, total15m: Double, total60m: Double,
                avg15m: [Int32: Double], recordedMinutes: Double, daily: [DailyUsage.Summary], dailySampled: TimeInterval,
                totalHourly: [Double], hourStarts: [Date], events: [HistoryEntry], thermal: Int, lowPower: Bool, parents: [Int32: String] = [:]) {
        self.parents = parents
        self.cores = cores
        self.samples = samples
        self.total1m = total1m
        self.total15m = total15m
        self.total60m = total60m
        self.avg15m = avg15m
        self.recordedMinutes = recordedMinutes
        self.daily = daily
        self.dailySampled = dailySampled
        self.totalHourly = totalHourly
        self.hourStarts = hourStarts
        self.events = events
        self.thermal = thermal
        self.lowPower = lowPower
    }
}

/// Turns numbers into sentences. Each rule earns its place by answering a question people
/// actually ask: is my Mac busy, why, is that normal, who is the worst, should I act.
public enum Insights {
    public static func generate(_ i: InsightInput, at now: Date = Date()) -> [Insight] {
        var out: [Insight] = []
        let cores = max(i.cores, 1)
        let load = i.total1m / cores

        // Heat first: it changes how every other number should be read.
        switch i.thermal {
        case 3: out.append(Insight(id: "thermal", tone: .critical, symbol: "thermometer.sun.fill",
                                   title: "Your Mac is overheating and heavily throttled",
                                   detail: "macOS is slowing everything down to cool off. Close the busiest apps below and give it airflow."))
        case 2: out.append(Insight(id: "thermal", tone: .warning, symbol: "thermometer.high",
                                   title: "Your Mac is hot and throttling",
                                   detail: "Performance is reduced until it cools. The heaviest processes below are the ones to stop."))
        case 1: out.append(Insight(id: "thermal", tone: .info, symbol: "thermometer.medium",
                                   title: "Running warm",
                                   detail: "Not throttling yet. Fans may be audible."))
        default: break
        }
        if i.lowPower {
            out.append(Insight(id: "lowpower", tone: .info, symbol: "leaf.fill", title: "Low Power Mode is on",
                               detail: "The CPU runs slower to save energy, so the same work shows as higher CPU."))
        }

        // Busy right now, and is that unusual?
        if load >= 70 {
            out.append(Insight(id: "busy", tone: .critical, symbol: "flame.fill",
                               title: "The Mac is \(Int(load))% busy, across all \(Int(cores)) cores",
                               detail: "Your Mac is close to flat out. Apps will feel slow until this drops."))
        } else if i.recordedMinutes >= 10, i.total60m > 0, i.total1m >= 2 * i.total60m, load >= 25 {
            out.append(Insight(id: "spike", tone: .warning, symbol: "chart.line.uptrend.xyaxis",
                               title: "Busier than usual",
                               detail: "Using \(fmtCores(i.total1m, cores: cores)) right now, \(String(format: "%.1f", i.total1m / i.total60m))x your average over the last hour."))
        } else if load < 10 {
            out.append(Insight(id: "quiet", tone: .good, symbol: "checkmark.seal.fill",
                               title: "All quiet",
                               detail: "Only \(fmtCores(i.total1m, cores: cores)) in use. Nothing needs attention."))
        }

        // Sustained hogs: hot for the whole last 15 minutes, not a passing spike.
        if i.recordedMinutes >= 5 {
            let hogs = i.samples
                .compactMap { s -> (ProcessSample, Double)? in
                    guard let a = i.avg15m[s.pid], a >= 50 else { return nil }
                    return (s, a)
                }
                .sorted { $0.1 > $1.1 }
            for (s, a) in hogs.prefix(2) {
                let span = i.recordedMinutes >= 15 ? "15 minutes" : "\(Int(i.recordedMinutes)) minutes"
                let why = ProcessGuide.note(for: s.name).map { " \($0.headline)." } ?? ""
                out.append(Insight(id: "hog-\(s.pid)", tone: a >= 100 ? .critical : .warning, symbol: "tortoise.fill",
                                   title: "\(s.displayName) has averaged \(CPUScale.text(a, cores: cores)) of the Mac for \(span)",
                                   detail: "That is sustained, not a spike.\(why)"))
            }
        }

        // Explain the unfamiliar: a busy process whose name means nothing to most people.
        let explained = Set(out.compactMap { $0.id.hasPrefix("hog-") ? $0.id : nil })
        for s in i.samples.sorted(by: { $0.cpu > $1.cpu }).prefix(8) where s.cpu >= 20 {
            guard !explained.contains("hog-\(s.pid)"), s.name != "WindowServer", let n = ProcessGuide.note(for: s.name),
                  n.verdict != .yours else { continue }
            out.append(Insight(id: "why-\(s.name)", tone: .info, symbol: "questionmark.bubble.fill",
                               title: "\(s.name) (\(CPUScale.text(s.cpu, cores: cores))): \(n.headline)",
                               detail: n.detail))
            if out.filter({ $0.id.hasPrefix("why-") }).count >= 2 { break }
        }

        // WindowServer is busy because something keeps capturing the screen.
        let capturers: Set<String> = ["screencapture", "screencaptureui", "replayd", "SkyComputerUseService",
                                      "Codex Computer Use", "ScreenSharingAgent", "screensharingd"]
        if let ws = i.samples.first(where: { $0.name == "WindowServer" }), ws.cpu >= 20 {
            let capturing = i.samples.filter { capturers.contains($0.name) && $0.cpu >= 0.5 }
            let active = Set(capturing.map(\.name)).sorted()
            if !active.isEmpty {
                // What the captures cost in all: WindowServer plus the capturers themselves.
                let cost = ws.cpu + capturing.reduce(0) { $0 + $1.cpu }
                let costly = cost >= Self.captureWarnAt * cores
                let who = active.joined(separator: ", ")
                let agent = active.contains("SkyComputerUseService") ? "ChatGPT" : active.contains("Codex Computer Use") ? "Codex" : nil
                out.append(Insight(id: "ws-capture", tone: costly ? .warning : .info, symbol: "camera.viewfinder",
                                   title: costly
                                       ? "Screen capture is costing \(CPUScale.text(cost, cores: cores)) of the Mac"
                                       : "Screen capture by \(agent ?? who) costs \(CPUScale.text(cost, cores: cores)) of the Mac: fine",
                                   detail: costly
                                       ? "\(who) \(active.count == 1 ? "keeps" : "keep") grabbing the screen, and each grab makes WindowServer draw a fresh frame. \(agent.map { "Quit \($0) when you are not using it, or let System Sentinel stop its screen helper when it sits idle." } ?? "Stop the recording or screen share and it drops.")"
                                       : "\(who) \(active.count == 1 ? "is" : "are") taking screenshots, which keeps WindowServer a little busy. Nothing to fix at this level\(agent.map { "; quit \($0) when you are done with it if you want it gone" } ?? "")."))
            } else {
                out.append(Insight(id: "ws", tone: .info, symbol: "display.2",
                                   title: "WindowServer is at \(CPUScale.text(ws.cpu, cores: cores)) of the Mac",
                                   detail: "Usually displays: a scaled resolution on an external monitor, 120 Hz, many open windows, transparency or animated content. Optimise turns down what can be turned down, each with an undo.",
                                   fixes: [.optimiseScreen]))
            }
        }

        // Many copies of one thing add up unnoticed.
        let byName = Dictionary(grouping: i.samples) { $0.isChromeRenderer ? "Chrome tab" : $0.name }
        if let (name, group) = byName
            .filter({ $0.value.count >= 3 })
            .max(by: { $0.value.reduce(0) { $0 + $1.cpu } < $1.value.reduce(0) { $0 + $1.cpu } }) {
            let sum = group.reduce(0) { $0 + $1.cpu }
            if sum >= 15 {
                out.append(Insight(id: "many-\(name)", tone: .info, symbol: "square.stack.3d.up.fill",
                                   title: "\(group.count) \(name) processes use \(fmtCores(sum, cores: cores)) together",
                                   detail: "No single one stands out, but together they add up. Close the ones you no longer need."))
            }
        }

        // The day so far: who dominated, when was the peak, how much is macOS itself.
        let dayTotal = i.daily.reduce(0) { $0 + $1.coreSeconds }
        if i.dailySampled >= 1800, dayTotal > 0, let top = i.daily.first {
            let share = top.coreSeconds / dayTotal * 100
            out.append(Insight(id: "top24", tone: share >= 40 ? .warning : .info, symbol: "crown.fill",
                               title: "\(top.name) used \(Int(share))% of all CPU time today",
                               detail: "\(duration(top.coreSeconds)) of CPU time over the last \(duration(i.dailySampled)) recorded, averaging \(CPUScale.text(top.average, cores: cores)) of the Mac."))
            let system = i.daily.filter { AppIdentity.isSystem($0.key) }.reduce(0) { $0 + $1.coreSeconds }
            let sysShare = system / dayTotal * 100
            out.append(Insight(id: "split", tone: .info, symbol: "applelogo",
                               title: "macOS itself: \(Int(sysShare))% of CPU time, your apps: \(100 - Int(sysShare))%",
                               detail: sysShare >= 50
                                   ? "Background system work outweighs your apps today: indexing, Photos analysis, syncing. It usually settles after a day or two."
                                   : "Most CPU time goes to the apps and tools you run."))
        }
        if let (idx, peak) = i.totalHourly.enumerated().max(by: { $0.element < $1.element }), peak > 0,
           i.hourStarts.indices.contains(idx), i.dailySampled >= 3600 {
            let start = i.hourStarts[idx]
            let label = start.formatted(date: .omitted, time: .shortened)
            out.append(Insight(id: "peakhour", tone: .info, symbol: "clock.fill",
                               title: "Busiest hour: \(label), averaging \(fmtCores(peak, cores: cores))",
                               detail: "The most CPU of any hour recorded today."))
        }

        // Repeat offenders deserve a rule rather than another notification.
        let weekAgo = now.addingTimeInterval(-7 * 86_400)
        let flagged = Dictionary(grouping: i.events.filter { $0.date > weekAgo && $0.kind == .flagged }, by: \.name)
        if let (name, list) = flagged.max(by: { $0.value.count < $1.value.count }), list.count >= 3 {
            out.append(Insight(id: "repeat-\(name)", tone: .warning, symbol: "arrow.triangle.2.circlepath",
                               title: "\(name) was flagged \(list.count) times this week",
                               detail: "Set a rule for it on the Processes tab: auto-kill if you never want it, or ignore if it is expected."))
        }
        // Only while it is still running: a failed kill of something since gone is old news.
        if let failed = i.events.last(where: { $0.kind == .killFailed && $0.date > now.addingTimeInterval(-86_400) }),
           i.samples.contains(where: { $0.path == failed.path }) {
            out.append(Insight(id: "failed-\(failed.name)", tone: .warning, symbol: "xmark.shield.fill",
                               title: "\(failed.name) survived a kill",
                               detail: "It ignored the polite stop signal. Force kill stops it for certain\(failed.name == "WindowServer" ? ", but logs you out" : ""): the process gets no chance to save or clean up."))
        }

        out += power(i, at: now)
        // "All quiet" is about CPU; it would contradict a memory, sleep or battery warning.
        if out.contains(where: { $0.tone >= .warning }) { out.removeAll { $0.id == "quiet" } }
        return out.map { enrich($0, i) }.sorted { $0.tone > $1.tone }
    }

    /// What screen-capturing processes are, in words.
    static let captureAbout: [String: String] = [
        "SkyComputerUseService": "An AI computer-use agent (Sky, now part of ChatGPT). It takes screenshots of your screen so the AI can see it, often several a second while it works.",
        "Codex Computer Use": "OpenAI Codex's computer-use helper. Screenshots the screen so Codex can see and click.",
        "replayd": "macOS's screen recording service. Busy while any app records, streams or shares the screen.",
        "screencapture": "macOS's screenshot command. A copy that keeps reappearing means some app is taking screenshots in a loop; \"started by\" shows which.",
        "screencaptureui": "The screenshot toolbar and recording overlay (Cmd-Shift-5).",
        "ScreenSharingAgent": "Screen Sharing: someone is viewing or controlling this Mac.",
        "screensharingd": "The Screen Sharing server: a remote session is connected.",
    ]

    static let captureNames = Set(captureAbout.keys)
    /// Screen capture is only worth a warning from this share of the Mac (WindowServer plus
    /// the capturers). A computer-use agent idling at a few percent is normal.
    public static let captureWarnAt = 10.0

    private static func related(_ s: ProcessSample, _ i: InsightInput, about: String? = nil) -> Insight.Related {
        Insight.Related(sample: s, about: about ?? ProcessGuide.note(for: s.name)?.headline, parent: i.parents[s.pid])
    }

    /// Adds the longer story, the processes involved and the steps to every insight.
    static func enrich(_ insight: Insight, _ i: InsightInput) -> Insight {
        var x = insight
        let byCPU = i.samples.sorted { $0.cpu > $1.cpu }
        func pid(_ prefix: String) -> Int32? { Int32(x.id.dropFirst(prefix.count)) }
        switch x.id {
        case "ws-capture":
            let ws = i.samples.filter { $0.name == "WindowServer" }
            let caps = byCPU.filter { captureNames.contains($0.name) && $0.cpu >= 0.5 }
            x.why = "WindowServer is the part of macOS that composites every window into the image on your displays. Normally it only redraws what changes. A screen capture asks it for a complete, fresh copy of the whole screen, at full Retina resolution, every time. A recorder or an AI agent doing that several times a second keeps WindowServer working even when nothing on screen is moving, and the cost grows with the number and resolution of your displays."
            x.related = ws.map { related($0, i, about: "Composites everything you see. Its CPU is the cost of the captures below.") }
                + caps.map { related($0, i, about: captureAbout[$0.name]) }
            let names = Set(caps.map(\.name))
            var steps: [String] = []
            if names.contains("SkyComputerUseService") || names.contains("Codex Computer Use") {
                steps += [
                    "Under 10% of the Mac you can leave it: the AI needs screenshots to see your screen, and the cost is small.",
                    "Quit ChatGPT (or Codex) with Cmd-Q when you are done with it. Closing its window is not enough; the helper keeps running until the app quits.",
                    "Let System Sentinel do it: Settings, \"Stop ChatGPT's screen helper when idle\" (off by default) stops it after 15 minutes without ChatGPT in front. ChatGPT starts it again the next time you use it.",
                    "To stop it for good, switch ChatGPT off in System Settings > Privacy & Security > Screen & System Audio Recording. ChatGPT asks again if you later use computer use.",
                ]
            }
            if !names.isSubset(of: ["SkyComputerUseService", "Codex Computer Use"]) {
                steps += [
                    "Stop any screen recording: look for the stop button in the menu bar, or press Cmd-Shift-5 and stop it.",
                    "End Screen Sharing or remote support sessions you no longer need.",
                    "Review System Settings > Privacy & Security > Screen & System Audio Recording and switch off apps that should not be capturing.",
                    "If screencapture keeps coming back, quit the app shown as \"started by\".",
                ]
            }
            x.steps = steps
        case "ws":
            x.related = i.samples.filter { $0.name == "WindowServer" }.map { related($0, i) }
            x.why = "WindowServer redraws whatever changes on any display. Its load scales with pixels times refresh rate: a 5K or scaled \"looks like\" resolution on an external display renders far more pixels than it shows, and 120 Hz doubles the work of 60 Hz. Transparency, blur, animated wallpapers, video and many visible windows all add to it."
            x.steps = [
                "System Settings > Accessibility > Display: turn on Reduce transparency and Reduce motion.",
                "System Settings > Displays: use the display's native (\"Default\") resolution rather than a scaled one, and 60 Hz if you do not need 120.",
                "Close or minimise windows playing video or animations, including browser tabs.",
                "Disconnect a display you are not using.",
            ]
        case "thermal":
            x.why = "When the chip gets too hot, macOS lowers its clock speed and parks work under kernel_task to slow everything down. Every app takes longer, which makes CPU figures look higher for the same work. It is a symptom of sustained load or poor cooling, not a fault in kernel_task."
            x.related = byCPU.prefix(5).map { related($0, i) }
            x.steps = [
                "Stop or quit the heaviest processes below.",
                "Put the Mac on a hard, flat surface; keep vents clear.",
                "Check Trends for what has been heavy for the last hours.",
                "If it happens at low load, have the fans and thermal paste checked.",
            ]
        case "lowpower":
            x.steps = ["Turn it off in System Settings > Battery > Low Power Mode when plugged in and you need speed."]
        case "busy", "spike":
            x.why = "Percentages here are of the whole Mac: 100% means every core is busy. Above about 70% apps start waiting for each other and the Mac feels sluggish."
            x.related = byCPU.prefix(5).map { related($0, i) }
            x.steps = ["Look at the processes below; the top one or two usually account for most of it.", "Use Explain on any you do not recognise.", "Quit or kill what you do not need, or set a rule on the Processes tab."]
        case _ where x.id.hasPrefix("hog-"):
            if let p = pid("hog-"), let s = i.samples.first(where: { $0.pid == p }) {
                x.related = [related(s, i)]
                x.about = ProcessGuide.about(name: s.name, path: s.path)
                x.why = "It has stayed busy for the whole window rather than spiking, which usually means a long job, a loop, or something stuck."
                x.steps = ["Check it is doing something you expect (a build, an export, a sync).", "If not, quit it from its app, or Kill it here.", "If it does this often, set Auto-kill or Ignore on the Processes tab."]
            }
        case _ where x.id.hasPrefix("why-"):
            let name = String(x.id.dropFirst(4))
            x.related = i.samples.filter { $0.name == name }.map { related($0, i) }
            if let n = ProcessGuide.note(for: name) {
                switch n.verdict {
                case .wait: x.steps = ["Leave it: this finishes on its own.", "Keeping the Mac plugged in and awake lets it finish sooner.", "If it is still busy after a day, use Explain for specific fixes."]
                case .safe: x.steps = ["It is safe to kill; macOS restarts it when needed.", "If it comes straight back busy, use Explain for the cause."]
                case .avoid: x.steps = ["Do not kill it; find what is making it busy instead.", "Use Explain for the usual causes."]
                case .yours: x.steps = ["Quit it from its app if you do not need it now."]
                }
            }
        case _ where x.id.hasPrefix("many-"):
            let name = String(x.id.dropFirst(5))
            x.related = byCPU.filter { (name == "Chrome tab" ? $0.isChromeRenderer : $0.name == name) }.prefix(6).map { related($0, i) }
            x.why = "Each copy is small, so none stands out in a top-10 list, but they share the same cores."
            x.steps = name == "Chrome tab"
                ? ["Close tabs you are not using; background tabs with video, ads or live dashboards cost the most.", "Chrome's Window > Task Manager shows which tab is which process."]
                : ["Close the sessions or windows you no longer need.", "Check none of them is stuck in a loop: compare their 15 minute averages on the Processes tab."]
        case "top24", "split", "peakhour":
            x.steps = ["Open Overview, then Trends, for the hour-by-hour breakdown and the full ranking."]
        case _ where x.id.hasPrefix("repeat-"):
            let name = String(x.id.dropFirst("repeat-".count))
            let path = i.events.last(where: { $0.name == name })?.path ?? name
            x.about = ProcessGuide.about(name: name, path: path)
            x.related = byCPU.filter { $0.name == name }.prefix(3).map { related($0, i) }
            switch ProcessGuide.note(for: name)?.verdict {
            case .wait?:
                x.steps = ["This is normal background work: right-click it on the Processes tab and choose Ignore so it stops alerting.",
                           "Auto-kill only postpones the work, so avoid it. Leaving the Mac plugged in and awake lets it finish sooner."]
            case .avoid?:
                x.steps = ["Do not auto-kill it: macOS depends on it. Right-click it on the Processes tab and choose Ignore.",
                           "If it stays busy, find what is making it work: Explain lists the usual causes."]
            default:
                x.steps = ["Find it on the Processes tab and right-click to set a rule.", "Auto-kill if you never want it running hot; Ignore if it is expected (for example a nightly build)."]
            }
        case _ where x.id.hasPrefix("failed-"):
            let name = String(x.id.dropFirst("failed-".count))
            x.why = "A kill first sends SIGTERM, a polite request to exit. Some processes ignore it on purpose. SIGKILL (Force kill, kill -9) cannot be ignored, but the process gets no chance to save, and stopping a core macOS process this way takes down what depends on it."
            x.about = ProcessGuide.about(name: name, path: i.events.last(where: { $0.name == name })?.path ?? name)
            x.related = byCPU.filter { $0.name == name }.prefix(3).map { related($0, i) }
            x.offersForceKill = true
            x.steps = ["Save your work in anything that depends on it.",
                       "Press Force kill below. Root and macOS processes ask for your password.",
                       "If it comes straight back, something relaunches it: Explain shows what, and the fix is to stop that."]
        default: break
        }
        x.fixes += fixes(for: x, i)
        return x
    }

    /// One-click fixes for the CPU insights; the power ones set their own.
    static func fixes(for x: Insight, _ i: InsightInput) -> [FixAction] {
        func quit(_ s: [ProcessSample]) -> [FixAction] {
            let mine = s.filter { $0.pid != getpid() && Safety.canKillManually($0) }
            guard let first = mine.first else { return [] }
            let name = AppIdentity.bundlePath(of: first.path) != nil ? AppIdentity.appName(of: first.path) : first.displayName
            return [.quit(pids: mine.map(\.pid), name: name)]
        }
        switch x.id {
        case "ws-capture": return [.openSettings(.screenRecording)]
        case "ws": return [.openSettings(.accessibilityDisplay), .openSettings(.displays)]
        case "lowpower": return [.openSettings(.battery)]
        case _ where x.id.hasPrefix("hog-"):
            return x.related.first.map { r in ProcessGuide.note(for: r.sample.name)?.verdict == .avoid ? [] : quit([r.sample]) } ?? []
        case _ where x.id.hasPrefix("many-"):
            let s = x.related.map(\.sample)
            return s.count > 1 && s.allSatisfy({ Safety.canKillManually($0) }) && s.first.map({ !$0.isChromeRenderer }) == true
                ? [.kill(pids: s.map(\.pid), label: "Stop all \(s.count)")] : []
        default: return []
        }
    }

    /// "23% of the Mac": CPU is measured per core but shown as a share of every core.
    public static func fmtCores(_ percent: Double, cores: Double = CPUScale.cores) -> String {
        CPUScale.text(percent, cores: cores) + " of the Mac"
    }

    public static func duration(_ d: TimeInterval) -> String {
        let m = Int(d) / 60
        if m >= 60 { return "\(m / 60)h \(m % 60)m" }
        return m > 0 ? "\(m)m" : "\(Int(d))s"
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}


/// A small table of results inside an insight: a title, column names and rows. A cell starting
/// with ✓ shows green, ✗ red and ! orange.
public struct InsightTable: Equatable, Sendable {
    public var title: String
    public var columns: [String]
    public var rows: [[String]]
    public init(title: String, columns: [String], rows: [[String]]) {
        self.title = title; self.columns = columns; self.rows = rows
    }

    /// Plain text, columns padded, for reports and copying.
    public var text: String {
        let all = [columns] + rows
        let widths = columns.indices.map { c in all.map { c < $0.count ? $0[c].count : 0 }.max() ?? 0 }
        func line(_ r: [String]) -> String {
            r.enumerated().map { $0.element.padding(toLength: widths[$0.offset], withPad: " ", startingAt: 0) }
                .joined(separator: "  ").trimmingCharacters(in: .whitespaces)
        }
        return ([title, line(columns), widths.map { String(repeating: "-", count: $0) }.joined(separator: "  ")] + rows.map(line))
            .joined(separator: "\n")
    }
}
