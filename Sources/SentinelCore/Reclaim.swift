import Foundation

/// Space given back on the disk: by the automatic clean-up, or by the person (Empty Trash, a quick
/// clean-up, clearing app caches, moving files to another drive). For the disk chart and its
/// "Space freed" list, so a drop in disk use says what caused it and who started it.
public struct ReclaimEvent: Codable, Equatable, Sendable, Identifiable {
    /// Automatic: the clean-up's schedule or low free space started it. Manual: a person clicked.
    public enum Source: String, Codable, Sendable { case automatic, manual }
    public var date: Date
    public var source: Source
    /// What freed it, in words: "Emptied the Trash", "Cleaned Xcode build files".
    public var what: String
    public var bytes: UInt64
    public var id: String { "\(date.timeIntervalSince1970)-\(what)" }

    public init(date: Date, source: Source, what: String, bytes: UInt64) {
        self.date = date; self.source = source; self.what = what; self.bytes = bytes
    }

    /// A clean-up run as an event. Run now is a person's click, so it counts as manual.
    public init(_ run: CleanupHistoryEntry) {
        let what: String
        switch run.trigger {
        case .schedule: what = "Automatic clean-up, on schedule"
        case .lowSpace: what = "Automatic clean-up, free space was low"
        case .manual: what = "Clean-up you ran (Run now)"
        }
        self.init(date: run.date, source: run.trigger == .manual ? .manual : .automatic, what: what, bytes: run.clearedBytes)
    }

    /// Clean-up runs and the person's own actions together, oldest first, from `since`. Runs that
    /// cleared nothing are left out: they did not change the disk.
    public static func merged(_ own: [ReclaimEvent], runs: [CleanupHistoryEntry], since: Date) -> [ReclaimEvent] {
        (own + runs.map(ReclaimEvent.init)).filter { $0.date >= since && $0.bytes > 0 }.sorted { $0.date < $1.date }
    }

    /// Bytes freed automatically and by hand.
    public static func totals(_ events: [ReclaimEvent]) -> (automatic: UInt64, manual: UInt64) {
        events.reduce((UInt64(0), UInt64(0))) { t, e in e.source == .automatic ? (t.0 + e.bytes, t.1) : (t.0, t.1 + e.bytes) }
    }

    /// What one action freed: what it knew it removed when it can tell (the Trash's or folder's
    /// size), else how much more room the disk has than before.
    public static func freed(known: UInt64?, before: UInt64?, after: UInt64?) -> UInt64 {
        if let k = known, k > 0 { return k }
        guard let b = before, let a = after, a > b else { return 0 }
        return a - b
    }
}

/// The person's own space-freeing actions, kept 90 days (the disk chart's longest range), newest last.
/// The automatic clean-up keeps its own history (CleanupHistory); the chart merges the two.
public final class ReclaimLog {
    public private(set) var events: [ReclaimEvent] = []
    private let url: URL?
    public static let keepDays = 90.0
    public static let limit = 500

    public init(fileURL: URL?) {
        url = fileURL
        if let u = fileURL, let d = try? Data(contentsOf: u), let e = try? JSONDecoder().decode([ReclaimEvent].self, from: d) { events = e }
    }

    /// Adds an action; under 1 MB freed is not worth a mark on the chart.
    public func add(_ e: ReclaimEvent, now: Date = Date()) {
        guard e.bytes >= 1 << 20 else { return }
        events.append(e)
        events.sort { $0.date < $1.date }
        events.removeAll { now.timeIntervalSince($0.date) > Self.keepDays * 86_400 }
        if events.count > Self.limit { events.removeFirst(events.count - Self.limit) }
        guard let u = url, let d = try? JSONEncoder().encode(events) else { return }
        Diagnostics.write(d, to: u, what: "space freed")
    }
}
