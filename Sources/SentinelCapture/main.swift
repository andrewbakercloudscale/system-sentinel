import CryptoKit
import Foundation
import Security
import SentinelCore

// The packet capture helper: a launchd daemon (Contents/Library/LaunchDaemons), registered by
// the app with SMAppService and approved once by an admin or by MDM. It runs as root because
// only root may capture with each packet's app attached (pktap).
//
// It is deliberately narrow, so it can never be a way to root:
// - one capture call whose only argument is its length, held to 1 to 30 minutes; the filter, the
//   192-byte headers and the 32 MB cap are fixed here (NetCapture), so no caller can widen what is
//   captured or run anything else;
// - it answers only System Sentinel itself, signed by the same team as this helper;
// - the file goes back over XPC as bytes and is deleted: nothing is left on disk, nothing is
//   uploaded, and the user decides whether to share it.

let tcpdump = "/usr/sbin/tcpdump"
let workDir = "/private/var/run/sentinel-capture"

/// Only the app, signed like this helper: same Developer ID team, else the same certificate.
func callerRequirement() -> String? {
    var me: SecCode?
    var stat: SecStaticCode?
    var info: CFDictionary?
    guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
          SecCodeCopyStaticCode(me, [], &stat) == errSecSuccess, let stat,
          SecCodeCopySigningInformation(stat, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let d = info as? [String: Any] else { return nil }
    let app = #"identifier "consulting.cloudscale.systemsentinel""#
    if let team = d[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty {
        return #"\#(app) and anchor apple generic and certificate leaf[subject.OU] = "\#(team)""#
    }
    if let certs = d[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first {
        let hash = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02X", $0) }.joined()
        return #"\#(app) and certificate leaf = H"\#(hash)""#
    }
    return nil   // ad-hoc: no way to tell the app from anything else, so answer nobody
}

final class Service: NSObject, CaptureService {
    static let lock = NSLock()
    nonisolated(unsafe) static var busy = false

    nonisolated(unsafe) static var stopping = false

    func stop() {
        Self.lock.lock(); Self.stopping = true; Self.lock.unlock()
    }

    func capture(seconds: Int, withReply reply: @escaping (Data?, String?) -> Void) {
        Self.lock.lock()
        if Self.busy { Self.lock.unlock(); reply(nil, "A capture is already running."); return }
        Self.busy = true
        Self.stopping = false
        Self.lock.unlock()
        defer {
            Self.lock.lock(); Self.busy = false; Self.lock.unlock()
            Idle.touch()
        }
        do { reply(try Self.run(seconds: NetCapture.allowed(seconds)), nil) } catch { reply(nil, "\(error)") }
    }

    struct Failure: Error, CustomStringConvertible { let description: String }

    static func run(seconds: Int) throws -> Data {
        let fm = FileManager.default
        // A root-only folder of its own: never a path anyone else could have placed or linked.
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: workDir, isDirectory: &isDir), !isDir.boolValue || (try? fm.destinationOfSymbolicLink(atPath: workDir)) != nil {
            try fm.removeItem(atPath: workDir)
        }
        try fm.createDirectory(atPath: workDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700, .ownerAccountID: 0])
        chmod(workDir, 0o700)
        let file = workDir + "/\(UUID().uuidString).pcapng"
        defer { try? fm.removeItem(atPath: file) }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: tcpdump)
        p.arguments = NetCapture.tcpdumpArgs(to: file)
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let end = Date().addingTimeInterval(TimeInterval(seconds))
        while p.isRunning && Date() < end {
            usleep(250_000)
            lock.lock(); let stop = stopping; lock.unlock()
            if stop { break }
            let size = (try? fm.attributesOfItem(atPath: file)[.size] as? Int) ?? 0
            if size >= NetCapture.maxBytes { break }
        }
        if p.isRunning { p.interrupt() }   // SIGINT: tcpdump writes out what it has and exits
        let stop = Date().addingTimeInterval(5)
        while p.isRunning && Date() < stop { usleep(100_000) }
        if p.isRunning { p.terminate() }
        p.waitOffMain()
        guard let data = fm.contents(atPath: file), !data.isEmpty else {
            let why = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw Failure(description: "tcpdump wrote nothing. " + why.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return data
    }
}

/// Launched on demand by launchd; leaves a minute after the last capture.
enum Idle {
    static let lock = NSLock()
    nonisolated(unsafe) static var last = Date()
    static func touch() { lock.lock(); last = Date(); lock.unlock() }
    static func watch() {
        Thread.detachNewThread {
            while true {
                sleep(10)
                lock.lock(); let idle = Date().timeIntervalSince(last); lock.unlock()
                Service.lock.lock(); let busy = Service.busy; Service.lock.unlock()
                if !busy && idle > 60 { exit(0) }
            }
        }
    }
}

final class Listener: NSObject, NSXPCListenerDelegate {
    let requirement: String?
    init(requirement: String?) { self.requirement = requirement }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        guard let requirement else { return false }
        c.setCodeSigningRequirement(requirement)
        c.exportedInterface = NSXPCInterface(with: CaptureService.self)
        c.exportedObject = Service()
        c.resume()
        Idle.touch()
        return true
    }
}

let delegate = Listener(requirement: callerRequirement())
let listener = NSXPCListener(machServiceName: NetCapture.machService)
listener.delegate = delegate
listener.resume()
Idle.watch()
RunLoop.main.run()
