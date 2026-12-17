import Foundation

/// CPU over time per process, for the 15 minute, 1 hour and 6 hour columns and the sparklines.
///
/// Averages are energy-like: a process that ran hot for 6 minutes out of 60 shows a tenth
/// of that in the 60 minute column, so the columns answer "what has been chewing my CPU",
/// not "how hot is it when it runs". The denominator is capped at how long the app has
/// been recording, so a freshly started app does not deflate every number.
///
/// Only samples above `floor` are stored. Idle processes cost nothing, which keeps an hour
/// of history for 700 processes at a few hundred kilobytes.
public final class CPUHistory {
    public let retention: TimeInterval
    /// How often samples arrive. Settings can change it while running: each point is stored
    /// as CPU-seconds (CPU times the time since the sample before), so history recorded at
    /// the old rate keeps its weight.
    public var interval: TimeInterval
    public let floor: Double
    private var lastRecord: Date?

    private var series: [Int32: [(Date, Double)]] = [:]
    private var paths: [Int32: String] = [:]
    private var totals: [(Date, Double)] = []
    private var started: Date?

    public init(retention: TimeInterval = 6 * 3600, interval: TimeInterval = 5, floor: Double = 0.1) {
        self.retention = retention
        self.interval = interval
        self.floor = floor
    }

    public func record(_ samples: [ProcessSample], at now: Date) {
        if started == nil { started = now }
        // A gap (sleep, a stalled sample) counts as at most three samples, not as hours of load.
        let step = lastRecord.map { min(max(now.timeIntervalSince($0), 0), interval * 3) } ?? interval
        lastRecord = now
        let cutoff = now.addingTimeInterval(-retention)
        var total = 0.0
        var live: Set<Int32> = []
        for s in samples {
            live.insert(s.pid)
            total += s.cpu
            guard s.cpu >= floor else { continue }
            series[s.pid, default: []].append((now, s.cpu * step))
            paths[s.pid] = s.path
        }
        totals.append((now, total))
        if let i = totals.firstIndex(where: { $0.0 >= cutoff }), i > 0 { totals.removeFirst(i) }
        for pid in Array(series.keys) {
            // A dead pid is dropped, so a reused pid does not inherit its history.
            guard live.contains(pid), let first = series[pid]?.first else { series[pid] = nil; continue }
            // Points are in time order, so the expired ones are a prefix. Trimmed in place, and
            // only when there is something to trim: copying every pid's 6 hours each tick
            // churned megabytes of memory every 5 s.
            if first.0 >= cutoff { continue }
            if let i = series[pid]!.firstIndex(where: { $0.0 >= cutoff }) { series[pid]!.removeFirst(i) } else { series[pid] = nil }
        }
        paths = paths.filter { series[$0.key] != nil }
    }

    /// Mean CPU of `pid` over the last `window` seconds, treating unrecorded samples as 0.
    public func average(_ pid: Int32, over window: TimeInterval, at now: Date) -> Double {
        let span = effectiveSpan(window, now)
        guard span > 0, let points = series[pid] else { return 0 }
        let since = now.addingTimeInterval(-window)
        let sum = points.reduce(0.0) { $0 + ($1.0 > since ? $1.1 : 0) }
        return sum / span
    }

    /// Mean total CPU across all processes over the window.
    public func totalAverage(over window: TimeInterval, at now: Date) -> Double {
        let since = now.addingTimeInterval(-window)
        let pts = totals.filter { $0.0 > since }
        guard !pts.isEmpty else { return 0 }
        return pts.reduce(0.0) { $0 + $1.1 } / Double(pts.count)
    }

