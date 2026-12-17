import AppKit
import SentinelCore

/// Follows the menu bar's privacy indicator: which apps are recording the screen (or using the
/// microphone or camera) right now, and who recorded the screen over the last day. One
/// `log stream` that only wakes when the indicator changes; the day before comes from one
/// `log show` at launch.
enum ScreenRecordingWatch {
    private static let lock = NSLock()
    /// Indicator lines of the last day, oldest first.
    nonisolated(unsafe) private static var lines: [String] = []

    static func start() {
        let t = Thread { run() }
        t.name = "ScreenRecordingWatch"
        t.qualityOfService = .utility
        t.start()
    }

    private static func run() {
        let past = Process()
        past.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        past.arguments = ["show", "--last", "24h", "--style", "compact", "--predicate", ScreenRecording.predicate]
        let out = Pipe()
        past.standardOutput = out
        past.standardError = FileHandle.nullDevice
        var readable = false
        if (try? past.run()) != nil { autoreleasepool {
            let data = out.fileHandleForReading.readDataToEndOfFile()
            past.waitOffMain()
            readable = past.terminationStatus == 0
            let got = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { ScreenRecording.parse($0) != nil }
            lock.withLock { lines = got }
        } }
        publish(readable: readable)
        guard readable else { return }
        // Follow it from here; if the stream ever ends, start it again a minute later.
        while true {
            autoreleasepool { follow() }
            Thread.sleep(forTimeInterval: 60)
        }
    }

    private static func follow() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        p.arguments = ["stream", "--style", "compact", "--predicate", ScreenRecording.predicate]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        var buffer = Data()
        let h = out.fileHandleForReading
        // A plain Thread has no autorelease pool that empties: without one per pass, every chunk
        // read and every string bridged while parsing stayed in memory for the app's lifetime.
        var open = true
        while open {
            autoreleasepool {
                let chunk = h.availableData
                if chunk.isEmpty { open = false; return }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                    buffer.removeSubrange(buffer.startIndex...nl)
                    guard ScreenRecording.parse(line) != nil else { continue }
                    lock.withLock {
                        lines.append(line)
                        let cutoff = Date().addingTimeInterval(-86_400)
                        if let keep = lines.firstIndex(where: { (ScreenRecording.time($0) ?? .distantPast) >= cutoff }), keep > 0 {
                            lines.removeFirst(keep)
                        }
                    }
                    publish(readable: true)
                }
            }
        }
        p.waitOffMain()
    }

    private static func publish(readable: Bool) {
        let all = lock.withLock { lines }
        let now = readable ? (all.last.flatMap(ScreenRecording.parse) ?? []) : nil
        let history = ScreenRecording.history(all.joined(separator: "\n"))
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let m = Model.current else { return }
                if m.sensorUse != now { m.sensorUse = now }
                if m.recordingHistory != history { m.recordingHistory = history }
            }
        }
    }
}
