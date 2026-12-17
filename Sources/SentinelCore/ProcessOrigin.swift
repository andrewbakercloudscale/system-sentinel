import Darwin
import Foundation

/// Where a process came from and what it is doing: the chain of processes that started it,
/// how it gets started (a launch agent, a terminal, an app), its command line, and for a
/// virtual machine, the containers inside it and which one is busy.
public enum ProcessOrigin {
    /// One process in the chain, the busy one first, launchd last.
    public struct Link: Equatable, Sendable {
        public var pid: Int32
        public var name: String
        public var path: String
        public var started: Date?
        public init(pid: Int32, name: String, path: String, started: Date?) {
            self.pid = pid
            self.name = name
            self.path = path
            self.started = started
        }
    }

    /// The process, its parent, its parent's parent… up to launchd (pid 1). Stops at a loop
    /// or a process that has gone.
    public static func chain(_ pid: Int32, lookup: (Int32) -> (link: Link, parent: Int32)?) -> [Link] {
        var out: [Link] = []
        var seen: Set<Int32> = []
        var next: Int32? = pid
        while let p = next, p > 0, !seen.contains(p), out.count < 20, let (link, parent) = lookup(p) {
            out.append(link)
            seen.insert(p)
            next = p == 1 ? nil : parent
        }
        return out
    }

    /// How a process gets started, in words, read from its chain and command line.
    public enum Starter: Equatable, Sendable {
        /// A launch agent or daemon: launchd starts it, and starts it again if it stops.
        case launchJob(label: String, plist: String)
        /// Typed in a terminal, or run by a script from one.
        case terminal(app: String)
        /// Started by an app (the first app found up the chain).
        case app(name: String)
        /// A macOS service or helper started on demand.
        case system
        /// Its parent quit; launchd adopted it.
        case orphan
        case unknown
    }

    static let terminals = ["Terminal", "iTerm2", "iTerm", "Ghostty", "Warp", "WezTerm", "Alacritty", "kitty", "Hyper", "Tabby", "Visual Studio Code", "Code", "Cursor", "Zed", "Xcode"]
    static let shells: Set<String> = ["zsh", "-zsh", "bash", "-bash", "sh", "fish", "-fish", "login", "tmux", "screen", "nu", "dash"]

    /// `jobs`: label → (program arguments, plist path) from the launch agent and daemon folders.
    public static func starter(chain: [Link], args: [String], jobs: [String: (args: [String], plist: String)]) -> Starter {
        guard let me = chain.first else { return .unknown }
        // A launch job whose program and arguments this process (or a parent) runs.
        for link in chain.dropLast() {
            let a = link.pid == me.pid ? args : []
            let candidates = jobs.filter { _, job in
                guard let prog = job.args.first else { return false }
                if !a.isEmpty, a.count >= job.args.count, Array(a.prefix(job.args.count)).enumerated().allSatisfy({ i, s in
                    i == 0 ? (s as NSString).lastPathComponent == (prog as NSString).lastPathComponent : s == job.args[i]
                }) { return true }
                return link.path == prog
            }
            if let hit = candidates.min(by: { $0.key < $1.key }) { return .launchJob(label: hit.key, plist: hit.value.plist) }
        }
        let names = chain.dropFirst().map(\.name)
        if let t = chain.dropFirst().first(where: { l in terminals.contains { l.name.caseInsensitiveCompare($0) == .orderedSame || l.path.contains("/\($0).app/") } }) {
            return .terminal(app: appName(t) ?? t.name)
        }
        if names.contains(where: { shells.contains($0) }) {
            return .terminal(app: chain.dropFirst().compactMap(appName).first ?? "a terminal")
        }
        if let app = chain.dropFirst().first(where: { appName($0) != nil && $0.pid != 1 }) { return .app(name: appName(app)!) }
        if chain.count == 2, chain[1].pid == 1 {
            // Straight under launchd: a system service, an app launched from the Finder, or an orphan.
            if appName(me) != nil { return .app(name: appName(me)!) }
            if ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains(where: { me.path.hasPrefix($0) }) { return .system }
            return .orphan
        }
        return .unknown
    }

    /// "Slack" for anything inside Slack.app.
    static func appName(_ l: Link) -> String? {
        guard let r = l.path.range(of: ".app/") else { return nil }
        let bundle = String(l.path[..<r.lowerBound]) + ".app"
        // The app's own name, which survives the bundle being moved or renamed.
        if let b = Bundle(path: bundle), let n = (b.object(forInfoDictionaryKey: "CFBundleDisplayName") ?? b.object(forInfoDictionaryKey: "CFBundleName")) as? String, !n.isEmpty { return n }
        return (String(l.path[..<r.lowerBound]) as NSString).lastPathComponent
    }

