import Foundation
import IOKit
import Network
import os
import Security
import SentinelCore

/// Sends queued fleet reports to the organisation's S3 bucket, signed in with this Mac's
/// certificate (metrics/README.md). Light on the network: one small gzipped request every
/// 2 minutes over a kept-open connection, every 10 minutes on a hotspot or Low Data Mode,
/// a sign-in once an hour, and backing off when it fails.
@MainActor
final class FleetUploader: ObservableObject {
    @Published private(set) var lastSent: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var pending = 0
    /// Bytes sent since the app started (requests, not counting TLS).
    @Published private(set) var sentBytes = 0
    @Published private(set) var metered = false
    /// Network check folders now in the bucket (by folder name), and the last failure sending one.
    @Published private(set) var reportsSent: Set<String> = []
    @Published private(set) var reportError: String?
    /// The app's one uploader, for the network check to hand its report to.
    private(set) static weak var current: FleetUploader?
    private var sendingReports = false

    let queue: FleetQueue
    private var credentials: AWSDeviceAuth.Credentials?
    private var credentialsFor: Managed.MetricsSetup?
    private var failures = 0
    private var lastTry: Date?
    private var busy = false
    private let path = NWPathMonitor()
    /// One session for the app's life: the connection to S3 stays open between reports, so most
    /// sends skip the TLS handshake. No cookies, no cache.
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpMaximumConnectionsPerHost = 1
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.timeoutIntervalForRequest = 30
        c.waitsForConnectivity = false
        // No redirects: a signed request (and its session token) goes only to the host it was
        // signed for, never on to wherever an answer points.
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }()

    init(dir: URL) {
        queue = FleetQueue(dir: dir, limit: Managed.fleetPolicy.queueLimit)
        pending = queue.count
        path.pathUpdateHandler = { [weak self] p in
            let m = p.isExpensive || p.isConstrained
            let up = p.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                self.metered = m
                if up { self.flush() }
            }
        }
        path.start(queue: .global(qos: .utility))
        Self.current = self
    }

    /// This Mac's serial number: the name in its certificate and in the bucket.
    nonisolated static let serial: String? = {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(s) }
        return IORegistryEntryCreateCFProperty(s, "IOPlatformSerialNumber" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }()

    func add(_ r: FleetReport) {
        queue.limit = Managed.fleetPolicy.queueLimit
        do { try queue.add(r) } catch { lastError = "Could not keep the report: \(error.localizedDescription)" }
        pending = queue.count
        // Every Mac seals its report on the same 2 minute boundary. Sent at once, a big fleet would
        // all hit the bucket in the same second; each Mac waits its own few seconds instead, so
        // 20,000 Macs arrive spread over 90 seconds (about 220 a second, far under S3's limits).
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.spread) { [weak self] in self?.flush() }
    }

    /// This Mac's place in the spread, 0-90 s: the same each time, from its serial number.
    nonisolated static let spread: TimeInterval = {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in (serial ?? UUID().uuidString).utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01B3 }
        return TimeInterval(h % 90_000) / 1000
    }()

    func flush(now: Date = Date()) {
        guard !busy, !Managed.metricsPaused, let setup = Managed.metricsSetup.setup, let device = Self.serial else { return }
        pending = queue.count
        let policy = Managed.fleetPolicy
        guard FleetSend.due(now: now, pending: pending, lastSent: lastSent, metered: metered, failures: failures, lastTry: lastTry,
                            every: policy.uploadEvery) else { return }
        let batch = queue.next(max: FleetSend.batch)
        guard !batch.reports.isEmpty else { queue.remove(batch.files); pending = queue.count; return }
        // Applied again here for reports queued before the organisation changed the profile.
        // The file name stays the serial: the certificate, and so IAM, only allows that name.
        let reports = batch.reports.map { r -> FleetReport in var r = policy.apply(r); r.device.id = policy.deviceID(serial: device); return r }
        busy = true
        lastTry = now
        Task {
            defer { busy = false; pending = queue.count }
            do {
                let body = try FleetSend.body(reports)
                let creds = try await signIn(setup, device: device)
                let key = AWSDeviceAuth.objectKey(device: device, at: Date())
                guard let url = URL(string: "https://\(setup.bucket).s3.\(setup.region).amazonaws.com/\(key)") else { throw AWSDeviceAuth.Failure.badURL }
                let req = AWSDeviceAuth.s3Request(method: "PUT", url: url, region: setup.region, body: body,
                                                  headers: ["content-type": "application/gzip"], credentials: creds)
                let (d, resp) = try await session.data(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    // Expired or refused credentials: sign in again next time.
                    if status == 400 || status == 403 { credentials = nil }
                    throw AWSDeviceAuth.Failure.http(step: "Upload", status: status, body: String(decoding: d.prefix(300), as: UTF8.self))
                }
                queue.remove(batch.files)
                sentBytes += body.count + (req.allHTTPHeaderFields ?? [:]).reduce(0) { $0 + $1.key.count + $1.value.count + 4 }
                lastSent = Date()
                lastError = nil
                failures = 0
                sendNetworkReports()
            } catch {
                failures += 1
                lastError = (error as? AWSDeviceAuth.Failure)?.description ?? error.localizedDescription
                Self.logFailure("upload", error, failures: failures)
            }
        }
    }

    /// Network checks finished on this Mac (in the app, or by the MCP for an assistant) and not yet
    /// sent: each folder's files to netdiag/<serial>/<stamp>/, summary.json last, then a marker so
    /// it goes once. Big captures (up to 32 MB) go even on a metered link: someone asked for help.
    func sendNetworkReports() {
        guard !sendingReports, Managed.sendNetworkReports, let setup = Managed.metricsSetup.setup, let device = Self.serial else { return }
        let root = NetworkStore.supportDir.appendingPathComponent(NetDiag.folderName)
        let dirs = NetDiag.unsent(in: root)
        guard !dirs.isEmpty else { return }
        sendingReports = true
        Task {
            defer { sendingReports = false }
            for dir in dirs.prefix(5) {
                do {
                    let creds = try await signIn(setup, device: device)
                    let stamp = Self.stamp(of: dir)
                    for f in NetDiag.files(in: dir) {
                        let body = try Data(contentsOf: f)
                        let key = NetDiag.key(device: device, stamp: stamp, file: f.lastPathComponent)
                        guard let url = URL(string: "https://\(setup.bucket).s3.\(setup.region).amazonaws.com/\(key)") else { throw AWSDeviceAuth.Failure.badURL }
                        let req = AWSDeviceAuth.s3Request(method: "PUT", url: url, region: setup.region, body: body,
                                                          headers: ["content-type": NetDiag.contentType(f.lastPathComponent)], credentials: creds)
                        let (d, resp) = try await session.data(for: req)
                        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                        guard status == 200 else {
                            if status == 400 || status == 403 { credentials = nil }
                            throw AWSDeviceAuth.Failure.http(step: "Network report upload", status: status, body: String(decoding: d.prefix(300), as: UTF8.self))
                        }
                        sentBytes += body.count
                    }
                    try Data(stamp.utf8).write(to: dir.appendingPathComponent(NetDiag.sentMarker))
                    reportsSent.insert(dir.lastPathComponent)
                    reportError = nil
                } catch {
                    reportError = (error as? AWSDeviceAuth.Failure)?.description ?? error.localizedDescription
                    Self.logFailure("network report upload", error, failures: 1)
                    break
                }
            }
        }
    }

    /// A failed send, to the unified log: the step and HTTP status are public; the server's
    /// answer and other errors are private. Only the first failure in a run and every tenth after,
    /// so a Mac offline for a week does not log every 2 minutes.
    nonisolated static func logFailure(_ what: String, _ error: Error, failures: Int) {
        guard failures == 1 || failures % 10 == 0 else { return }
        if case let AWSDeviceAuth.Failure.http(step, status, _)? = error as? AWSDeviceAuth.Failure {
            Log.fleet.error("\(what, privacy: .public) failed (\(failures, privacy: .public) in a row): \(step, privacy: .public) answered HTTP \(status, privacy: .public)")
        } else {
            Log.fleet.error("\(what, privacy: .public) failed (\(failures, privacy: .public) in a row): \(String(describing: error), privacy: .private)")
        }
    }

    /// The check's time in UTC, from summary.json's start, else the folder's creation date.
    nonisolated static func stamp(of dir: URL) -> String {
        if let d = try? Data(contentsOf: dir.appendingPathComponent(NetDiag.summaryFile)),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let s = o["started"] as? String, let date = ISO8601DateFormatter().date(from: s) { return NetDiag.stamp(date) }
        let made = (try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        return NetDiag.stamp(made)
    }

    /// Temporary credentials, kept until 5 minutes before they run out (an hour).
    private func signIn(_ setup: Managed.MetricsSetup, device: String) async throws -> AWSDeviceAuth.Credentials {
        if let c = credentials, credentialsFor == setup, c.expires.timeIntervalSinceNow > 300 { return c }
        // Never a keychain prompt from a background upload: one that would need it fails instead.
        SecKeychainSetUserInteractionAllowed(false)
        let req: URLRequest
        do {
            defer { SecKeychainSetUserInteractionAllowed(true) }
            let id = try AWSDeviceAuth.identity(issuer: setup.issuer, device: device)
            guard let endpoint = URL(string: "https://rolesanywhere.\(setup.region).amazonaws.com") else { throw AWSDeviceAuth.Failure.badURL }
            req = try AWSDeviceAuth.sessionRequest(endpoint: endpoint, region: setup.region, trustAnchor: setup.trustAnchor,
                                                   profile: setup.profile, role: setup.role, identity: id)
        }
        let (d, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 || status == 201 else {
            throw AWSDeviceAuth.Failure.http(step: "AWS sign-in", status: status, body: String(decoding: d.prefix(300), as: UTF8.self))
        }
        let c = try AWSDeviceAuth.credentials(from: d)
        sentBytes += (req.httpBody?.count ?? 0) + (req.allHTTPHeaderFields ?? [:]).reduce(0) { $0 + $1.key.count + $1.value.count + 4 }
        credentials = c
        credentialsFor = setup
        return c
    }
}

/// Refuses every HTTP redirect for the uploader's session: the redirect's answer is returned
/// as is (a 3xx), which the uploader treats as a failure.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
