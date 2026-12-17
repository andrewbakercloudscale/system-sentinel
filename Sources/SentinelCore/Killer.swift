import Foundation
import os

public enum KillOutcome: Equatable, Sendable {
    /// Gone after SIGTERM.
    case terminated
    /// Ignored SIGTERM, gone after SIGKILL.
    case forceKilled
    /// Already gone before anything was sent.
    case alreadyGone
    case refused(String)
    case failed(String)
}

/// Ends processes: SIGTERM first so the process can clean up, SIGKILL after a grace period.
public enum Killer {
    public static func isAlive(_ pid: Int32) -> Bool {
        // Signal 0 checks existence. EPERM means it exists but belongs to someone else.
        guard Darwin.kill(pid, 0) == 0 || errno == EPERM else { return false }
        // A killed process stays in the table as a zombie until its parent collects it, and
        // signal 0 still succeeds on a zombie. SkyComputerUseService, SIGKILLed while ChatGPT
        // (its parent) was busy, read as "still running after SIGKILL" though it was dead.
        return !isZombie(pid)
    }

    /// The pid still belongs to the process that was sampled: same owner and same program.
    /// A pid can be reused once a process exits, so a stale Kill must not hit a newcomer.
    public static func isSameProcess(_ s: ProcessSample) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, s.pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_eproc.e_ucred.cr_uid == s.uid else { return false }
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(s.pid, &buf, UInt32(buf.count)) > 0 else { return true } // other users' paths can be hidden
        let now = String(cString: buf)
        return s.path.contains("/") ? now == s.path : (now as NSString).lastPathComponent.hasPrefix(s.path)
    }

    static func isZombie(_ pid: Int32) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
        return info.kp_proc.p_stat == SZOMB
    }

    /// SIGKILL straight away: cannot be caught or ignored, and the process gets no chance to
    /// save or clean up. Root and protected processes go through the admin prompt. pid 0 and 1
    /// and this app stay refused.
    public static func forceKill(_ s: ProcessSample) -> KillOutcome { logged("force kill", s, forceKillUnlogged(s)) }

    static func forceKillUnlogged(_ s: ProcessSample) -> KillOutcome {
        guard s.pid > 1, s.pid != getpid() else { return .refused("\(s.name) cannot be killed") }
        guard !Safety.isCompanyAgent(s) else { return .refused(companyAgent(s)) }
        guard !Safety.processControlOff else { return .refused("Stopping processes is turned off by your organisation.") }
        guard isAlive(s.pid), isSameProcess(s) else { return .alreadyGone }
        if let now = currentPath(s.pid), Safety.isCompanyAgent(ProcessSample(pid: s.pid, uid: s.uid, cpu: 0, path: now)) {
            return .refused(companyAgent(s))
        }
        if s.uid != getuid() {
            guard !Safety.adminActionsOff else { return .refused(Safety.adminOff) }
            guard let command = rootKill(s.pid, signal: "KILL") else { return .alreadyGone }
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            task.arguments = ["-e", RootStaging.appleScript(command)]
            task.standardError = FileHandle.nullDevice
            do { try task.run() } catch { return .failed(error.localizedDescription) }
            task.waitOffMain()
            guard task.terminationStatus == 0 else { return .failed("admin prompt cancelled or refused") }
        } else if Darwin.kill(s.pid, SIGKILL) != 0 {
            return isAlive(s.pid) ? .failed(String(cString: strerror(errno))) : .forceKilled
        }
        return waitForExit(s.pid, timeout: 5) ? .forceKilled : .failed("still running after SIGKILL")
    }

    /// Why a company agent is left alone.
    public static func companyAgent(_ s: ProcessSample) -> String {
        "\(s.displayName) is security or device management software from your organisation. System Sentinel never stops it; if it is slowing the Mac, tell IT."
    }

    /// The force kill command to paste into Terminal.
    public static func forceSudoCommand(for s: ProcessSample) -> String { sudo(s, signal: "KILL") }

    /// sudo runs the kill only if the pid still belongs to the process that started at the
    /// same time: the password can be typed minutes later, and the pid reused by then.
    static func sudo(_ s: ProcessSample, signal: String) -> String {
        guard let command = rootKill(s.pid, signal: signal) else { return "echo 'That process has already exited.'" }
        return "sudo /bin/sh -c '\(command)'"
    }

    /// The program a pid runs now, when it can be read.
    static func currentPath(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
    }

    /// Kills a process owned by this user. Blocks for up to `grace` seconds.
    public static func kill(_ s: ProcessSample, grace: TimeInterval = 5) -> KillOutcome { logged("kill", s, killUnlogged(s, grace: grace)) }

    static func killUnlogged(_ s: ProcessSample, grace: TimeInterval) -> KillOutcome {
        guard !Safety.isCompanyAgent(s) else { return .refused(companyAgent(s)) }
        guard !Safety.processControlOff else { return .refused("Stopping processes is turned off by your organisation.") }
        guard Safety.canKillManually(s) else { return .refused("\(s.name) is protected") }
        guard isAlive(s.pid), isSameProcess(s) else { return .alreadyGone }
        // Checked again on the program there now: the sample can be minutes old.
        if let now = currentPath(s.pid), Safety.isCompanyAgent(ProcessSample(pid: s.pid, uid: s.uid, cpu: 0, path: now)) {
            return .refused(companyAgent(s))
        }
        if s.uid != getuid() { return killAsAdmin(s) }
        guard Darwin.kill(s.pid, SIGTERM) == 0 else {
            return .failed(String(cString: strerror(errno)))
        }
        if waitForExit(s.pid, timeout: grace) { return .terminated }
        guard Darwin.kill(s.pid, SIGKILL) == 0 else {
            return isAlive(s.pid) ? .failed(String(cString: strerror(errno))) : .terminated
        }
        return waitForExit(s.pid, timeout: 2) ? .forceKilled : .failed("still running after SIGKILL")
    }

    /// The deliberate override for a protected process: admin prompt, after the UI has said
    /// what will happen (WindowServer logs the owner out). pid 0 and 1 and this app stay
    /// refused: there is no outcome of killing those that anyone wants.
    public static func killProtectedAsAdmin(_ s: ProcessSample) -> KillOutcome { logged("protected kill", s, killProtectedUnlogged(s)) }

    static func killProtectedUnlogged(_ s: ProcessSample) -> KillOutcome {
        guard s.pid > 1, s.pid != getpid() else { return .refused("\(s.name) cannot be killed") }
        guard !Safety.isCompanyAgent(s) else { return .refused(companyAgent(s)) }
        guard !Safety.processControlOff else { return .refused("Stopping processes is turned off by your organisation.") }
        guard isAlive(s.pid), isSameProcess(s) else { return .alreadyGone }
        return killAsAdmin(s)
    }

    /// The command the owner can paste into Terminal instead.
    /// No trailing "# name" comment: interactive zsh does not treat # as a comment by
    /// default, so it reached kill as a pid ("kill: illegal process id: #").
    public static func sudoCommand(for s: ProcessSample) -> String {
        sudo(s, signal: "TERM")
    }

    /// Root and other users' processes: the standard macOS admin prompt via osascript.
    /// launchd restarts the daemons this is meant for (PerfPowerServices), so TERM is enough.
    static func killAsAdmin(_ s: ProcessSample) -> KillOutcome {
        guard !Safety.adminActionsOff else { return .refused(Safety.adminOff) }
        guard let command = rootKill(s.pid, signal: "TERM") else { return .alreadyGone }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", RootStaging.appleScript(command)]
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return .failed(error.localizedDescription) }
        task.waitOffMain()
        guard task.terminationStatus == 0 else { return .failed("admin prompt cancelled or refused") }
        return waitForExit(s.pid, timeout: 5) ? .terminated : .failed("still running after SIGTERM as admin")
    }

    /// The process's start time as `ps` prints it, whitespace collapsed; letters, digits,
    /// colons and spaces only, so it can go into a shell string. nil when it is gone.
    static func startStamp(_ pid: Int32) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-o", "lstart=", "-p", String(pid)]
        p.environment = ["LC_ALL": "C"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitOffMain()
        let stamp = out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard p.terminationStatus == 0, stamp.range(of: "\\A[A-Za-z0-9: ]+\\z", options: .regularExpression) != nil else { return nil }
        return stamp
    }

    /// The root kill command. The password prompt can take a while, and a pid can be reused
    /// by then, so root signals it only if it is still the process that started at the same time.
    public static func rootKill(_ pid: Int32, signal: String, stamp: String? = nil) -> String? {
        guard ["TERM", "KILL"].contains(signal), let st = stamp ?? startStamp(pid) else { return nil }
        return "[ \"$(echo $(LC_ALL=C /bin/ps -o lstart= -p \(pid)))\" = \"\(st)\" ] && /bin/kill -\(signal) \(pid)"
    }

    /// Every kill, by a person or a rule, to the unified log with its outcome: pid, uid and the
    /// outcome are public, the program's name private.
    static func logged(_ action: String, _ s: ProcessSample, _ o: KillOutcome) -> KillOutcome {
        let outcome: String
        switch o {
        case .terminated: outcome = "terminated"
        case .forceKilled: outcome = "force killed"
        case .alreadyGone: outcome = "already gone"
        case .refused: outcome = "refused"
        case .failed: outcome = "failed"
        }
        Log.process.notice("\(action, privacy: .public) pid \(s.pid, privacy: .public) uid \(s.uid, privacy: .public) \(s.name, privacy: .private): \(outcome, privacy: .public)")
        return o
    }

    static func waitForExit(_ pid: Int32, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !isAlive(pid) { return true }
            usleep(100_000)
        }
        return !isAlive(pid)
    }
}
