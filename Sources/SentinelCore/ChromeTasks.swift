import Foundation

/// Rows read from Chrome's own Task Manager (Window > Task Manager), which is the only place
/// Chrome says which tab or add-on each of its processes serves. Parsing only, so it is tested
/// with rows as Chrome shows them; the reading is done in the app, through Accessibility.
public enum ChromeTasks {
    public enum Kind: String, Sendable {
        case tab, addOn, subframe, app, other
    }

    /// One row: "Tab: DStv - Watch Live", "141 MB", "0.0", "0", "93241".
    public struct Task: Equatable, Sendable {
        public var kind: Kind
        public var title: String
        public var pid: Int32
        /// Chrome's figure; nil when it showed "–" (not measured yet).
        public var bytes: UInt64?
        public var cpu: Double?
        public init(kind: Kind, title: String, pid: Int32, bytes: UInt64?, cpu: Double?) {
            self.kind = kind
            self.title = title
            self.pid = pid
            self.bytes = bytes
            self.cpu = cpu
        }
    }

    /// One process and everything Chrome says it serves, largest first in `heavy`.
    public struct Heavy: Equatable, Sendable, Identifiable {
        public var pid: Int32
        public var kind: Kind
        /// The tabs (or add-on, or frame) it serves.
        public var titles: [String]
        public var bytes: UInt64
        public var cpu: Double?
        /// The Chrome it belongs to (its main process), when more than one is running.
        public var browser: Int32 = 0
        public var id: Int32 { pid }
        public init(pid: Int32, kind: Kind, titles: [String], bytes: UInt64, cpu: Double?, browser: Int32 = 0) {
            self.browser = browser
            self.pid = pid
            self.kind = kind
            self.titles = titles
            self.bytes = bytes
            self.cpu = cpu
        }
    }

    /// Worth closing at this size.
    public static let heavyBytes: UInt64 = 1 << 30
    public static let largeBytes: UInt64 = 500 << 20

    /// Rows as cell texts; the header row and rows without a process id are skipped.
    /// Tabs sharing a process (several tabs of one site) come as one row with the figures,
    /// then a row per other tab with only its name: those get the process of the row above.
    public static func parse(rows: [[String]]) -> [Task] {
        var last: Int32?
        return rows.compactMap { cells in
            guard cells.count >= 2, let label = cells.first, !label.isEmpty, !label.hasPrefix("Column ") else { return nil }
            let (kind, title) = kind(label)
            guard let pidText = cells.last, let pid = Int32(pidText.trimmingCharacters(in: .whitespaces)) else {
                let empty = cells.dropFirst().allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
                guard empty, let last else { return nil }
                return Task(kind: kind, title: title, pid: last, bytes: nil, cpu: nil)
            }
            last = pid
            return Task(kind: kind, title: title, pid: pid,
                        bytes: cells.count > 2 ? bytes(cells[1]) : nil,
                        cpu: cells.count > 3 ? number(cells[2]) : nil)
        }
    }

    /// One tab as Chrome's tab strip names it to Accessibility: "DStv – Crashed",
    /// "Example - Memory usage - 21.0 MB", "News - Audio playing".
    public struct StripTab: Equatable, Sendable {
        public var title: String
        public var crashed = false
        public var asleep = false
        public var audio = false
        /// Chrome's own figure, when its hover cards show memory.
        public var bytes: UInt64?
        public init(title: String, crashed: Bool = false, asleep: Bool = false, audio: Bool = false, bytes: UInt64? = nil) {
            self.title = title; self.crashed = crashed; self.asleep = asleep; self.audio = audio; self.bytes = bytes
        }
    }

    public static func stripTab(_ raw: String) -> StripTab {
        var t = StripTab(title: raw)
        var changed = true
        while changed {
            changed = false
            for sep in [" - ", " – "] {
                guard let r = t.title.range(of: sep, options: .backwards) else { continue }
                let tail = String(t.title[r.upperBound...])
                let head = String(t.title[..<r.lowerBound])
                let lower = tail.lowercased()
                // "Inactive tab - 89.4 MB freed up": asleep, and how much that gave back.
                if lower.hasSuffix(" freed up"), bytes(String(tail.dropLast(" freed up".count))) != nil {
                    t.title = head; changed = true
                } else if let b = bytes(tail), head.lowercased().hasSuffix("memory usage") {
                    t.bytes = b
                    t.title = String(head.dropLast("memory usage".count)).trimmingSuffix(sep)
                    changed = true
                } else if lower == "crashed" {
                    t.crashed = true; t.title = head; changed = true
                } else if lower == "inactive" || lower == "inactive tab" || lower == "discarded" || lower == "sleeping" {
                    t.asleep = true; t.title = head; changed = true
                } else if lower == "audio playing" || lower == "playing audio" || lower == "audio muted" {
                    t.audio = true; t.title = head; changed = true
                }
                if changed { break }
            }
        }
        return t
    }