    public static func describe(_ s: Starter) -> String {
        switch s {
        case .launchJob(let label, let plist):
            return "A background job (\(label)) that launchd starts at login or boot and restarts if it stops. Set up by \((plist as NSString).abbreviatingWithTildeInPath)."
        case .terminal(let app): return "Started from a command line in \(app), by you or a script you ran."
        case .app(let name): return "Started by \(name)."
        case .system: return "A macOS service that macOS starts when something needs it."
        case .orphan: return "Whatever started it has quit, so launchd took it over. Nothing restarts it if you stop it."
        case .unknown: return "Not clear from its parents."
        }
    }

    // MARK: Virtual machines

    /// What runs a virtual machine process, from its own name and path and the processes around.
    public static func vmKind(name: String, path: String, args: [String], running: [String],
                              colimaHome: Bool = FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.colima/_lima")) -> String? {
        let all = ([name, path] + args.prefix(3)).joined(separator: " ").lowercased()
        let isVM = all.contains("virtualization.virtualmachine") || all.contains("qemu-system") || all.contains("com.docker.virtualization")
            || all.contains("com.docker.hyperkit")
        guard isVM || all.contains("limactl") || all.contains("orbstack") else { return nil }
        let around = running.map { $0.lowercased() }
        if all.contains("colima") || around.contains(where: { $0.contains("colima") })
            || around.contains(where: { $0.contains("limactl") }) && colimaHome { return "Colima" }
        if around.contains(where: { $0.contains("limactl") }) || all.contains("lima") { return "Lima" }
        if around.contains(where: { $0.contains("orbstack") }) { return "OrbStack" }
        if around.contains(where: { $0.contains("rancher") }) { return "Rancher Desktop" }
        if around.contains(where: { $0.contains("com.docker") || $0 == "docker desktop" }) { return "Docker Desktop" }
        if around.contains(where: { $0.contains("podman") }) { return "Podman" }
        if around.contains(where: { $0.contains("utm") && !$0.contains("textinput") }) { return "UTM" }
        return isVM ? "a virtual machine" : nil
    }

    /// One container, from `docker ps` and `docker stats`.
    public struct Container: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var image: String
        /// Compose project, when it was started by docker compose.
        public var project: String
        /// The folder the compose file is in, with the home folder as "~".
        public var folder: String
        public var status: String
        public var cpu: Double
        public var memory: String
    }

    /// `docker ps --format '{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.Label "com.docker.compose.project"}}\t{{.Label "com.docker.compose.project.working_dir"}}\t{{.Status}}'`
    /// joined with `docker stats --no-stream --format '{{.ID}}\t{{.CPUPerc}}\t{{.MemUsage}}'`, busiest first.
    public static func containers(ps: String, stats: String, home: String = NSHomeDirectory()) -> [Container] {
        var usage: [String: (Double, String)] = [:]
        for line in stats.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3 else { continue }
            let cpu = Double(f[1].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "").replacingOccurrences(of: ",", with: ".")) ?? 0
            usage[String(f[0].prefix(12))] = (cpu, f[2].components(separatedBy: " / ").first ?? f[2])
        }
        return ps.split(separator: "\n").compactMap { line -> Container? in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 6 else { return nil }
            var folder = f[4]
            if !home.isEmpty, folder.hasPrefix(home) { folder = "~" + folder.dropFirst(home.count) }
            let u = usage[String(f[0].prefix(12))]
            return Container(id: f[0], name: f[1], image: f[2], project: f[3], folder: folder, status: f[5], cpu: u?.0 ?? 0, memory: u?.1 ?? "")
        }.sorted { $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.name < $1.name }
    }

    // MARK: Network

    /// Ports it listens on and how many connections it has, from `lsof -nP -a -p <pid> -i -F n`
    /// (lines "nhost:port" for listeners, "nlocal->remote" for connections).
    public static func network(lsof: String) -> (listening: [String], connections: Int, remotes: [String]) {
        var listening: [String] = []
        var connections = 0
        var remotes: [String: Int] = [:]
        for line in lsof.split(separator: "\n") where line.hasPrefix("n") {
            let n = String(line.dropFirst())
            if let r = n.range(of: "->") {
                connections += 1
                let remote = String(n[r.upperBound...])
                let host = remote.lastIndex(of: ":").map { String(remote[..<$0]) } ?? remote
                remotes[host, default: 0] += 1
            } else if let colon = n.lastIndex(of: ":") {
                let port = String(n[n.index(after: colon)...])
                if port != "*", !listening.contains(port) { listening.append(port) }
            }
        }
        return (listening, connections, remotes.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(5).map(\.key))
    }

    /// Arguments that look like secrets (tokens, passwords, keys) shown as "•••", so the
    /// window can be screenshotted.
    public static func redact(_ args: [String]) -> [String] {
        let secretFlag = try! NSRegularExpression(pattern: "(token|secret|pass|pwd|apikey|api-key|api_key|auth|key|credential|cookie)", options: .caseInsensitive)
        var out: [String] = []
        var hideNext = false
        for a in args {
            if hideNext { out.append("•••"); hideNext = false; continue }
            let range = NSRange(a.startIndex..., in: a)
            if a.hasPrefix("-"), secretFlag.firstMatch(in: a, range: range) != nil {
                if let eq = a.firstIndex(of: "=") { out.append(String(a[...eq]) + "•••") } else { out.append(a); hideNext = true }
                continue
            }
            if let eq = a.firstIndex(of: "="), secretFlag.firstMatch(in: String(a[..<eq]), range: NSRange(location: 0, length: a.distance(from: a.startIndex, to: eq))) != nil {
                out.append(String(a[...eq]) + "•••"); continue
            }
            // A URL with a password in it.
            if let r = a.range(of: "://"), let at = a[r.upperBound...].firstIndex(of: "@"), a[r.upperBound..<at].contains(":") {
                out.append(String(a[..<r.upperBound]) + "•••@" + String(a[a.index(after: at)...])); continue
            }
            out.append(a)
        }
        return out
    }
}

