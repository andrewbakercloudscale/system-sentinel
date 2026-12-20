import Foundation

/// One process whose memory is climbing fast: a leak or a runaway script, caught before it
/// pushes the Mac into swap (a Python process went to 4.4 GB in 2 minutes).
public struct MemoryRunaway: Sendable {
    /// How far back growth is measured.
    public static let window: TimeInterval = 180
    /// After an alert, the same process is quiet this long.
    public static let quiet: TimeInterval = 3600

    private var readings: [Int32: (path: String, points: [(at: Date, kb: Int)])] = [:]
    private var fired: [Int32: Date] = [:]

    public init() {}

    public struct Alert: Sendable {
        public let sample: ProcessSample
        /// Growth over the window, in KB.
        public let grewKB: Int
        public let seconds: TimeInterval
        /// What it holds now, in KB.
        public let nowKB: Int
    }

    /// One sample. An alert for each process that grew by `growKB` or more within the window
    /// and now holds at least `minimumKB`.
    ///
    /// `kb`: what a process holds. Pass its footprint: resident memory leaves out what macOS
    /// compressed, and a script that went from 90 GB to 315 GB in two minutes, nearly all of
    /// it compressed, barely moved its resident size and was never flagged.
    public mutating func check(_ samples: [ProcessSample], at now: Date, growKB: Int, minimumKB: Int = 2 << 20,
                               kb: (ProcessSample) -> Int = { $0.rssKB }) -> [Alert] {
        var next: [Int32: (path: String, points: [(at: Date, kb: Int)])] = [:]
        var out: [Alert] = []
        let from = now.addingTimeInterval(-Self.window)
        for s in samples {
            let held = kb(s)
            guard held > 0 else { continue }
            var r: (path: String, points: [(at: Date, kb: Int)]) = (s.path, [])
            if let old = readings[s.pid], old.path == s.path { r = old }
            r.points.removeAll { $0.at < from }
            r.points.append((now, held))
            next[s.pid] = r
            guard held >= minimumKB, let low = r.points.min(by: { $0.kb < $1.kb }) else { continue }
            let grew = held - low.kb
            guard grew >= growKB, low.at < now else { continue }
            if let f = fired[s.pid], now.timeIntervalSince(f) < Self.quiet { continue }
            fired[s.pid] = now
            out.append(Alert(sample: s, grewKB: grew, seconds: now.timeIntervalSince(low.at), nowKB: held))
        }
        readings = next
        fired = fired.filter { next[$0.key] != nil }
        return out
    }
}
