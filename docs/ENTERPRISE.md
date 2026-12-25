# Deploying System Sentinel to a fleet

What IT gets, besides the app on each Mac:

- **Fleet metrics and console** (optional, in your own AWS account): how every Mac copes with
  its person's work, by office, department, app and security tool.
- **ISP performance:** each Mac reports the internet provider of the line it is on, and the
  console compares providers on latency, packet loss, dropouts, DNS failures and busiest
  download and upload. Evidence for negotiating with office providers, advice for people who
  work from home, a provider outage seen across many homes at once, and proof that a complaint
  is the line, not the Mac. What it sends: "Internet provider" below.
- **Two MCP servers** for AI assistants, both read-only: `sentinel-mcp` on each Mac ("why is my
  Mac slow?"), and the fleet MCP for IT ("which provider has the most dropouts this month?").
  See "AI assistants (MCP)" below.

## Managed settings

Set these keys with a configuration profile (MDM) for the preference domain
`consulting.cloudscale.systemsentinel`. Only values the profile forces count: `defaults write`
and launch arguments are ignored, so a person cannot turn a policy off. Booleans are `<true/>` or
`<false/>`; a key left out keeps the default (off for every `Disable…` key). The fleet metrics
keys are in "Data collection controls" below.

| Key | Effect when `true` |
|---|---|
| `DisableSelfUpdate` | No update checks, no Install or Reinstall, no "Share with a friend". IT deploys each version. |
| `DisableExplain` | No "Explain with ChatGPT". |
| `DisablePublicDNSLookups` | The DNS map asks only the Mac's own DNS servers: no 1.1.1.1, 8.8.8.8, DNS over HTTPS or root walk. Recommended: without it, a name counts as internal only if it has no dot, a private suffix (.local, .internal, .corp…) or falls under a VPN or search domain, so internal names under your public domain (jira.corp.example.com) can reach public resolvers. It covers names a person types into the DNS map. It does not stop the network-owner lookups (Team Cymru, see "Network traffic"), which go through the Mac's own DNS servers and carry public addresses only; the assistant's `diagnose_network` skips those too when this is on. |
| `DisableISPLookup` | No internet provider lookup for fleet metrics: no request to ip.zscaler.com, 1.1.1.1/cdn-cgi/trace or Team Cymru for it, so no provider name, AS number or public address is sent. The console's ISP performance page then has no data for these Macs. The rest of the network rows still go (`MetricsCollectNetwork` turns all of them off). |
| `InternalDomains` | An array of your domains (`corp.example.com`, `example.internal`). Names under them are never sent to public DNS, on or off the VPN. Use it if you leave `DisablePublicDNSLookups` off. |
| `DisableProcessControl` | No Kill, Kill many at once, Force kill, Auto-kill, memory quit rules or lowering priority. Monitoring and alerts stay. |
| `DisableAdminActions` | Nothing asks for the admin password: no root kills, Free up memory (purge), Low Power Mode, Checkup admin fixes, removing system startup items, or sudo kill commands for Terminal. |
| `PacketCapture` | `true` sets up the packet capture helper at launch (pair it with the managed login item rule below so no one is asked to approve it). `false` removes it and hides its setup. Not set: a user may set it up, and an admin approves it once. See "Network fault check and packet capture". |
| `OrganizationName` | A string: whose installation this is, e.g. `Example Corp`. The app shows "Managed by Example Corp" as a purple tag under its name, at the top of About (with the fleet metrics status, what IT turned off and the serial number, and a Copy for support button), in copied details and diagnostics, and the assistant's `mac_status` returns it. Without it, any key here still shows "Managed by your organisation". |
| `SupportContact` | A string: how to reach IT support: an email address, a web address or words such as `Call 0800 123 456`. Shown in About; an email or web address gets a Contact IT support button. |
| `autoUpdateCheck` | Default `true`. `false` stops the automatic update check (30 seconds after launch, then every 6 hours); a person can still click Check for updates. `DisableSelfUpdate` stops all of it. Unlike the other keys this is also the Settings switch "Check automatically", so only a profile that forces it stops a person turning it back on. |
| `UpdateURL` | A string, not a boolean: an HTTPS folder (your S3 bucket) the app updates from instead of GitHub. See [`SELF-HOSTING.md`](SELF-HOSTING.md). A value that is not an `https://` address counts as not set: no update is checked and Settings, Updates says why. When an update cannot install itself, the **Download the DMG** button downloads `System-Sentinel.dmg` from this folder (1.0.28 or later) instead of GitHub's latest DMG; `publish-s3.sh` puts it there. |
| `DisableThreatListDownload` | No daily download of the threat lists (Tor Project relays, abuse.ch Feodo Tracker, Emerging Threats compromised IPs, Spamhaus DROP). The traffic map and the network check then use the lists built into the app, dated by the release. Country and network owner always come from DB-IP Lite inside the app: no lookup is ever sent anywhere for them. |
| `ThreatListURL` | An `https://` address of your own plain text list, one IP address or CIDR range per line (`#` comments allowed). Downloaded daily alongside the public lists; a match shows as "On your organisation's list", the most serious kind. Not downloaded with `DisableThreatListDownload`. |
| `WatchCountries` | An array of two-letter country codes (`RU`, `KP`) whose traffic the map and the network check mark as "Watched country". Default: BY, CU, IR, KP, RU, SY. An empty array watches none. |

### Automatic clean-up defaults

These give each Mac a **starting point** for Automatic clean-up. They are not a lock: a person sees
"<OrganizationName> ticked these as a starting point" in Settings, can change anything, and once
they save, their choice stays (a later profile change no longer touches it). Files only ever go to
the Trash. Values the app does not offer are ignored.

| Key | Type | Values |
|---|---|---|
| `DefaultCleanupCategories` | array of strings | `temporary`, `logs`, `developer`, `appCaches`, `browsers`, `downloads`, `installers`, `nodeModules` |
| `DefaultCleanupAges` | dictionary, category to days | `temporary` 1/3/7/30, `logs` 7/30/90, `developer` and `appCaches` 7/14/30/90, `downloads` 30/90/180/365, `installers` 1/7/30, `nodeModules` 30/90/180 |
| `DefaultCleanupSchedule` | string | `daily`, `weekly` (default), `monthly` |
| `DefaultCleanupLowSpacePercent` | integer | 0 (off), 5, 10 (default), 15, 20: under this much free space the ticked categories run at once |
| `DefaultCleanupEmptyTrash` | boolean | `true` permanently deletes Trash items older than `DefaultCleanupTrashKeepDays`. Default `false` |
| `DefaultCleanupTrashKeepDays` | integer | 7 (default), 14, 30, 60 |

```xml
<key>DefaultCleanupCategories</key>
<array><string>temporary</string><string>logs</string><string>developer</string><string>appCaches</string></array>
<key>DefaultCleanupAges</key>
<dict><key>developer</key><integer>14</integer><key>appCaches</key><integer>14</integer></dict>
<key>DefaultCleanupSchedule</key><string>weekly</string>
```

A ready-to-upload profile with these recommended values and a managed login item (replace the `corp.example.com` placeholder under `InternalDomains` with your own domains) is in
[`SystemSentinel-Managed.mobileconfig`](SystemSentinel-Managed.mobileconfig).

Example payload:

```xml
<dict>
    <key>PayloadType</key><string>consulting.cloudscale.systemsentinel</string>
    <key>PayloadIdentifier</key><string>com.example.systemsentinel.settings</string>
    <key>PayloadUUID</key><string>REPLACE-WITH-A-UUID</string>
    <key>PayloadVersion</key><integer>1</integer>
    <key>OrganizationName</key><string>Example Corp</string>
    <key>SupportContact</key><string>it-support@example.com</string>
    <key>DisableSelfUpdate</key><true/>
    <key>DisableExplain</key><true/>
    <key>DisablePublicDNSLookups</key><true/>
    <key>DisableISPLookup</key><false/>
    <key>DisableProcessControl</key><false/>
    <key>DisableAdminActions</key><true/>
</dict>
```

## Data collection controls (fleet metrics)

Fleet metrics are off until a profile sets them up, and every part of them is set by the
profile: whether anything is collected, what, how often it is sent, where to, and how long it
is kept. A person sees each value in Settings → Fleet metrics, marked "Set by your
organisation", and cannot change it. All keys are optional; a key left out keeps the default.

| Key | Type | Default | Effect |
|---|---|---|---|
| **Collection** | | | |
| `MetricsBucket` + the five other `Metrics*` keys `metrics/make-setup.sh` writes | strings | not set | Turns fleet metrics on. Without all six nothing is sent (the app only builds the report locally, so a person can see what would be sent). Removing them stops sending at once. |
| `MetricsPaused` | boolean | `false` | `true` stops sending (and the faster network test) without removing the profile. Reports already waiting stay on the Mac. |
| **What is sent** | | | |
| `MetricsCollectApps` | boolean | `true` | `false`: no per-app rows (names, versions, CPU, memory, graphics, page-ins). |
| `MetricsCollectCrashes` | boolean | `true` | `false`: no crash or out-of-memory counts by program. |
| `MetricsCollectNetwork` | boolean | `true` | `false`: no per-minute network rows (link type, VPN client, Wi-Fi signal, speeds, delays, DNS, internet provider), no internet provider lookup, and the network test stays at every 3 minutes. |
| `MetricsSendNetworkReports` | boolean | `true` | `false`: network checks people run ("Diagnose my network", or the assistant's `diagnose_network`) stay on the Mac. When on, each finished check's report, summary and packet capture go to `netdiag/<serial>/<time>/` in the bucket for support. Never sent with `MetricsAnonymous`. |
| `MetricsCollectStorageScan` | boolean | `true` | `false`: no folder sizes or "could be cleaned" figures. Disk size and free space are still sent. |
| `MetricsAnonymous` | boolean | `false` | `true`: reports carry `ANON` + 16 hex digits instead of the serial number. See below. |
| `MetricsAnonymousSalt` | string | built-in | The secret the anonymous ID is made with. Set your own. |
| **Frequency** | | | |
| `MetricsUploadMinutes` | integer, 2–60 | `2` | Minutes between uploads. Reports are still made for each 2 minute window (the experience score depends on that) and go together, up to 30 to a file. Values outside 2–60 are clamped. |
| **Destination** | | | |
| `MetricsBucket`, `MetricsRegion` | strings | not set | The S3 bucket and region in your own AWS account. Nothing else receives the reports. |
| `MetricsRoleARN`, `MetricsProfileARN`, `MetricsTrustAnchorARN`, `MetricsCertificateIssuer` | strings | not set | Which IAM Roles Anywhere sign-in and certificate the Mac uses to write there. |
| **Retention** | | | |
| `MetricsQueueDays` | integer, 1–14 | `7` | Days of use unsent reports are kept on the Mac (offline, paused, failing). Past it the oldest are deleted. |
| `setup-aws.sh --keep-days N` | server | `760` | Days the bucket keeps merged reports, which the console reads (S3 lifecycle rule). |
| `setup-aws.sh --raw-days N` | server | `7` | Days the bucket keeps each Mac's own uploads after they are merged. |

Set each key in one profile only. `metrics/make-setup.sh` writes a fleet metrics profile that
also carries the collection keys, and so does
[`SystemSentinel-Managed.mobileconfig`](SystemSentinel-Managed.mobileconfig): keep them in one of
the two and delete them from the other. macOS does not say which value wins when two profiles
force the same key differently.

What the collection keys leave out is taken out of the report before it is saved on the Mac, so
the "what is sent" window (Settings → Fleet metrics → **See what is sent**) shows exactly what goes. Device facts (model, chip, memory, disk,
macOS, app version), CPU, memory, graphics, power and free space are always in a report: they
say nothing about a person.

**Internet provider.** With fleet metrics sending and `MetricsCollectNetwork` on, the network
rows carry the provider of the line the Mac is on: its name, its network (AS number) and the
public address the internet sees, so IT can compare providers. The Mac looks it up when the
network changes and at most every 30 minutes:

1. `https://ip.zscaler.com/`. Through Zscaler, this page names the address the line had before
   Zscaler (the gateway address), and that is the one sent. If it names only Zscaler's own
   address, no provider is sent for that network.
2. Without an answer from Zscaler's page, `https://1.1.1.1/cdn-cgi/trace` (Cloudflare), which
   returns the address it was reached from.
3. The AS number and provider name for that address from Team Cymru, as DNS TXT lookups
   (`<reversed address>.origin.asn.cymru.com`, then `AS<number>.asn.cymru.com`) through the
   Mac's own DNS servers.

The public address goes even with `MetricsAnonymous`. On a home line it can point to a
household, so set `DisableISPLookup` (1.0.28 or later: no lookup, no provider, no public
address, the other network rows still go) or turn `MetricsCollectNetwork` off if that matters to you. Every other IP address
stays on the Mac.

In the console, the **ISP performance** page compares the providers over the period you pick,
day by day or hour by hour: latency (median and worst 5%), packet loss, dropouts per 100 tests
(tests where every packet was lost), DNS failures per 100 lookups, busiest download and upload
(the 95th percentile of data the Macs actually moved, not a speed test), and how many Macs and
people use each provider. Its table of Macs shows each one's current provider, public address
and the providers it used before. It needs app 1.0.26 or later. The page and the fleet MCP are
on the `metrics` branch until they are merged.

**Anonymous IDs.** With `MetricsAnonymous`, the ID is an HMAC-SHA256 of the serial number with
the salt, the first 64 bits as hex: the same Mac always gets the same ID, so trends per Mac,
per model, per app and per macOS version still work, and the console shows the ID instead of a
serial. The console's directory (person, department, office) cannot match an anonymous ID, so
no names are shown for those Macs. Points to know:

- Without `MetricsAnonymousSalt` the built-in salt (`SystemSentinel-fleet-anonymous-v1`) is
  used. It is public, so anyone with a list of serial numbers could work out their IDs. Set a
  long random salt of your own and keep it as private as the profile. Changing it gives every
  Mac a new ID, which starts its history again.
- The certificate a Mac signs in with is named after its serial number, and AWS only lets it
  write a file of that name. So the serial is still in the names of the raw uploads, kept for
  `--raw-days` (default 7); the merge job replaces it with the anonymous ID, and the merged data
  and the console never hold it. Use a short `--raw-days` (1 is enough) with anonymous IDs.
- **Support code.** Settings → Fleet metrics and About show the person their Mac's code
  (`ANON 1A2B 3C4D 5E6F 7A8B`, grouped to read out over the phone) with a Copy button. When
  they call the service desk and choose to give it, type it into the console's search box,
  with or without the spaces, to open that Mac's page. Without `MetricsAnonymous` the support
  code is the serial number. Anonymous mode suits fleet-level trends; it rules out proactive
  calls to a named person, because the console never knows who has which Mac.
- A Mac could write another anonymous ID into its own file (it would need the salt and the
  other Mac's serial). It can only ever claim an `ANON` ID, never a serial.

## Network fault check and packet capture

The Network tab's **Diagnose my network** watches for 1, 2 (the default), 5, 10, 15 or 30 minutes
while the user reproduces the problem, then writes a report for IT (`report.txt`, plus `capture.pcapng` with
the helper) under `~/Library/Application Support/SystemSentinel/Network reports/`, with
`summary.json` (the same findings as data).

Live graphs show what it sees as it runs; clicking one lists the connections behind it (app,
server, network owner, ports, state, data, round trip), sortable and copyable. When it finishes,
the user can **Share…** or **Export PDF…** a one-file PDF (graphs on the first page, the full
report after) to send to IT by Mail, Teams or anything in the share menu. The PDF from Share is
also kept in the check's folder.

**Network health report (PDF).** The Network tab's **Network health report** card has **Run
Tests and Export to PDF**. It runs Diagnose my network and the Wi-Fi test together for 1, 2, 5,
10, 15 or 30 minutes, then saves one PDF (findings, Wi-Fi, DNS, speed, route and apps) in the
check's folder and offers to save a copy elsewhere, with **Share…** and **Show in Finder**. The
PDF itself is not uploaded; the check's `report.txt` and `summary.json` are, as below.

The PDF has a **Processes of Interest** section: processes on this Mac that did something
unusual on the network in the last hour, from the connections the app already watches (read
every 3 to 15 seconds). It lists:

- **Scanning the local network:** one process tried 15 or more local addresses, at least half
  of them failing.
- **Trying many ports on one machine:** 10 or more ports on the same address.
- **Another machine keeps connecting to this Mac:** 20 or more incoming connections from one
  address to one port (Apple's own AirPlay, Handoff and Universal Control are left out).
- **Failing to connect over and over:** 5 or more failures to the same address and port (an
  SSH login or a sync retried in a loop).
- **Many addresses did not answer:** 20 or more different internet addresses that failed.

The first three are marked "Find out why", the last two "Worth a look". The section reads only
connection state, never content, and nothing in it is sent anywhere unless the person shares
the PDF.

**Sent to support.** With fleet metrics set up, each finished check (from the app, or one the
person asked their AI assistant to run through the local MCP) is uploaded by the app to
`netdiag/<serial>/<UTC time>/` in the fleet bucket: `report.txt`, `summary.json` and, for a
Full check, `capture.pcapng`. Support sees them in the console under Network diagnostics. The
card says so before and after the check. `MetricsSendNetworkReports` = `false` keeps them on the
Mac; they are never sent with `MetricsAnonymous` or `MetricsPaused`. Checks older than 7 days are
not sent. Without fleet metrics nothing is uploaded; the user copies or attaches the report.

**From an AI assistant (local MCP).** `sentinel-mcp` has `diagnose_network` (a Light check of
10 to 120 seconds, with names, network owners and a route test to the worst address, run as the
user, no admin) and `network_reports` (the latest saved checks, Full ones included). A Full
check with packet capture runs only from the app: the helper accepts no other caller.

It comes in two flavours: **Light**, for anyone, and **Full**, which adds a packet capture
through the helper below.

**Light: without admin rights (every user).** Each TCP connection is read once a second (every 2 s in checks over 5 minutes) from
`nettop`, which needs no privileges: per app, address and port it reports connection attempts
with no answer, connections cut off while open (most often a reset), zero windows from the
server, retransmitted, duplicate and out-of-order data, and round trips of 400 ms or more. It
then adds the reverse name and network owner (AS) of each address and a short route test
(traceroute plus 10 pings per hop) to the worst three.

**Full: with the packet capture helper (an admin or MDM, once).** Packet capture needs root on macOS
(`/dev/bpf*` is root-only, and tagging each packet with its app uses Apple's `pktap`, root
only). The helper is a launchd daemon inside the app (`Contents/MacOS/sentinel-capture`,
label `consulting.cloudscale.systemsentinel.capture`), registered with `SMAppService`. It
is deliberately narrow:

- The only thing a caller chooses is the length, held to the same 1 to 30 minutes. Filter, size
  cap (32 MB) and length (192 bytes per packet: headers, DNS names, no content) are fixed in
  the helper; a caller cannot change them. Stop check ends it early.
- Only TCP resets, SYN and SYN-ACK (so unanswered connects show), zero windows, ICMP
  unreachable, fragmentation needed and time exceeded, and DNS. Typically tens of KB a minute, so a few MB for half an hour.
- It answers only System Sentinel signed by the same team (Developer ID team, or for a
  self-signed build the same certificate). Ad-hoc builds get no answer.
- The file returns to the app over XPC and is deleted from the helper's root-only folder. It
  opens in Wireshark with each packet's app and process ID.

To pre-approve it, add a rule to the managed login items payload (`com.apple.servicemanagement`)
and set `PacketCapture` to `true`; the profile in this folder has both (`PacketCapture` is
commented out):

```xml
<dict>
    <key>RuleType</key><string>Label</string>
    <key>RuleValue</key><string>consulting.cloudscale.systemsentinel.capture</string>
    <key>Comment</key><string>System Sentinel packet capture helper</string>
</dict>
```

Without the rule, a user who chooses **Set up packet capture…** and then **Open Login Items** is
sent to System Settings, General, Login Items, where an admin allows it. `DisableAdminActions`
hides the setup, unless `PacketCapture` is `true`, which sets the helper up at launch anyway.

## AI assistants (MCP)

**`sentinel-mcp`, on each Mac.** Inside the app at `Contents/MacOS/sentinel-mcp`, signed like the
app (`consulting.cloudscale.systemsentinel.mcp`). It runs only when a person adds it to their
assistant (Claude, Cursor or any MCP client), as that person, with no admin rights, and answers
over standard input and output: it opens no port. Tools: `mac_status`, `why_is_it_slow`,
`checkup`, `top_apps`, `recent_events`, `network_now`, `diagnose_network` (a Light check, 10 to
120 seconds) and `network_reports`. Read-only: it never kills, cleans or changes anything. It
reads the managed settings: with `DisablePublicDNSLookups` its network check skips the
network-owner lookups. What it returns goes to the person's assistant, so treat it like any
other text a person pastes into an AI tool. Example questions: "Why is my Mac slow?", "What is
using my battery?", "Watch my network for a minute while my call freezes", "What did System
Sentinel flag this week?".

**The fleet MCP, for IT.** `metrics/mcp/fleet_mcp.py` (on the `metrics` branch) answers questions
about the whole fleet from the console's data: `fleet_summary`, `struggling_macs`, `urgent_now`,
`find_mac`, `mac_detail`, `apps`, `security_tools`, `network`, `isp_performance` and
`network_diagnostics`. Read-only. It signs in with the IT person's own AWS identity and calls
the console's API function directly (`aws lambda invoke`): no new web address, no password,
nothing to install beyond Python 3 and the AWS CLI. That identity needs
`cloudformation:DescribeStackResource`, `secretsmanager:GetSecretValue` on the console's
`SessionSecret` and `lambda:InvokeFunction` on its `ApiFunction`; anyone with these can already
read everything the console shows, so give them only to console admins. Example questions: "How
is the fleet doing this week?", "Is anything on fire right now?", "Which internet provider has
the most dropouts this month?", "What did this person's network check find?".

## Built-in protections (not settings)

- Security, VPN and device management software (CrowdStrike, Defender, SentinelOne, Forcepoint,
  Netskope, Zscaler, Intune, Jamf and others, see `SecurityAgents.known` and
  `BackgroundItems.managed`) is never killed, auto-killed, slowed or removed as a startup item,
  even with the admin password. It is still reported when it uses a lot of CPU. This matches
  names and paths: it prevents mistakes, it is not a tamper control.
- Admin actions are a fixed list of commands; nothing read from the Mac is put into them unchecked.
  Root never writes into a folder the user can change.
- Every fix that changes a security setting turns protection on, never off.
- Updates are installed only when signed by the same signer as the running copy, and never
  older than it. From your own server (`UpdateURL`) the zip must also match the SHA-256 in
  `latest.json`. `install.sh` makes the same checks.
- Signed with the hardened runtime: no code can be injected to borrow its privacy permissions.

## Network traffic

Every destination the app contacts, from the code. Lookups "through the Mac's DNS" go to the DNS
servers macOS is set to use (your VPN's or office's, usually), not to a public resolver. Nothing
in this table carries a user name, file, window title or web address.

**In the background (no one clicks anything)**

| Destination | When | What is sent |
|---|---|---|
| api.github.com (`/repos/andrewbakercloudscale/system-sentinel/releases/latest` and `/compare/…`) | Update check 30 seconds after launch, then every 6 hours; after a failure again at 2, 5 and 15 minutes. Not with `DisableSelfUpdate` or `autoUpdateCheck` false. With `UpdateURL`, your folder's `latest.json` instead, and no GitHub at all | An ordinary HTTPS request. Nothing about the Mac |
| onionoo.torproject.org, feodotracker.abuse.ch, rules.emergingthreats.net, www.spamhaus.org (`drop_v4.json`, `drop_v6.json`), and your `ThreatListURL` | Once a day while the app runs, for the traffic map's threat lists. Not with `DisableThreatListDownload` | Ordinary HTTPS downloads. Nothing about the Mac, and the addresses it talks to are never sent: all matching happens on the Mac |
| github.com and its download host (`*.githubusercontent.com`), or your `UpdateURL` folder | Only when an update is installed, or Reinstall is clicked | Nothing about the Mac |
| 1.1.1.1 (ping, 8 packets) and the router | Every 3 minutes; every 2 minutes while fleet metrics are sending, on mains power and not in Low Power Mode. Also once at launch | Nothing about the Mac |
| 1.1.1.1, then 8.8.8.8, then 17.253.144.10 (Apple), TCP port 443 handshakes only | With that test, only when pings get no answer (Zscaler and other zero trust clients drop them) | A connection that is opened and closed, no data |
| 1.1.1.1, 8.8.8.8, 9.9.9.9 (pings of growing size up to the link's own limit, "do not fragment", and two 1,600-byte pings to 1.1.1.1); www.apple.com, 1.1.1.1, www.netflix.com (TCP 443 handshake, to read the agreed packet size); with a VPN or Zscaler tunnel, the tunnel's own server (pings sent outside the tunnel) | With that test, at most every 30 minutes, and when the tunnel changes | Nothing about the Mac |
| www.apple.com, looked up through the Mac's DNS | With that test; on a failed or slow lookup, also asked of each of the Mac's first 4 DNS servers directly | A DNS lookup |
| Each of the Mac's DNS servers (up to 10), directly: www.apple.com, or the SOA of each VPN domain | Every 10 minutes | A DNS lookup |
| One fixed made-up name (`nxdomain-check-7f3a9c2e.system-sentinel-test.com`) through the Mac's DNS | Every 10 minutes | A DNS lookup that should fail (it shows a resolver that invents answers) |
| captive.apple.com (`http://captive.apple.com/hotspot-detect.html`) | Every 10 minutes | Nothing about the Mac (it shows a Wi-Fi sign-in page in the way) |
| The work name a person typed into the Network tab, if any, through the Mac's DNS | Every 10 minutes | A DNS lookup of that name |
| github.com, registry.npmjs.org, pypi.org (TLS handshake, certificate read) | Every 30 minutes | Nothing about the Mac (it shows HTTPS inspection) |
| 1.1.1.1 (ping), Cloudflare's IPv6 resolver 2606:4700:4700::1111 (ping), time.apple.com (`sntp`, read only, the clock is not set), www.apple.com through the Mac's DNS, reverse lookups of addresses through the Mac's DNS | Checkup: 10 seconds after launch, every 6 hours, and when a person runs it again | Nothing about the Mac |
| ip.zscaler.com, else 1.1.1.1 (`https://1.1.1.1/cdn-cgi/trace`); then Team Cymru through the Mac's DNS | Only while fleet metrics are sending with `MetricsCollectNetwork` on and `DisableISPLookup` off: when the network changes, at most every 30 minutes | Nothing beyond the request itself; the Cymru lookup carries the Mac's public address. See "Internet provider" above |
| rolesanywhere.`<region>`.amazonaws.com, `<MetricsBucket>`.s3.`<region>`.amazonaws.com | Only when your profile sets fleet metrics up: each report as it is made (every 2 minutes of use) or every `MetricsUploadMinutes`; finished network checks | The fleet report, signed with the Mac's certificate, to your own bucket. See "Data collection controls" |

**Only when a person asks**

| Destination | When | What is sent |
|---|---|---|
| Apple's speed test servers (`networkQuality`, built into macOS) | Speed test, after a confirmation | Test data, several hundred megabytes |
| The address or name the person picks (1.1.1.1, 8.8.8.8, google.com, cloudflare.com and apple.com are offered) and every router on the way (`traceroute`, then pings to each hop) | Route test | Pings and traceroute probes |
| The name the person types into the DNS map, asked of each of the Mac's DNS servers (up to 8) and, for a public name, 1.1.1.1, 8.8.8.8, DNS over HTTPS to cloudflare-dns.com and dns.google, the root servers and the domain's own name servers (`dig +trace`); then, for each address it points at, a ping, TCP 80 and 443, a reverse lookup and a traceroute, and an HTTPS request (HEAD) to the name to read its certificate | DNS map | That name. Public resolvers are skipped for internal names (see `DisablePublicDNSLookups`, `InternalDomains`) |
| ip.zscaler.com | DNS map, only when a Zscaler tunnel is present | Nothing about the Mac |
| Team Cymru (`origin.asn.cymru.com`, `origin6.asn.cymru.com`, `AS<number>.asn.cymru.com`, DNS TXT through the Mac's DNS) | DNS map, route test, Diagnose my network, and the assistant's `diagnose_network`: for public addresses only, to name their network owner | Those public addresses |
| The worst addresses a network check finds (`traceroute` and 10 pings per hop to each of up to three); the router (pings) | Diagnose my network, the assistant's `diagnose_network` and `network_now` | Pings and traceroute probes |
| The router (pings) | Wi-Fi test | Pings |
| chatgpt.com, opened in the person's browser | **Explain with ChatGPT**. The app copies a prompt (the process, its CPU history, the Mac model, the busiest processes, with the home folder and user name taken out) to the clipboard and opens the page. The app sends nothing itself; OpenAI receives the prompt only if the person pastes and sends it. Off with `DisableExplain` | Nothing, until the person pastes |
| github.com, cloudscale.consulting, andrewbaker.ninja, linkedin.com, raw.githubusercontent.com | Links in About, Help and "Share with a friend", opened in the browser or put into a message | Nothing |

No telemetry, analytics or crash reporting is sent to CloudScale or anyone else. The one exception is fleet metrics: they are off unless your MDM installs the fleet metrics profile, and then they go only to the S3 bucket in your own AWS account (see [metrics/COLLECTOR.md](../metrics/COLLECTOR.md)).

The packet capture helper makes no connections. It only listens, for the length the person picks.

## Recommended for a rollout

- Follow `docs/ROLLOUT.md`.
- Deploy `System-Sentinel-VERSION.pkg` from the GitHub release through MDM, with the profile above.
- Pre-approve the privacy prompts with a ready-made profile. Both are tied to the publisher's
  signature (Team ID 6FFVAKTKNB) and never approve Terminal. Set `PayloadOrganization` to your
  organisation's name, then upload to Intune, Jamf or Kandji:

  | Profile | Grants | Use when |
  |---|---|---|
  | [`SystemSentinel-Privacy.mobileconfig`](SystemSentinel-Privacy.mobileconfig) | Full Disk Access; talking to Finder (Empty Trash), Chrome (tab names) and System Events | Most fleets |
  | [`SystemSentinel-Privacy-with-Accessibility.mobileconfig`](SystemSentinel-Privacy-with-Accessibility.mobileconfig) | The same, plus Accessibility | You want the Chrome tabs card to say which tab holds what memory |

  `scripts/make-pppc.sh` (add `--accessibility` for the second) writes the same files, for a copy
  you signed yourself.
- To keep GitHub out of the path entirely, serve updates from your own bucket, build the app
  yourself or on each Mac, and sign it with your own certificate: `docs/SELF-HOSTING.md`.
- Releases from 1.0.14 on are signed with "Developer ID Application: Andrew Baker (6FFVAKTKNB)"
  and notarised by Apple, so Gatekeeper and endpoint tools identify the publisher by Team ID
  (`docs/SIGNING.md`). For allow-lists: bundle id `consulting.cloudscale.systemsentinel`, Team
  ID `6FFVAKTKNB`; the helpers inside are `Contents/MacOS/sentinel-mcp`
  (`consulting.cloudscale.systemsentinel.mcp`) and `Contents/MacOS/sentinel-capture`
  (`consulting.cloudscale.systemsentinel.capture`), signed by the same team. Copies of 1.0.13
  and older were signed with a different, self-signed certificate and refuse these as an
  update: install the new version over them once, through MDM or the DMG by hand.

## Chrome Memory Saver for the fleet

Chrome is usually the largest app on a company Mac, and tabs left open hold their memory.
[`Chrome-MemorySaver.mobileconfig`](Chrome-MemorySaver.mobileconfig) turns Chrome's Memory
Saver on at Balanced (`HighEfficiencyModeEnabled` true, `MemorySaverModeSavings` 1) as a
recommended setting that people can still change. Rename `Set-Once` to `Forced` in it to lock
it, or use 2 for Maximum. Chrome never puts to sleep a tab that is playing sound or video, in a
call, or holding unsaved form input; the Memory tab's Chrome card lists those for each person.
Check one Mac at chrome://policy after installing.
