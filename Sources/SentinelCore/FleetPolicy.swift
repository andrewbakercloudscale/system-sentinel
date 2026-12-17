import CryptoKit
import Foundation

/// What the organisation lets a fleet report carry, how often reports go and how long unsent
/// ones are kept. Set by MDM (Managed.fleetPolicy in the app); every part defaults to what the
/// app did before these settings existed. docs/ENTERPRISE.md, "Data collection controls".
public struct FleetPolicy: Equatable, Sendable {
    /// Per-app rows (name, version, CPU, memory, graphics, page-ins), and the names of whatever
    /// started many processes (the count of starts stays).
    public var apps = true
    /// Crashes and out-of-memory events, by program and version.
    public var crashes = true
    /// The per-minute network rows (link, VPN client, Wi-Fi signal, speeds, delays).
    public var network = true
    /// The 6-hourly folder scan (folder sizes, what could be cleaned). Free space stays.
    public var storageScan = true
    /// Send a salted hash instead of the serial number.
    public var anonymous = false
    /// The organisation's own salt for that hash; nil uses `defaultSalt`.
    public var salt: String?
    /// Minutes between uploads; reports are still built every 2 minutes and go together.
    public var uploadMinutes = 2
    /// Days of use unsent reports are kept on the Mac before the oldest go.
    public var queueDays = 7

    public init() {}

    public static let uploadRange = 2...60
    public static let queueDaysRange = 1...14
    /// Used when anonymous is on and no salt is set. Public, so anyone holding a serial number
    /// can work out its ID: set MetricsAnonymousSalt to a secret of your own to prevent that.
    public static let defaultSalt = "SystemSentinel-fleet-anonymous-v1"

    /// "ANON" and 16 capital hex digits: 20 characters of A-Z and 0-9, the shape the merge job
    /// and the console accept as a device ID. The same Mac and salt always give the same ID, so
    /// a Mac's reports still line up over time.
    public static func anonymousID(serial: String, salt: String?) -> String {
        let key = SymmetricKey(data: Data((salt?.isEmpty == false ? salt! : defaultSalt).utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(serial.uppercased().utf8), using: key)
        return "ANON" + mac.prefix(8).map { String(format: "%02X", $0) }.joined()
    }

    /// The ID a report carries for this Mac.
    public func deviceID(serial: String) -> String {
        anonymous ? Self.anonymousID(serial: serial, salt: salt) : serial
    }

    /// The ID grouped in fours so a person can read it out over the phone:
    /// "ANON 1A2B 3C4D 5E6F 7A8B". A serial number is left as it is. The console accepts either form.
    public static func spoken(_ id: String) -> String {
        guard id.hasPrefix("ANON"), id.count == 20 else { return id }
        let hex = Array(id.dropFirst(4))
        return "ANON " + stride(from: 0, to: 16, by: 4).map { String(hex[$0..<$0 + 4]) }.joined(separator: " ")
    }

    /// The ID back from what someone typed or read out: spaces and dashes dropped, capitals.
    public static func unspoken(_ text: String) -> String {
        text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
    }

    /// The report with what the organisation turned off taken out. Safe to apply twice.
    public func apply(_ r: FleetReport) -> FleetReport {
        var r = r
        if !apps { r.apps = []; r.starts?.top = [] }
        if !crashes { r.crashes = [] }
        if !network { r.network = [] }
        if !storageScan { r.storage?.scan = nil }
        return r
    }

    /// Unsent reports kept on the Mac: one per 2 minutes of use, so the default 7 days is 5040.
    public var queueLimit: Int { queueDays * Int(86_400 / Fleet.window) }
    /// Wait between uploads, seconds, for FleetSend.due. 0 at the default 2 minutes: each report
    /// goes as it is made. Otherwise 30 seconds short, because a report is sealed a few seconds
    /// either side of its window's end, so a 10 minute setting does not slip to 12.
    public var uploadEvery: TimeInterval { uploadMinutes <= 2 ? 0 : TimeInterval(uploadMinutes * 60 - 30) }

    /// MetricsBucket as S3 names buckets: 3 to 63 lower-case letters, digits, dots and hyphens,
    /// starting and ending with a letter or digit. It goes into a host name, so anything else
    /// (a slash, "@", "#", a port) could point the signed upload at another server.
    public static func isValidBucket(_ s: String) -> Bool {
        s.range(of: #"\A[a-z0-9][a-z0-9.\-]{1,61}[a-z0-9]\z"#, options: .regularExpression) != nil && !s.contains("..")
    }

    /// MetricsRegion as AWS names regions (af-south-1, us-gov-west-1): it too goes into host names.
    public static func isValidRegion(_ s: String) -> Bool {
        s.range(of: #"\A[a-z]{2}(-[a-z]+)+-[0-9]{1,2}\z"#, options: .regularExpression) != nil
    }
}