/// Reads a process's origin off this Mac. Slow parts (docker, lsof) run with time limits.
public enum ProcessTracer {
    public static func link(_ pid: Int32) -> (link: ProcessOrigin.Link, parent: Int32)? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else {
            return pid == 1 ? (ProcessOrigin.Link(pid: 1, name: "launchd", path: "/sbin/launchd", started: nil), 0) : nil
        }
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        let path = n > 0 ? String(cString: buf) : ""
        let comm = withUnsafeBytes(of: info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let short = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        // The executable's own name: the kernel's name can be a title the process set itself ("2.1.339").
        let name = !path.isEmpty ? (path as NSString).lastPathComponent : !short.isEmpty ? short : comm
        let started = info.pbi_start_tvsec > 0 ? Date(timeIntervalSince1970: Double(info.pbi_start_tvsec)) : nil
        return (ProcessOrigin.Link(pid: pid, name: name, path: path, started: started), Int32(info.pbi_ppid))
    }

    /// Launch agents and daemons on this Mac: label → (program arguments, plist path).
    public static func launchJobs() -> [String: (args: [String], plist: String)] {
        let dirs = [NSHomeDirectory() + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"]
        var out: [String: (args: [String], plist: String)] = [:]
        for d in dirs {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? [] where f.hasSuffix(".plist") {
                let p = d + "/" + f
                guard let dict = NSDictionary(contentsOfFile: p), let label = dict["Label"] as? String else { continue }
                if let a = dict["ProgramArguments"] as? [String], !a.isEmpty { out[label] = (a, p) }
                else if let prog = dict["Program"] as? String { out[label] = ([prog], p) }
            }
        }
        return out
    }

    /// Runs a tool and returns what it printed, or nil when it failed or ran past `timeout`.
    public static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 10) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + NSHomeDirectory() + "/.docker/bin:" + (env["PATH"] ?? "")
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        var data = Data()
        let reader = DispatchQueue(label: "tracer.read")
        reader.async { data = out.fileHandleForReading.readDataToEndOfFile() }
        if done.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); return nil }
        reader.sync {}
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static var docker: String? {
        ["/opt/homebrew/bin/docker", "/usr/local/bin/docker", NSHomeDirectory() + "/.docker/bin/docker",
         "/Applications/Docker.app/Contents/Resources/bin/docker", NSHomeDirectory() + "/.orbstack/bin/docker",
         NSHomeDirectory() + "/.rd/bin/docker"].first { isTrustedExecutable($0) }
    }

    /// A program outside the system folders this app may run as the user: executable, and the
    /// file it really is (links followed) owned by root or by this user and writable by no one
    /// else. /usr/local and /opt/homebrew can belong to another admin on the Mac, who could
    /// otherwise leave a "docker" there that runs as whoever opens System Sentinel.
    public static func isTrustedExecutable(_ path: String, uid: uid_t = getuid()) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: path) else { return false }
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
        return (st.st_uid == 0 || st.st_uid == uid) && (st.st_mode & (S_IWGRP | S_IWOTH)) == 0
    }

    public static func containers() -> [ProcessOrigin.Container]? {
        guard let d = docker,
              let ps = run(d, ["ps", "--format", "{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.Label \"com.docker.compose.project\"}}\t{{.Label \"com.docker.compose.project.working_dir\"}}\t{{.Status}}"]),
              let stats = run(d, ["stats", "--no-stream", "--format", "{{.ID}}\t{{.CPUPerc}}\t{{.MemUsage}}"], timeout: 15)
        else { return nil }
        return ProcessOrigin.containers(ps: ps, stats: stats)
    }

    public static func restart(container: String) -> Bool {
        guard let d = docker else { return false }
        return run(d, ["restart", container], timeout: 60) != nil
    }

    public static func network(_ pid: Int32) -> (listening: [String], connections: Int, remotes: [String])? {
        // lsof exits 1 when the process has no sockets: that is "none", not a failure.
        ProcessOrigin.network(lsof: run("/usr/sbin/lsof", ["-nP", "-a", "-p", "\(pid)", "-i", "-F", "n"], timeout: 5) ?? "")
    }
}
