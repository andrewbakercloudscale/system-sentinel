import Foundation
import os
import SentinelCore

/// Country, network owner and threat lists for the traffic maps and "Who this Mac talked to".
/// Country and owner come from the database built into the app; the threat lists are
/// downloaded once a day (or built in, when a Mac cannot reach them). Matching happens on the
/// Mac: no address it talked to is sent anywhere to be checked.
@MainActor
final class ThreatIntelStore: ObservableObject {
    static let shared = ThreatIntelStore()

    @Published private(set) var geo: GeoIP?
    @Published private(set) var world: WorldMap?
    @Published private(set) var lists: [ThreatList] = []
    @Published private(set) var refreshing = false
    /// Lists that could not be downloaded, and why (shown under the lists).
    @Published private(set) var failures: [ThreatKind: String] = [:]
    private var loading = false

    /// Where each list comes from. Spamhaus has an IPv4 and an IPv6 file.
    nonisolated static func urls(_ k: ThreatKind) -> [URL] {
        switch k {
        case .tor: [URL(string: "https://onionoo.torproject.org/summary?running=true")!]
        case .botnet: [URL(string: "https://feodotracker.abuse.ch/downloads/ipblocklist.txt")!]
        case .compromised: [URL(string: "https://rules.emergingthreats.net/blockrules/compromised-ips.txt")!]
        case .drop: [URL(string: "https://www.spamhaus.org/drop/drop_v4.json")!, URL(string: "https://www.spamhaus.org/drop/drop_v6.json")!]
        case .organisation: Managed.threatListURL.map { [$0] } ?? []
        }
    }
    /// The lists shipped in the app (terms allow it): Tor relays and Feodo.
    nonisolated static let builtIn: [ThreatKind: String] = [.tor: "tor", .botnet: "botnet"]
    /// A downloaded list is used for this long before it is fetched again.
    nonisolated static let maxAge: TimeInterval = 24 * 3600

    nonisolated static let cacheDir: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SystemSentinel/threat-lists")

    var watchCountries: Set<String> { Managed.watchCountries ?? Contacts.defaultWatchCountries }

    /// The kinds this Mac checks: every public list unless IT turned downloads off (then the built-in
    /// ones), and the organisation's own list when it set one.
    nonisolated static var kinds: [ThreatKind] {
        ThreatKind.allCases.filter { k in
            k == .organisation ? Managed.threatListURL != nil : (!Managed.noThreatListDownload || builtIn[k] != nil)
        }
    }

    /// Loads the database, the map and the lists on disk; then refreshes stale lists in the background.
    func load() {
        guard !loading else { refreshIfStale(); return }
        loading = true
        Task.detached(priority: .utility) {
            let geo = Bundle.main.url(forResource: "geo", withExtension: "bin").flatMap(GeoIP.load)
            let world = Bundle.main.url(forResource: "world", withExtension: "json").flatMap(WorldMap.load)
            let lists = Self.kinds.compactMap(Self.onDisk)
            if geo == nil { Log.network.error("geo.bin missing or unreadable: no country or network owner") }
            await MainActor.run {
                self.geo = geo; self.world = world; self.lists = lists
                self.refreshIfStale()
            }
        }
    }

    /// Loads everything on disk now, without downloading: for `--snapshot`.
    func loadNow() {
        geo = Bundle.main.url(forResource: "geo", withExtension: "bin").flatMap(GeoIP.load)
        world = Bundle.main.url(forResource: "world", withExtension: "json").flatMap(WorldMap.load)
        lists = Self.kinds.compactMap(Self.onDisk)
        loading = true
    }

    /// Downloads every list older than a day (at most once at a time).
    func refreshIfStale() {
        guard !refreshing, Model.snapshotDir == nil else { return }
        let stale = Self.kinds.filter { k in
            guard !(k != .organisation && Managed.noThreatListDownload) else { return false }
            guard let l = lists.first(where: { $0.kind == k }), l.origin == "downloaded", let u = l.updated else { return true }
            return Date().timeIntervalSince(u) > Self.maxAge
        }
        guard !stale.isEmpty else { return }
        refreshing = true
        Task.detached(priority: .utility) {
            let (got, failed) = await withTaskGroup(of: (ThreatKind, ThreatList?, String?).self) { g in
                for k in stale { g.addTask { await Self.download(k) } }
                var got: [ThreatList] = []
                var failed: [ThreatKind: String] = [:]
                for await (k, l, e) in g {
                    if let l { got.append(l) }
                    if let e { failed[k] = e }
                }
                return (got, failed)
            }
            await MainActor.run {
                for l in got { self.lists.removeAll { $0.kind == l.kind }; self.lists.append(l) }
                self.lists.sort { $0.kind < $1.kind }
                self.failures = failed
                self.refreshing = false
            }
        }
    }

    /// The saved download, else the built-in copy.
    nonisolated static func onDisk(_ k: ThreatKind) -> ThreatList? {
        let f = cacheDir.appendingPathComponent("\(k.rawValue).txt")
        if !(k != .organisation && Managed.noThreatListDownload), let text = try? String(contentsOf: f, encoding: .utf8),
           let date = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date {
            let l = ThreatList(kind: k, text: text, updated: date, origin: "downloaded")
            if l.count > 0 { return l }
        }
        guard let name = builtIn[k], let url = Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "threat-lists"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        // The built-in file's first line carries its date: "# … , 2026-12-17".
        let date = text.split(separator: "\n").first.flatMap { l in l.split(separator: " ").last.flatMap { ISO8601DateFormatter.day.date(from: String($0)) } }
        return ThreatList(kind: k, text: text, updated: date, origin: "built in")
    }

    nonisolated static func download(_ k: ThreatKind) async -> (ThreatKind, ThreatList?, String?) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.httpAdditionalHeaders = ["User-Agent": "SystemSentinel/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")"]
        let session = URLSession(configuration: cfg)
        var text = ""
        for u in urls(k) {
            do {
                let (data, resp) = try await session.data(from: u)
                guard let h = resp as? HTTPURLResponse, h.statusCode == 200 else {
                    return (k, nil, "\(u.host ?? "server") answered \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
                }
                text += String(decoding: data, as: UTF8.self) + "\n"
            } catch {
                return (k, nil, "\(u.host ?? "server"): \(error.localizedDescription)")
            }
        }
        let list = ThreatList(kind: k, text: text, updated: Date(), origin: "downloaded")
        guard list.count > 0 else { return (k, nil, "the list was empty or not in a known format") }
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try? text.write(to: cacheDir.appendingPathComponent("\(k.rawValue).txt"), atomically: true, encoding: .utf8)
        Log.network.notice("threat list \(k.rawValue, privacy: .public) downloaded: \(list.count) entries")
        return (k, list, nil)
    }

    func summarize(_ traffic: [Contacts.Traffic]) -> Contacts.Summary {
        Contacts.summarize(traffic, geo: geo, lists: lists, watchCountries: watchCountries)
    }

    /// "Tor relays (10,801, built in 17 Dec)" lines, for the UI.
    var listLines: [String] {
        let d = DateFormatter(); d.dateFormat = "d MMM"
        var out = lists.map { l in "\(l.kind.source): \(l.count.formatted()) entries, \(l.origin)\(l.updated.map { " \(d.string(from: $0))" } ?? "")" }
        for (k, e) in failures.sorted(by: { $0.key < $1.key }) { out.append("\(k.source): could not download (\(e))") }
        return out
    }
}

extension ISO8601DateFormatter {
    static let day: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]; return f }()
}