    /// The last `buckets` buckets over `window`, each the mean of its samples, for a sparkline.
    public func sparkline(_ pid: Int32?, over window: TimeInterval, buckets: Int, at now: Date) -> [Double] {
        let points = pid.map { series[$0] ?? [] } ?? totals
        let width = window / Double(buckets)
        // Process points are CPU-seconds, averaged over the bucket's time; the totals are
        // plain CPU, one per sample, averaged over the samples in the bucket.
        var sums = [Double](repeating: 0, count: buckets)
        var counts = [Int](repeating: 0, count: buckets)
        let start = now.addingTimeInterval(-window)
        for (t, v) in points where t > start {
            let i = min(Int(t.timeIntervalSince(start) / width), buckets - 1)
            sums[i] += v
            counts[i] += 1
        }
        if pid == nil { return zip(sums, counts).map { $1 > 0 ? $0 / Double($1) : 0 } }
        return sums.map { $0 / max(width, interval) }
    }

    /// Per-bucket CPU over `window`, summed per `key(path)`, for a stacked chart. Processes
    /// that have exited are gone from here; the caller shows the rest of `sparkline(nil)`
    /// as "Other".
    public func stacked(over window: TimeInterval, buckets: Int, at now: Date, key: (String) -> String) -> [String: [Double]] {
        var out: [String: [Double]] = [:]
        for pid in series.keys {
            guard let path = paths[pid] else { continue }
            let line = sparkline(pid, over: window, buckets: buckets, at: now)
            let k = key(path)
            if let existing = out[k] {
                out[k] = zip(existing, line).map { $0 + $1 }
            } else {
                out[k] = line
            }
        }
        return out
    }

    /// How much history there is, so the UI can say "15 min (4 min so far)".
    public func recorded(at now: Date) -> TimeInterval {
        started.map { now.timeIntervalSince($0) + interval } ?? 0
    }

    private func effectiveSpan(_ window: TimeInterval, _ now: Date) -> TimeInterval {
        min(window, recorded(at: now))
    }
}

/// Which app a process belongs to, for icons and the grouped view.
public enum AppIdentity {
    /// The OUTERMOST .app bundle in the path, so Chrome's renderer helpers, nested three
    /// bundles deep, belong to Google Chrome.app. nil for a bare binary (/usr/libexec/...).
    public static func bundlePath(of path: String) -> String? {
        if let r = path.range(of: ".app/") { return String(path[..<r.lowerBound]) + ".app" }
        return path.hasSuffix(".app") ? path : nil
    }

    /// The name to group and show under: the app's name, else the binary's.
    public static func appName(of path: String) -> String {
        if let b = bundlePath(of: path) {
            return ((b as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        return (path as NSString).lastPathComponent
    }

    /// The grouping key: the bundle when there is one, else the executable.
    public static func groupKey(of path: String) -> String {
        bundlePath(of: path) ?? path
    }

    /// A language runtime (Python, node, ruby…): what it runs is the program, not the
    /// runtime, and its folder says nothing (Xcode's Python lives inside Xcode.app).
    public static func isInterpreter(_ path: String) -> Bool {
        let n = (path as NSString).lastPathComponent.lowercased()
        return n.hasPrefix("python") || ["node", "ruby", "perl", "php", "bun", "deno", "java", "uvicorn", "gunicorn"].contains(n)
    }

    /// The group key for an interpreter process, from its command line: "job:sg_console.py serve".
    /// nil when the arguments are unreadable or it is a multiprocessing worker (it goes with its parent).
    public static func jobKey(args: [String]) -> String? {
        guard args.count > 1 else { return nil }
        let what = ProcessDetail.describe(args)
        guard what != "worker (multiprocessing)", what != "unknown", what != "inline code" else { return nil }
        return "job:" + what
    }

    /// The launchd job whose ProgramArguments start this command line: the script (or
    /// module) after the interpreter must match. `agents` is label to ProgramArguments.
    public static func launchLabel(args: [String], agents: [String: [String]]) -> String? {
        guard args.count > 1 else { return nil }
        let mine = Array(args.dropFirst())
        for (label, prog) in agents.sorted(by: { $0.key < $1.key }) where prog.count > 1 {
            if Array(prog.dropFirst().prefix(mine.count)) == Array(mine.prefix(prog.count - 1)) { return label }
        }
        return nil
    }

    /// A system binary rather than something the owner installed.
    public static func isSystem(_ path: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/usr/bin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
            || !path.hasPrefix("/")
    }
}
