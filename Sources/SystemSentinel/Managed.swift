import Foundation
import SentinelCore

/// Settings an organisation sets with a configuration profile (MDM) for the domain
/// consulting.cloudscale.systemsentinel. A person cannot change them in the app.
/// docs/ENTERPRISE.md lists them with an example profile.
enum Managed {
    private static let domain = (Bundle.main.bundleIdentifier ?? "consulting.cloudscale.systemsentinel") as CFString

    /// Only a value a configuration profile forces. Not UserDefaults: launch arguments
    /// (`--args -DisableSelfUpdate NO`) and `defaults write` would override the profile there.
    private static func on(_ key: String) -> Bool {
        guard CFPreferencesAppValueIsForced(key as CFString, domain) else { return false }
        let v = CFPreferencesCopyAppValue(key as CFString, domain)
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String { return ["1", "true", "yes"].contains(s.lowercased()) }
        return false
    }

    /// No update checks, installs, reinstalls or "share with a friend": IT deploys versions.
    static var noSelfUpdate: Bool { on("DisableSelfUpdate") }
    /// No "Explain with ChatGPT".
    static var noExplain: Bool { on("DisableExplain") }
    /// The DNS map asks only this Mac's own DNS servers: no 1.1.1.1, 8.8.8.8, DNS over HTTPS
    /// or walk from the root servers, so no name typed in reaches anyone outside.
    static var noPublicDNS: Bool { on("DisablePublicDNSLookups") }
    /// The organisation's internal domains (InternalDomains, an array of strings, e.g.
    /// "corp.example.com"). Names under them are never sent to public DNS, on or off the VPN.
    static var internalDomains: [String] {
        let key = "InternalDomains" as CFString
        guard CFPreferencesAppValueIsForced(key, domain) else { return [] }
        let v = CFPreferencesCopyAppValue(key, domain)
        let list = (v as? [String]) ?? (v as? String).map { $0.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init) } ?? []
        return list.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .")).lowercased() }.filter { !$0.isEmpty }
    }
    /// No killing, auto-killing, quit rules or lowering priority of any process.
    static var noProcessControl: Bool { on("DisableProcessControl") }
    /// No admin password prompts at all: no root kills, purge, Low Power Mode, Checkup admin
    /// fixes or removing system launch items, and no sudo commands typed into Terminal.
    static var noAdminActions: Bool { on("DisableAdminActions") }
    /// The packet capture helper: true sets it up at launch (pre-approve it with a managed login
    /// item rule for its label, docs/ENTERPRISE.md), false removes it and hides the setup.
    static var packetCapture: Bool? { flag("PacketCapture") }

    /// The organisation's own update server (UpdateURL, an https folder such as an S3 bucket
    /// holding latest.json and the release zips). nil: GitHub. A value that is not an https
    /// URL counts as none set, and Settings says so.
    static var updateURL: URL? {
        let key = "UpdateURL" as CFString
        guard CFPreferencesAppValueIsForced(key, domain), let s = CFPreferencesCopyAppValue(key, domain) as? String else { return nil }
        return Updates.serverURL(s)
    }
    /// UpdateURL is set but is not a usable https URL.
    static var updateURLInvalid: Bool {
        let key = "UpdateURL" as CFString
        guard CFPreferencesAppValueIsForced(key, domain), let s = CFPreferencesCopyAppValue(key, domain) as? String else { return false }
        return Updates.serverURL(s) == nil
    }
    /// Where updates come from.
    static var updateSource: Updates.Source { updateURL.map { .server($0) } ?? .gitHub }

    /// Fleet metrics: the S3 bucket this Mac's reports go to (MetricsBucket). Uploads also need
    /// MetricsRegion, MetricsTrustAnchorARN, MetricsProfileARN, MetricsRoleARN and
    /// MetricsCertificateIssuer (metrics/COLLECTOR.md). No bucket: nothing is sent.
    static var metricsBucket: String? { string("MetricsBucket") }
    static var metricsConfigured: Bool { metricsBucket != nil }
    /// IT's off switch without removing the profile: MetricsPaused true stops sending (and the
    /// faster network test). Reports already waiting stay on the Mac until it is turned back on.
    static var metricsPaused: Bool { on("MetricsPaused") }
    /// Whether finished network checks (report, summary, capture) go to the fleet bucket for
    /// support. On by default when fleet metrics are set up; off with anonymous reports, since a
    /// network report names this Mac. docs/ENTERPRISE.md, "Network fault check and packet capture".
    static var sendNetworkReports: Bool {
        (flag("MetricsSendNetworkReports") ?? true) && !(flag("MetricsAnonymous") ?? false) && !metricsPaused && metricsSetup.setup != nil
    }

    /// What fleet reports carry, how often they go and how long unsent ones stay on the Mac.
    /// Every key is optional; one the profile does not force keeps the default (everything
    /// collected, serial number sent, each report as it is made, 7 days kept).
    /// docs/ENTERPRISE.md, "Data collection controls".
    static var fleetPolicy: FleetPolicy {
        var p = FleetPolicy()
        p.apps = flag("MetricsCollectApps") ?? true
        p.crashes = flag("MetricsCollectCrashes") ?? true
        p.network = flag("MetricsCollectNetwork") ?? true
        p.storageScan = flag("MetricsCollectStorageScan") ?? true
        p.anonymous = flag("MetricsAnonymous") ?? false
        p.salt = string("MetricsAnonymousSalt")
        if let m = int("MetricsUploadMinutes") { p.uploadMinutes = min(max(m, FleetPolicy.uploadRange.lowerBound), FleetPolicy.uploadRange.upperBound) }
        if let d = int("MetricsQueueDays") { p.queueDays = min(max(d, FleetPolicy.queueDaysRange.lowerBound), FleetPolicy.queueDaysRange.upperBound) }
        return p
    }
    /// Which of the data collection keys the profile sets, for Settings.
    static let fleetPolicyKeys = ["MetricsCollectApps", "MetricsCollectCrashes", "MetricsCollectNetwork", "MetricsCollectStorageScan",
                                  "MetricsAnonymous", "MetricsAnonymousSalt", "MetricsUploadMinutes", "MetricsQueueDays",
                                  "MetricsSendNetworkReports"]
    static func isSet(_ key: String) -> Bool { CFPreferencesAppValueIsForced(key as CFString, domain) }

    struct MetricsSetup: Equatable {
        var bucket, region, trustAnchor, profile, role, issuer: String
    }
    /// Everything uploads need, or nil with the names of what is missing.
    static var metricsSetup: (setup: MetricsSetup?, missing: [String]) {
        let keys = ["MetricsBucket", "MetricsRegion", "MetricsTrustAnchorARN", "MetricsProfileARN", "MetricsRoleARN", "MetricsCertificateIssuer"]
        let v = keys.map(string)
        let missing = zip(keys, v).filter { $0.1 == nil }.map(\.0)
        guard missing.isEmpty else { return (nil, missing) }
        return (MetricsSetup(bucket: v[0]!, region: v[1]!, trustAnchor: v[2]!, profile: v[3]!, role: v[4]!, issuer: v[5]!), [])
    }

    /// A forced boolean, or nil when the profile does not set it (unlike `on`, which reads
    /// "not set" as false).
    private static func flag(_ key: String) -> Bool? {
        guard CFPreferencesAppValueIsForced(key as CFString, domain) else { return nil }
        let v = CFPreferencesCopyAppValue(key as CFString, domain)
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = (v as? String)?.lowercased() {
            if ["1", "true", "yes"].contains(s) { return true }
            if ["0", "false", "no"].contains(s) { return false }
        }
        return nil
    }

    private static func int(_ key: String) -> Int? {
        guard CFPreferencesAppValueIsForced(key as CFString, domain) else { return nil }
        let v = CFPreferencesCopyAppValue(key as CFString, domain)
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    private static func string(_ key: String) -> String? {
        guard CFPreferencesAppValueIsForced(key as CFString, domain),
              let s = (CFPreferencesCopyAppValue(key as CFString, domain) as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return s
    }

    /// At launch.
    static func apply() {
        Safety.processControlOff = noProcessControl
        Safety.adminActionsOff = noAdminActions
        Task { @MainActor in NetWatchStore.shared.applyPolicy() }
    }

    static let off = "Turned off by your organisation."
}
