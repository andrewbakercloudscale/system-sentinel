import AppKit
import SentinelCore

/// What the main thread is doing, for when it freezes. Set around the known slow parts;
/// read from the watchdog thread, so behind a lock.
enum Activity {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var label: String?

    static var current: String? { lock.withLock { label } }
    static func set(_ s: String?) { lock.withLock { label = s } }

    /// Runs `work` labelled, for the watchdog to name if it freezes.
    static func during<T>(_ s: String, _ work: () throws -> T) rethrows -> T {
        let before = current
        set(s)
        defer { set(before) }
        return try work()
    }
}

/// Watches for hangs: System Sentinel's own window freezing, and other apps showing the
/// spinning wheel. Both end up in `Model.hangs` with what was going on at the time.
enum HangWatch {
    /// Own freezes shorter than this go unrecorded: one slow frame is not a hang.
    static let ownMinimum: TimeInterval = 0.5

    private static let lock = NSLock()
    /// When the main run loop's current stretch of work began; nil while it sleeps waiting for work.
    nonisolated(unsafe) private static var passStart: CFAbsoluteTime?
    /// What the main thread was labelled as doing, noted by the watcher once a stretch ran past the minimum.
    nonisolated(unsafe) private static var noted: (since: CFAbsoluteTime, doing: String?)?
    /// The watcher sleeps on `wake` while the main thread is idle, so an idle app wakes no thread for it.
    nonisolated(unsafe) private static var parked = false
    /// Another app was not responding at the last look.
    nonisolated(unsafe) private static var othersHung = false
    private static let wake = DispatchSemaphore(value: 0)

    static func start() {
        observeMainRunLoop()
        let t = Thread { ownLoop() }
        t.name = "HangWatch"
        t.qualityOfService = .utility
        t.start()
        let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            DispatchQueue.global(qos: .utility).async {
                let hung = unresponsiveApps()
                // Nothing hung now or at the last look: nothing to open or close, so no trip to the main thread.
                let quiet = lock.withLock {
                    defer { othersHung = !hung.isEmpty }
                    return hung.isEmpty && !othersHung
                }
                guard !quiet else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { Model.current?.updateHangs(hung) } }
            }
        }
        timer.tolerance = 0.5
    }

    /// Times each stretch of main-thread work from the run loop's own callbacks, instead of
    /// pinging the main thread 10 times a second: that woke the main thread (and with it
    /// SwiftUI's and Core Animation's run loop observers) all day while nothing was on screen.
    /// Last in order, so the drawing and layout done just before the run loop sleeps count too.
    private static func observeMainRunLoop() {
        let activities: CFRunLoopActivity = [.entry, .beforeTimers, .beforeSources, .beforeWaiting, .afterWaiting, .exit]
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, CFIndex.max) { _, activity in
            let now = CFAbsoluteTimeGetCurrent()
            let ended: (since: CFAbsoluteTime, doing: String?)? = lock.withLock {
                var ended: (since: CFAbsoluteTime, doing: String?)?
                if let s = passStart, now - s >= ownMinimum {
                    ended = (s, noted?.since == s ? noted?.doing : Activity.current)
                }
                passStart = activity == .beforeWaiting ? nil : now
                noted = nil
                if passStart != nil, parked { parked = false; wake.signal() }
                return ended
            }
            guard let e = ended else { return }
            let start = Date(timeIntervalSinceReferenceDate: e.since)
            let seconds = now - e.since
            DispatchQueue.main.async {
                MainActor.assumeIsolated { Model.current?.recordOwnHang(start: start, seconds: seconds, doing: e.doing) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// While the main thread works, looks every 0.1 s; once a stretch passes the minimum, notes
    /// what the main thread was labelled as doing, for the record made when the stretch ends.
    private static func ownLoop() {
        while true {
            let idle = lock.withLock {
                if passStart == nil { parked = true }
                return parked
            }
            if idle { wake.wait() }
            Thread.sleep(forTimeInterval: 0.1)
            // A plain Thread's autorelease pool never empties on its own.
            autoreleasepool {
                let now = CFAbsoluteTimeGetCurrent()
                let doing = Activity.current
                lock.withLock {
                    guard let s = passStart, now - s >= ownMinimum, noted?.since != s else { return }
                    noted = (s, doing)
                }
            }
        }
    }

    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias UnresponsiveFn = @convention(c) (Int32, UnsafePointer<ProcessSerialNumber>) -> Bool
    private typealias PSNFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

    /// The window server's own "not responding" flag, the one Activity Monitor and Force
    /// Quit show. Private, so looked up at run time; if it is gone, nothing is reported.
    nonisolated(unsafe) private static let calls: (ConnectionFn, UnresponsiveFn, PSNFn)? = {
        let h = dlopen(nil, RTLD_NOW)
        guard let c = dlsym(h, "CGSMainConnectionID"), let u = dlsym(h, "CGSEventIsAppUnresponsive"),
              let p = dlsym(h, "GetProcessForPID") else { return nil }
        return (unsafeBitCast(c, to: ConnectionFn.self), unsafeBitCast(u, to: UnresponsiveFn.self), unsafeBitCast(p, to: PSNFn.self))
    }()

    /// Regular apps the window server marks as not responding, by pid.
    static func unresponsiveApps() -> [Int32: String] {
        guard let (connection, unresponsive, psnFor) = calls else { return [:] }
        let cid = connection()
        var out: [Int32: String] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let pid = app.processIdentifier
            guard pid != getpid() else { continue }
            var psn = ProcessSerialNumber()
            guard psnFor(pid, &psn) == noErr, unresponsive(cid, &psn) else { continue }
            out[pid] = app.localizedName ?? "pid \(pid)"
        }
        return out
    }
}
