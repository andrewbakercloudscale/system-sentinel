import Foundation

/// Reports waiting to be sent, one small file each, oldest first. Kept on disk so a Mac that is
/// offline (a flight, a dead hotspot) sends them when it is back, and a restart loses nothing.
/// Not thread safe: use from one thread.
public final class FleetQueue {
    public let dir: URL
    /// Most reports kept: 7 days of use unless the organisation sets MetricsQueueDays. Past it the
    /// oldest go, so a Mac that is never online does not fill its disk.
    public var limit: Int

    public init(dir: URL, limit: Int = 5040) {
        self.dir = dir
        self.limit = limit
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// File names are the window's start in seconds, so name order is time order.
    private func files() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public var count: Int { files().count }

    public func add(_ r: FleetReport) throws {
        let name = String(format: "%012.0f.json", r.from.timeIntervalSince1970)
        try FleetReport.encoder.encode(r).write(to: dir.appendingPathComponent(name), options: .atomic)
        let f = files()
        for u in f.prefix(max(0, f.count - limit)) { try? FileManager.default.removeItem(at: u) }
    }

    /// The oldest `max` reports, as they will be sent, and the files to remove once they are.
    public func next(max: Int) -> (reports: [FleetReport], files: [URL]) {
        var out: [FleetReport] = [], used: [URL] = []
        for u in files().prefix(max) {
            used.append(u)
            // A file that cannot be read is dropped with the batch rather than blocking the queue.
            if let d = try? Data(contentsOf: u), let r = try? FleetReport.decoder.decode(FleetReport.self, from: d) { out.append(r) }
        }
        return (out, used)
    }

    public func remove(_ files: [URL]) {
        for u in files { try? FileManager.default.removeItem(at: u) }
    }
}

/// When to send, and in what form. Every 2 minutes on an ordinary network. On a phone hotspot or
/// with Low Data Mode, every 10 minutes in one file, so a metered link carries fewer requests.
public enum FleetSend {
    /// Reports in one file at most: an hour of backlog per request.
    public static let batch = 30
    public static let meteredEvery: TimeInterval = 600
    /// After a failure, wait this long before trying again (doubling, up to `maxBackoff`).
    public static let backoff: TimeInterval = 120
    public static let maxBackoff: TimeInterval = 1800

    /// `every`: the organisation's wait between uploads (MetricsUploadMinutes); reports wait and
    /// go together, at most `batch` to a file.
    public static func due(now: Date, pending: Int, lastSent: Date?, metered: Bool, failures: Int, lastTry: Date?,
                           every: TimeInterval = 0) -> Bool {
        guard pending > 0 else { return false }
        if failures > 0, let t = lastTry {
            let wait = min(maxBackoff, backoff * pow(2, Double(failures - 1)))
            if now.timeIntervalSince(t) < wait { return false }
        }
        let gap = max(every, metered ? meteredEvery : 0)
        if gap > 0, let s = lastSent, now.timeIntervalSince(s) < gap, pending < batch { return false }
        return true
    }

    /// One JSON object a line, gzipped: what the merge job and Athena read.
    public static func body(_ reports: [FleetReport]) throws -> Data {
        var d = Data()
        for r in reports { d += try FleetReport.encoder.encode(r); d.append(0x0A) }
        return try AWSDeviceAuth.gzip(d)
    }
}
