import Foundation

/// Plain-English explanations for what network reports show: the short program names behind
/// connections ("nc", "2.1.347", "UPMServiceController") and the terms in their tables.
public enum NetGlossary {
    /// What a program is, for a name seen on a connection; nil when unknown or self-explanatory
    /// (an app's own name such as "Microsoft Teams").
    public static func program(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return nil }
        if n.range(of: #"\A\d+(\.\d+){1,3}\z"#, options: .regularExpression) != nil {
            return "A program named after its version number. Usually Claude Code (Anthropic's command-line AI assistant), which installs each version as a file named like this; its connections go to Anthropic (AS399358)."
        }
        if let hit = programs[n] { return hit }
        let lower = n.lowercased()
        for (prefix, text) in prefixes where lower.hasPrefix(prefix) { return text }
        return nil
    }

    /// Names in `names` that have an explanation, each once, in the order given.
    public static func programs(in names: [String]) -> [(name: String, meaning: String)] {
        var seen = Set<String>()
        var out: [(String, String)] = []
        for n in names where seen.insert(n).inserted {
            if let m = program(n) { out.append((n, m)) }
        }
        return out
    }

    private static let programs: [String: String] = [
        "nc": "netcat: a command-line tool that opens a raw network connection. Often used by ssh (a ProxyCommand), scripts and developer tools to reach a server or test a port.",
        "ncat": "Nmap's netcat: a command-line tool that opens raw network connections, often from scripts or testing.",
        "ssh": "Secure Shell: a command-line tool for logging in to another computer (a server, a Raspberry Pi) over an encrypted connection.",
        "sshd": "The Secure Shell server: another computer is logged in to this Mac over SSH.",
        "scp": "Secure copy: copies files to or from another computer over SSH.",
        "sftp": "Secure file transfer over SSH.",
        "curl": "A command-line tool that downloads or uploads over the web, used by scripts and installers.",
        "wget": "A command-line downloader, used by scripts and installers.",
        "git": "Git, the source-code tool, talking to a code server such as GitHub.",
        "git-remote-https": "Git fetching or pushing code over HTTPS (GitHub, GitLab, Azure DevOps).",
        "git-remote-http": "Git fetching or pushing code over HTTP.",
        "node": "Node.js: a JavaScript program running on this Mac (developer tools, build scripts, some apps).",
        "python": "A Python program running on this Mac (scripts, developer or data tools).",
        "python3": "A Python program running on this Mac (scripts, developer or data tools).",
        "java": "A Java program running on this Mac (developer tools, some business apps).",
        "ruby": "A Ruby program running on this Mac (scripts, developer tools).",
        "docker": "Docker, which runs software in containers on this Mac.",
        "com.docker.backend": "Docker Desktop's engine, which carries the network traffic of containers.",
        "mDNSResponder": "macOS's name-lookup service: every app's DNS lookups and Bonjour (finding printers and other Macs) go through it.",
        "apsd": "Apple Push Notification service: keeps one connection to Apple open so notifications arrive.",
        "trustd": "macOS checking certificates for secure connections (whether a website's certificate is valid or revoked).",
        "nsurlsessiond": "macOS's background download service, used by apps and the system for downloads that continue in the background.",
        "cloudd": "iCloud syncing.",
        "bird": "iCloud Drive syncing files.",
        "rapportd": "Continuity: lets this Mac talk to your iPhone, iPad and other Macs (Handoff, AirDrop, Universal Control).",
        "sharingd": "AirDrop and Handoff.",
        "identityservicesd": "Apple's messaging identity service (iMessage, FaceTime).",
        "softwareupdated": "macOS checking for or downloading software updates.",
        "syspolicyd": "Gatekeeper: macOS checking that apps are signed and notarised before they open.",
        "akd": "Apple ID sign-in.",
        "timed": "macOS keeping the clock right (network time).",
        "ntpd": "Network time: keeps the clock right.",
        "netbiosd": "Windows file sharing names on the local network.",
        "configd": "macOS network configuration.",
        "airportd": "macOS Wi-Fi service.",
        "ControlCenter": "macOS Control Center (AirPlay, screen mirroring and similar).",
        "UPMServiceController": "Zscaler Client Connector's service: Zscaler is the security tunnel that carries this Mac's internet traffic.",
        "ZscalerTunnel": "Zscaler's tunnel: carries every other app's internet traffic, so it is not to blame for their problems.",
        "ZscalerService": "Zscaler Client Connector's service (the security tunnel).",
        "falcond": "CrowdStrike Falcon, the security agent, talking to CrowdStrike's cloud.",
        "com.crowdstrike.falcon.Agent": "CrowdStrike Falcon, the security agent, talking to CrowdStrike's cloud.",
        "MSTeams": "Microsoft Teams.",
        "Microsoft Teams WebView Helper": "Part of Microsoft Teams (its built-in web pages).",
        "Code Helper": "Part of Visual Studio Code.",
        "zoom.us": "Zoom.",
        "CptHost": "Part of Zoom (screen sharing).",
        "Webex": "Cisco Webex.",
        "OneDrive": "Microsoft OneDrive syncing files.",
        "Dropbox": "Dropbox syncing files.",
        "sentinel-capture": "System Sentinel's packet-capture helper.",
        "SystemSentinel": "System Sentinel itself (its checks and, when set up, uploads to IT).",
    ]

    /// Lower-case prefixes for families of helper processes.
    private static let prefixes: [(String, String)] = [
        ("google chrome helper", "Part of Google Chrome: each tab and extension runs as a helper, and their traffic shows under it."),
        ("microsoft edge helper", "Part of Microsoft Edge (tabs and extensions)."),
        ("slack helper", "Part of Slack."),
        ("com.apple.webkit.networking", "Safari's (and other apps' web views) network process: loads web pages for them."),
        ("com.apple.webkit", "Part of Safari or an app's built-in web pages."),
        ("firefox", "Firefox."),
        ("teams", "Part of Microsoft Teams."),
        ("outlook", "Microsoft Outlook."),
        ("com.crowdstrike", "CrowdStrike Falcon, the security agent."),
        ("zscaler", "Zscaler Client Connector, the security tunnel that carries internet traffic."),
        ("netskope", "Netskope, the security tunnel that carries internet traffic."),
        ("globalprotect", "Palo Alto GlobalProtect VPN."),
        ("pangps", "Palo Alto GlobalProtect VPN."),
        ("cisco", "Cisco software: the AnyConnect / Secure Client VPN, or Webex."),
        ("jamf", "Jamf, the Mac management (MDM) agent."),
        ("intune", "Microsoft Intune, the device management agent."),
    ]

    /// The words in the report's tables, in plain English.
    public static let terms: [(term: String, meaning: String)] = [
        ("Cut off (reset)", "The connection ended suddenly instead of closing normally: the server, a firewall, a proxy or a security tool reset it. A few are normal (apps close idle connections this way); many to one place point at a blocking device."),
        ("No answer", "This Mac asked to connect and nothing replied: the server is down, a firewall drops the request, or the network is broken on the way."),
        ("Resent", "Data sent again because it was lost on the way: a sign of a weak or overloaded link."),
        ("Duplicate / out of order", "Data that arrived twice or in the wrong order: usually Wi-Fi trouble or a busy link."),
        ("Zero window", "The other side said \"wait, I'm full\": it could not keep up, so sending paused."),
        ("Trip (round trip)", "How long a message takes to reach the server and come back, in milliseconds (ms). Under 50 ms is quick; over 150 ms is noticeable on calls."),
        ("Network owner (AS)", "The organisation that runs the server's network, by its Autonomous System number: AS8075 is Microsoft, AS15169 Google, AS16509 Amazon, AS13335 Cloudflare, AS22616 Zscaler."),
        ("Port", "Which service the connection is for: 443 is HTTPS (secure web), 80 web, 22 SSH, 53 DNS, 5228 Google push notifications."),
        ("Opened \"before\"", "The connection was already open when the check started."),
        ("Local network", "A private address on your own network (home, office or VPN), not the internet."),
        ("dBm (signal)", "Wi-Fi signal strength. Closer to zero is stronger: -50 is excellent, -67 good, -75 fair, below -80 weak."),
        ("Noise and SNR", "Background radio noise, and how far the signal is above it (signal-to-noise ratio, in dB). 25 dB or more is clear; under 15 is unreliable."),
        ("Jitter", "How much the delay varies from one packet to the next. High jitter makes calls choppy even when the average delay is fine."),
        ("Packet loss", "Messages that never arrived. Over 1% hurts calls and video."),
        ("DNS", "Name lookups: turning a name such as www.apple.com into an address. Slow or failing DNS makes everything feel slow or broken."),
        ("MTU / packet size", "The largest packet the line carries in one piece (1500 bytes normally, 1492 on PPPoE fibre/DSL, less through some VPNs). Too-big packets that are dropped make some sites hang."),
        ("MSS", "The largest piece of data per packet that the two ends agree on; a router lowers it (\"clamps\" it) so packets fit the line."),
        ("Fragments", "Packets split in two because they were too big for the path: a sign of a packet size (MTU) problem."),
        ("HTTPS inspection", "A company proxy or security tool opening secure traffic to check it, by re-signing it with its own certificate."),
        ("RPM (responsiveness)", "Round trips per minute while the line is busy: how well calls survive downloads. Over 800 is good; under 400 calls will stutter."),
    ]
}
