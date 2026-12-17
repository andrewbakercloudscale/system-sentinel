import Foundation

/// Every process that was heavy (a whole core at two readings in a row, or 1 GB or more) with what it ran, where
/// from and who started it, read while it was still running. A runaway script that has
/// already ended can then still be named: before, a pid at 4.4 GB that exited was just "Python".
public final class HeavyLog {
    public struct Record: Codable, Equatable, Sendable, Identifiable {
        public let pid: Int32
        public let name: String
        public let path: String
        /// The command line, cut to 300 characters; empty when it could not be read.
        public let command: String
        /// The folder it was started in, "~/…" under the home folder; empty if unknown.
        public let folder: String
        /// The program that started it, with its pid; empty for launchd.
        public let parent: String
        public let firstSeen: Date
        public var lastSeen: Date
        /// ps units: 100 is one core.
        public var peakCPU: Double
        public var peakKB: Int
        public var ended: Date?
        public var id: String { "\(pid)@\(firstSeen.timeIntervalSince1970)" }

        public init(pid: Int32, name: String, path: String, command: String, folder: String, parent: String,
                    firstSeen: Date, lastSeen: Date, peakCPU: Double, peakKB: Int, ended: Date? = nil) {
            self.pid = pid; self.name = name; self.path = path; self.command = command; self.folder = folder
            self.parent = parent; self.firstSeen = firstSeen; self.lastSeen = lastSeen
            self.peakCPU = peakCPU; self.peakKB = peakKB; self.ended = ended
        }
    }

    /// What it takes to be remembered: a whole core at two readings in a row (one busy
    /// moment is normal for anything), or 1 GB of memory at any.
    public static let cpu = 100.0
    public static let memoryKB = 1 << 20

    public private(set) var records: [Record] = []
    private let fileURL: URL?
    private let readOnly: Bool
    private let keep: TimeInterval
    private var dirty = false
    /// Busy at the last reading, not yet kept: kept if still busy at the next.
    private var pending: [Int32: String] = [:]
    private var lastSave = Date.distantPast

    public init(fileURL: URL?, keep: TimeInterval = 7 * 86_400, readOnly: Bool = false) {
        self.fileURL = fileURL
        self.keep = keep
        self.readOnly = readOnly
        if let url = fileURL, let data = try? Data(contentsOf: url),
           let r = try? JSONDecoder().decode([Record].self, from: data) {
            // One still running at the last quit carries on if its pid runs the same program at
            // the first sample, and is ended there otherwise.
            // Records under today's thresholds (kept by an earlier, lower one) are dropped.
            records = r.filter { $0.peakCPU >= Self.cpu || $0.peakKB >= Self.memoryKB }
        }
    }

    public static func isHeavy(_ s: ProcessSample) -> Bool { s.cpu >= cpu || s.rssKB >= memoryKB }

    /// One sample. `arguments`, `folder` and `parent` are asked only for a process seen heavy
    /// for the first time.
    public func observe(_ samples: [ProcessSample], at now: Date,
                        arguments: (Int32) -> [String], folder: (Int32) -> String,
                        parent: (ProcessSample) -> String) {
        let live = Dictionary(samples.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var open: [Int32: Int] = [:]
        for (i, r) in records.enumerated() where r.ended == nil { open[r.pid] = i }
        // Ended: gone, or the pid now runs another program.
        for (pid, i) in open where live[pid]?.path != records[i].path {
            records[i].ended = records[i].lastSeen
            open[pid] = nil
            dirty = true
        }
        for s in samples {
            if let i = open[s.pid] {
                records[i].lastSeen = now
                if s.cpu > records[i].peakCPU { records[i].peakCPU = s.cpu }
                if s.rssKB > records[i].peakKB { records[i].peakKB = s.rssKB }
            } else if s.rssKB >= Self.memoryKB || (s.cpu >= Self.cpu && pending[s.pid] == s.path) {
                let line = arguments(s.pid).joined(separator: " ")
                var dir = folder(s.pid)
                let home = NSHomeDirectory()
                if dir == "/" { dir = "" } else if dir.hasPrefix(home) { dir = "~" + dir.dropFirst(home.count) }
                records.append(Record(pid: s.pid, name: s.displayName, path: s.path,
                                      command: line.count > 300 ? String(line.prefix(300)) + "…" : line,
                                      folder: dir, parent: parent(s), firstSeen: now, lastSeen: now,
                                      peakCPU: s.cpu, peakKB: s.rssKB))
                dirty = true
            }
        }
        pending = Dictionary(samples.filter { $0.cpu >= Self.cpu }.map { ($0.pid, $0.path) }, uniquingKeysWith: { a, _ in a })
        let cutoff = now.addingTimeInterval(-keep)
        if records.first.map({ $0.lastSeen < cutoff }) ?? false { records.removeAll { $0.lastSeen < cutoff }; dirty = true }
        if records.count > 500 { records.removeFirst(records.count - 500) }
        if dirty, now.timeIntervalSince(lastSave) >= 60 { save(at: now, wait: false) }
    }

    /// Newest first: still running, then by when last seen.
    public var recent: [Record] {
        records.sorted { ($0.ended == nil ? 1 : 0, $0.lastSeen) > ($1.ended == nil ? 1 : 0, $1.lastSeen) }
    }

    /// `wait: false` (the periodic save) encodes and writes on `Diagnostics.saveQueue`, off the main thread.
    public func save(at now: Date = Date(), wait: Bool = true) {
        lastSave = now
        dirty = false
        guard !readOnly, let url = fileURL else { return }
        Diagnostics.save(records, to: url, what: url.lastPathComponent, wait: wait)
    }
}
