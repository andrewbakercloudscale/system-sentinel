import Foundation

/// Who is using the screen, microphone or camera, as macOS's own privacy indicator sees it
/// (the purple or orange dot in the menu bar). Read from Control Center's log, which names
/// the app each time the indicator changes:
///
///     Sorted active attributions from SystemStatus update: [[scr] AltTab (com.lwouis.alt-tab-macos)]
///
/// While any app records the screen, copy-protected video (DStv, Netflix, Disney+, Apple TV,
/// Prime Video, Showmax) plays as a black picture, so this answers "why is my video black?".
public struct SensorUse: Equatable, Hashable, Sendable {
    public enum Kind: String, Sendable { case screen = "scr", microphone = "mic", camera = "cam", other }
    public let kind: Kind
    public let name: String
    public let bundleID: String
    public init(kind: Kind, name: String, bundleID: String) { self.kind = kind; self.name = name; self.bundleID = bundleID }

    /// macOS's own screenshot tool (Cmd-Shift-3, 4 or 5): the person's doing, and over in a moment.
    public var isScreenshot: Bool { bundleID == "com.apple.systemuiserver" || bundleID == "com.apple.screencaptureui" }
}

/// One app's stretch of recording the screen, from the indicator's history.
public struct RecordingSpell: Equatable, Sendable {
    public let name: String
    public let bundleID: String
    public let from: Date
    public let to: Date
    /// Times the indicator came on for it in the period.
    public let times: Int
    public init(name: String, bundleID: String, from: Date, to: Date, times: Int) {
        self.name = name; self.bundleID = bundleID; self.from = from; self.to = to; self.times = times
    }
}

public enum ScreenRecording {
    /// The `log` predicate that picks out the indicator's changes.
    public static let predicate = "subsystem == \"com.apple.controlcenter\" AND category == \"sensor-indicators\" AND eventMessage BEGINSWITH \"Sorted active attributions\""
    static let marker = "Sorted active attributions from SystemStatus update:"

    /// The apps in one indicator line, or nil when the line is not one.
    public static func parse(_ line: String) -> [SensorUse]? {
        guard let r = line.range(of: marker) else { return nil }
        var rest = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
        // ndjson wraps the message in quotes and escapes; the list itself is plain.
        if let end = rest.lastIndex(of: "]") { rest = String(rest[...end]) }
        guard rest.hasPrefix("["), rest.hasSuffix("]") else { return nil }
        let body = rest.dropFirst().dropLast()
        var out: [SensorUse] = []
        // Each entry: [tag] Name (bundle.id)
        var s = Substring(body)
        while let open = s.firstIndex(of: "[") {
            guard let close = s[open...].firstIndex(of: "]") else { break }
            let tag = String(s[s.index(after: open)..<close])
            let after = s[s.index(after: close)...]
            // The bundle id is the last "(...)" before the next "[" or the end.
            let next = after.firstIndex(of: "[") ?? after.endIndex
            let entry = after[..<next].trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            if let po = entry.lastIndex(of: "("), entry.hasSuffix(")") {
                let name = entry[..<po].trimmingCharacters(in: .whitespaces)
                let id = String(entry[entry.index(after: po)..<entry.index(before: entry.endIndex)])
                out.append(SensorUse(kind: SensorUse.Kind(rawValue: tag) ?? .other, name: name.isEmpty ? id : name, bundleID: id))
            }
            s = after[next...]
        }
        return out
    }

    /// The time at the start of a `log show --style compact` line ("2026-12-17 09:51:14.139 ...").
    public static func time(_ line: String) -> Date? {
        guard line.count >= 23 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f.date(from: String(line.prefix(23)))
    }

    /// Who recorded the screen, from a stretch of indicator lines: one spell per app, from the
    /// first time the indicator came on for it to the last time it went off. Screenshots left out.
    public static func history(_ text: String, until now: Date = Date()) -> [RecordingSpell] {
        var first: [String: Date] = [:], last: [String: Date] = [:], names: [String: String] = [:], times: [String: Int] = [:]
        var on: Set<String> = []
        for line in text.split(separator: "\n") {
            guard let uses = parse(String(line)), let t = time(String(line)) else { continue }
            let screen = uses.filter { $0.kind == .screen && !$0.isScreenshot }
            let now = Set(screen.map(\.bundleID))
            for u in screen {
                names[u.bundleID] = u.name
                if first[u.bundleID] == nil { first[u.bundleID] = t }
                if !on.contains(u.bundleID) { times[u.bundleID, default: 0] += 1 }
                last[u.bundleID] = t
            }
            for id in on.subtracting(now) { last[id] = t }
            on = now
        }
        for id in on { last[id] = now }
        return first.keys.map { id in
            RecordingSpell(name: names[id] ?? id, bundleID: id, from: first[id]!, to: last[id] ?? now, times: times[id] ?? 1)
        }
        .sorted { $0.to > $1.to }
    }

    /// Why it matters, in a sentence the person can act on.
    public static let why = "While any app records the screen, macOS stops copy-protected video from reaching it, so streaming apps and sites (DStv, Netflix, Disney+, Apple TV, Prime Video, Showmax) show a black picture or refuse to play. Some banking, exam and meeting apps also blank themselves or refuse to open. Screen recorders include screen-sharing and meeting apps, remote support tools, window switchers that show live previews, and AI assistants that can see your screen."
}
