import Foundation

/// Every network problem the Network tab has raised, with when it started and ended and the
/// network the Mac was on at the time ("Personal Hotspot", "Wi-Fi “Office” via Zscaler"),
/// so "Connection problem" can always be followed by exactly what, when and where.
public final class NetIssueLog {
    public struct Record: Codable, Equatable, Sendable, Identifiable {
        public var id: String { "\(key)@\(Int(started.timeIntervalSince1970))" }
        /// The insight id ("net-dns", "net-down").
        public let key: String
        public var title: String
        public var detail: String
        public var why: String?
        public var steps: [String]
        /// 3 critical, 2 warning (Insight.Tone's raw values).
        public var tone: Int
        public var network: String
        public let started: Date
        public var lastSeen: Date
        /// nil while it is still happening.
        public var ended: Date?
        /// Other networks seen while it lasted, when the Mac moved.
        public var otherNetworks: [String]

        public var ongoing: Bool { ended == nil }
    }

    public private(set) var records: [Record] = []
    public let keepDays: Double
    private let fileURL: URL?
    private var lastSave = Date.distantPast
    private var dirty = false

    public init(fileURL: URL?, keepDays: Double = 7) {
        self.fileURL = fileURL
        self.keepDays = keepDays
        if let url = fileURL, let d = try? Data(contentsOf: url),
           let r = try? JSONDecoder().decode([Record].self, from: d) {
            // Whatever was open when the app quit is closed at the last time it was seen.
            records = r.map { var x = $0; if x.ended == nil { x.ended = x.lastSeen }; return x }
        }
    }

    /// The findings now (warning or worse), and the network the Mac is on.
    public func observe(_ issues: [(key: String, title: String, detail: String, why: String?, steps: [String], tone: Int)],
                        network: String, at now: Date) {
        let live = Set(issues.map(\.key))
        for i in records.indices where records[i].ongoing && !live.contains(records[i].key) {
            records[i].ended = now
            dirty = true
        }
        for x in issues {
            if let i = records.lastIndex(where: { $0.key == x.key && $0.ongoing }) {
                records[i].title = x.title
                records[i].detail = x.detail
                records[i].why = x.why
                records[i].steps = x.steps
                records[i].tone = max(records[i].tone, x.tone)
                records[i].lastSeen = now
                if network != records[i].network, !records[i].otherNetworks.contains(network) {
                    records[i].otherNetworks.append(network)
                }
            } else {
                records.append(Record(key: x.key, title: x.title, detail: x.detail, why: x.why, steps: x.steps, tone: x.tone,
                                      network: network, started: now, lastSeen: now, ended: nil, otherNetworks: []))
            }
            dirty = true
        }
        let cutoff = now.addingTimeInterval(-keepDays * 86_400)
        records.removeAll { ($0.ended ?? now) < cutoff }
        if records.count > 300 { records.removeFirst(records.count - 300) }
        if dirty, now.timeIntervalSince(lastSave) >= 60 { save(wait: false, at: now) }
    }

    /// The open record for `key`, else the latest one.
    public func latest(_ key: String) -> Record? {
        records.last { $0.key == key && $0.ongoing } ?? records.last { $0.key == key }
    }

    /// Newest first.
    public var recent: [Record] { records.sorted { ($0.ongoing ? 1 : 0, $0.started) > ($1.ongoing ? 1 : 0, $1.started) } }

    public func save(wait: Bool = true, at now: Date = Date()) {
        lastSave = now
        dirty = false
        guard let url = fileURL else { return }
        Diagnostics.save(records, to: url, what: url.lastPathComponent, wait: wait)
    }
}