    /// "Tab: DStv" -> (.tab, "DStv"). Chrome's own processes ("Browser", "GPU Process") are `.other`.
    public static func kind(_ label: String) -> (Kind, String) {
        let pairs: [(String, Kind)] = [("Tab: ", .tab), ("Incognito Tab: ", .tab), ("Pinned Tab: ", .tab),
                                       ("Extension: ", .addOn), ("Incognito Extension: ", .addOn), ("Background Page: ", .addOn),
                                       ("Subframe: ", .subframe), ("App: ", .app), ("Incognito App: ", .app)]
        for (prefix, k) in pairs where label.hasPrefix(prefix) { return (k, String(label.dropFirst(prefix.count))) }
        return (.other, label)
    }

    /// "141 MB", "1,73 GB", "980 K", "1.2 GB" -> bytes. nil for "–" or anything else.
    public static func bytes(_ s: String) -> UInt64? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: " ")
        guard parts.count == 2, let v = number(String(parts[0])) else { return nil }
        let unit = parts[1].uppercased()
        let scale: Double
        switch unit {
        case "B": scale = 1
        case "K", "KB", "KIB": scale = 1024
        case "M", "MB", "MIB": scale = 1_048_576
        case "G", "GB", "GIB": scale = 1_073_741_824
        default: return nil
        }
        return UInt64(v * scale)
    }

    /// "0.0", "12,5", "1 234.5" (thousands spaces) -> Double.
    static func number(_ s: String) -> Double? {
        var t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{a0}", with: "").replacingOccurrences(of: " ", with: "")
        // One comma and no dot is a decimal comma; with a dot, commas group thousands.
        if t.contains(",") { t = t.contains(".") ? t.replacingOccurrences(of: ",", with: "") : t.replacingOccurrences(of: ",", with: ".") }
        return Double(t)
    }

    /// Groups rows by process. `footprint` is this Mac's own measure of each process (the same
    /// as the rest of System Sentinel); Chrome's figure is used where it has none.
    /// Chrome's own processes (`.other`) are left out: closing a tab cannot free them.
    public static func heavy(_ tasks: [Task], footprint: (Int32) -> UInt64?) -> [Heavy] {
        var order: [Int32] = []
        var byPid: [Int32: Heavy] = [:]
        // Chrome's own pages framed inside a tab (the New Tab page's parts) are not the person's.
        for t in tasks where t.kind != .other && !(t.kind == .subframe && (t.title.hasPrefix("chrome-untrusted://") || t.title.hasPrefix("chrome://"))) {
            if var h = byPid[t.pid] {
                if !h.titles.contains(t.title) { h.titles.append(t.title) }
                // A tab wins over the frames inside it when they share a process.
                if t.kind == .tab, h.kind != .tab { h.kind = .tab }
                h.bytes = max(h.bytes, t.bytes ?? 0)
                byPid[t.pid] = h
            } else {
                order.append(t.pid)
                byPid[t.pid] = Heavy(pid: t.pid, kind: t.kind, titles: [t.title], bytes: t.bytes ?? 0, cpu: t.cpu)
            }
        }
        return order.compactMap { pid -> Heavy? in
            guard var h = byPid[pid] else { return nil }
            if let f = footprint(pid), f > 0 { h.bytes = f }
            return h
        }
        .sorted { $0.bytes > $1.bytes }
    }

    /// Chrome's Memory Saver, from its Local State file: on or off, and how hard it works.
    public struct MemorySaver: Equatable, Sendable {
        public var on: Bool
        /// 0 Moderate, 1 Balanced, 2 Maximum; nil when Chrome uses its default (Balanced).
        public var level: Int?
        public var levelName: String {
            switch level ?? 1 {
            case 0: return "Moderate"
            case 2: return "Maximum"
            default: return "Balanced"
            }
        }
    }

    /// `performance_tuning.high_efficiency_mode.state`: 0 off, 2 on (1 was an older "on a timer").
    public static func memorySaver(localState data: Data) -> MemorySaver? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tuning = root["performance_tuning"] as? [String: Any] else { return nil }
        let state = (tuning["high_efficiency_mode"] as? [String: Any])?["state"] as? Int
        // Chrome 159 keeps how hard it works next to the switch; older ones in memory_saver_mode.
        let level = (tuning["high_efficiency_mode"] as? [String: Any])?["aggressiveness"] as? Int
            ?? (tuning["memory_saver_mode"] as? [String: Any])?["aggressiveness"] as? Int
        guard let state else { return nil }
        return MemorySaver(on: state != 0, level: level)
    }

    /// `performance_tuning.memory_saver_mode.aggressiveness` from a profile's Preferences.
    public static func memorySaverLevel(preferences data: Data) -> Int? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tuning = root["performance_tuning"] as? [String: Any] else { return nil }
        return (tuning["memory_saver_mode"] as? [String: Any])?["aggressiveness"] as? Int
    }
}

extension String {
    func trimmingSuffix(_ x: String) -> String {
        var s = self
        while s.hasSuffix(x) { s.removeLast(x.count) }
        return s.trimmingCharacters(in: .whitespaces)
    }
}
