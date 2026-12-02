import Foundation

/// Waiting for a command on the main thread freezes the window, and worse, `waitUntilExit`
/// spins the run loop while it waits: the window can then lay itself out halfway through an
/// update. That left the Processes tab blank in 1.0.3. Every wait goes through `waitOffMain`,
/// which reports one made on the main thread; the live test fails a release on any.
public enum MainThreadWait {
    nonisolated(unsafe) public static var onViolation: (@Sendable (String) -> Void)?
    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen: [String] = []

    /// Every main-thread wait so far, by program.
    public static var violations: [String] { lock.withLock { seen } }

    public static func check(_ what: String) {
        guard Thread.isMainThread else { return }
        lock.withLock { seen.append(what) }
        onViolation?(what)
    }
}

extension Process {
    /// `waitUntilExit`, reporting a wait made on the main thread.
    public func waitOffMain() {
        MainThreadWait.check(([executableURL?.lastPathComponent ?? "?"] + (arguments ?? []).prefix(2)).joined(separator: " "))
        waitUntilExit()
    }
}
