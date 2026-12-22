import Foundation
import os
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

    /// Whose installation this is (OrganizationName, e.g. "Capitec Bank"): shown under the
    /// app's name, in About and in copied details, so support can tell at a glance.
    static var organization: String? { string("OrganizationName") }
    /// How to reach IT support (SupportContact): an email address, a web address or words such
    /// as "Call 0800 123 456". Shown in About, with a button when it is an address.
    static var supportContact: String? { string("SupportContact") }
    /// Where SupportContact goes when clicked: mailto for an email address, the page for a web address.
    static var supportURL: URL? {
        guard let c = supportContact else { return nil }
        if c.contains("@"), !c.contains(" "), !c.hasPrefix("http") { return URL(string: "mailto:" + (c.hasPrefix("mailto:") ? String(c.dropFirst(7)) : c)) }
        if c.hasPrefix("https://") || c.hasPrefix("http://") { return URL(string: c) }
        return nil
    }

    /// Every key a configuration profile can set for System Sentinel.
    static let allKeys = ["OrganizationName", "SupportContact", "DisableSelfUpdate", "DisableExplain", "DisablePublicDNSLookups", "DisableISPLookup",
                          "InternalDomains", "DisableProcessControl", "DisableAdminActions", "PacketCapture", "autoUpdateCheck",
                          "UpdateURL", "MetricsBucket", "MetricsRegion", "MetricsTrustAnchorARN", "MetricsProfileARN", "MetricsRoleARN",
                          "MetricsCertificateIssuer", "MetricsPaused", "DisableThreatListDownload", "ThreatListURL", "WatchCountries"] + fleetPolicyKeys + cleanupDefaultKeys
    /// A configuration profile sets something for System Sentinel: an organisation manages this
    /// installation (a Mac merely enrolled in MDM does not count).
    static var isManaged: Bool { allKeys.contains(where: isSet) }
    /// "Managed by Capitec Bank", or "Managed by your organisation" without OrganizationName.
    static var managedLabel: String { "Managed by " + (organization ?? "your organisation") }
    /// What the organisation turned off, in words.
    static var restrictions: [String] {
        var r: [String] = []
        if noSelfUpdate { r.append("Self-update (IT deploys versions)") }
        if noExplain { r.append("Explain with ChatGPT") }
        if noPublicDNS { r.append("Public DNS lookups") }
        if noISPLookup { r.append("Internet provider lookup") }
        if noProcessControl { r.append("Killing or slowing apps") }
        if noAdminActions { r.append("Admin password actions") }
        if packetCapture == false { r.append("Packet capture") }
        if noThreatListDownload { r.append("Threat list downloads (built-in lists only)") }
        return r
    }
    /// Fleet metrics in one line, for support.
    static var fleetStatus: String {
        if !metricsConfigured { return "Not set up" }
        if metricsSetup.setup == nil { return "Incomplete: missing \(metricsSetup.missing.joined(separator: ", "))" }
        if metricsPaused { return "Paused by IT" }
        return "On, sending to \(metricsBucket ?? "?")" + (sendNetworkReports ? ", network checks too" : "")
    }
    /// The lines About copies and the diagnostics carry.
    static var supportLines: [(String, String)] {
        guard isManaged else { return [] }
        var l = [("Managed by", organization ?? "An organisation (no OrganizationName set)"), ("Fleet metrics", fleetStatus)]
        if let c = supportContact { l.append(("IT support", c)) }
        if let u = updateURL { l.append(("Updates from", u.absoluteString)) }
        let r = restrictions
        if !r.isEmpty { l.append(("Turned off by IT", r.joined(separator: ", "))) }
        return l
    }

    /// No update checks, installs, reinstalls or "share with a friend": IT deploys versions.
    static var noSelfUpdate: Bool { on("DisableSelfUpdate") }
    /// No "Explain with ChatGPT".
    static var noExplain: Bool { on("DisableExplain") }
    /// The DNS map asks only this Mac's own DNS servers: no 1.1.1.1, 8.8.8.8, DNS over HTTPS
    /// or walk from the root servers, so no name typed in reaches anyone outside.
    static var noPublicDNS: Bool { on("DisablePublicDNSLookups") }
    /// No internet provider lookup for fleet metrics: no ip.zscaler.com, 1.1.1.1/cdn-cgi/trace or
    /// Team Cymru request, so no provider, AS number or public address is sent.
    static var noISPLookup: Bool { on("DisableISPLookup") }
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
    /// No threat list downloads (Tor Project, abuse.ch, Spamhaus, Emerging Threats): the network
    /// maps use the lists built into the app, and ThreatListURL if set.
    static var noThreatListDownload: Bool { on("DisableThreatListDownload") }
    /// The organisation's own list of addresses to flag (ThreatListURL): an https file with one
    /// address or CIDR range a line, downloaded once a day.
    static var threatListURL: URL? {
        guard let s = string("ThreatListURL"), s.lowercased().hasPrefix("https://") else { return nil }
        return URL(string: s)
    }
    /// The countries flagged on the network maps (WatchCountries, an array of two-letter codes).
    /// nil: the default (countries under broad US or EU sanctions).
    static var watchCountries: Set<String>? {
        let key = "WatchCountries" as CFString
        guard CFPreferencesAppValueIsForced(key, domain) else { return nil }
        let v = CFPreferencesCopyAppValue(key, domain)
        let list = (v as? [String]) ?? (v as? String).map { $0.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init) } ?? []
        return Set(list.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.filter { $0.count == 2 })
    }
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
    /// Where to get the app by hand when an update cannot install itself: the latest DMG on
    /// GitHub, or System-Sentinel.dmg in the organisation's update folder (publish-s3.sh puts it there).
    static var manualDownload: URL { updateURL.map { $0.appendingPathComponent(Updates.dmgName) } ?? Updates.latestDMG }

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
    static let cleanupDefaultKeys = ["DefaultCleanupCategories", "DefaultCleanupAges", "DefaultCleanupSchedule",
                                     "DefaultCleanupLowSpacePercent", "DefaultCleanupEmptyTrash", "DefaultCleanupTrashKeepDays"]
    /// Automatic clean-up as the organisation would like it to start: a starting point each
    /// person can change, not a lock. Used only until they save their own choice.
    static var cleanupDefaults: CleanupSettings? {
        func value(_ k: String) -> Any? {
            CFPreferencesAppValueIsForced(k as CFString, domain) ? CFPreferencesCopyAppValue(k as CFString, domain) : nil
        }
        let cats = value("DefaultCleanupCategories")
        let list = (cats as? [String]) ?? (cats as? String).map { $0.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init) }
        let ages = (value("DefaultCleanupAges") as? [String: Any])?.compactMapValues { ($0 as? NSNumber)?.intValue ?? Int("\($0)") }
        return CleanupSettings.managedDefaults(categories: list, ages: ages, schedule: string("DefaultCleanupSchedule"),
                                               lowSpacePercent: int("DefaultCleanupLowSpacePercent"),
                                               emptyTrash: flag("DefaultCleanupEmptyTrash"), trashKeepDays: int("DefaultCleanupTrashKeepDays"))
    }
    static func isSet(_ key: String) -> Bool { CFPreferencesAppValueIsForced(key as CFString, domain) }

    struct MetricsSetup: Equatable {
        var bucket, region, trustAnchor, profile, role, issuer: String
    }
    /// Everything uploads need, or nil with the names of what is missing.
    static var metricsSetup: (setup: MetricsSetup?, missing: [String]) {
        let keys = ["MetricsBucket", "MetricsRegion", "MetricsTrustAnchorARN", "MetricsProfileARN", "MetricsRoleARN", "MetricsCertificateIssuer"]
        let v = keys.map(string)
        var missing = zip(keys, v).filter { $0.1 == nil }.map(\.0)
        // Bucket and region become part of host names: a value that is not one is not used.
        if let b = v[0], !FleetPolicy.isValidBucket(b) { missing.append("MetricsBucket (not a valid bucket name)") }
        if let r = v[1], !FleetPolicy.isValidRegion(r) { missing.append("MetricsRegion (not a valid region)") }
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
        if isManaged {
            Log.policy.notice("managed settings applied: processControl \(noProcessControl ? "off" : "on", privacy: .public), adminActions \(noAdminActions ? "off" : "on", privacy: .public), selfUpdate \(noSelfUpdate ? "off" : "on", privacy: .public), packetCapture \(packetCapture.map { $0 ? "on" : "off" } ?? "unset", privacy: .public), fleet \(fleetStatus, privacy: .private)")
            if updateURLInvalid { Log.policy.error("UpdateURL is set but is not an https folder URL; updates come from GitHub") }
            let missing = metricsSetup.missing
            if metricsConfigured, !missing.isEmpty {
                Log.policy.error("fleet metrics incomplete: \(missing.joined(separator: ", "), privacy: .public)")
            }
        }
        Task { @MainActor in NetWatchStore.shared.applyPolicy() }
    }

    static let off = "Turned off by your organisation."
}
