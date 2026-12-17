# Deploying System Sentinel to a fleet

## Managed settings

Set these booleans with a configuration profile (MDM) for the preference domain
`consulting.cloudscale.systemsentinel`. Only values the profile forces count: `defaults write`
and launch arguments are ignored, so a person cannot turn a policy off.

| Key | Effect when `true` |
|---|---|
| `DisableSelfUpdate` | No update checks, no Install or Reinstall, no "Share with a friend". IT deploys each version. |
| `DisableExplain` | No "Explain with ChatGPT". |
| `DisablePublicDNSLookups` | The DNS map asks only the Mac's own DNS servers: no 1.1.1.1, 8.8.8.8, DNS over HTTPS or root walk. Recommended: without it, a name counts as internal only if it has no dot, a private suffix (.local, .internal, .corp…) or falls under a VPN or search domain, so internal names under your public domain (jira.corp.example.com) can reach public resolvers. |
| `InternalDomains` | An array of your domains (`corp.example.com`, `example.internal`). Names under them are never sent to public DNS, on or off the VPN. Use it if you leave `DisablePublicDNSLookups` off. |
| `DisableProcessControl` | No Kill, Kill many at once, Force kill, Auto-kill, memory quit rules or lowering priority. Monitoring and alerts stay. |
| `DisableAdminActions` | Nothing asks for the admin password: no root kills, Free up memory (purge), Low Power Mode, Checkup admin fixes, removing system startup items, or sudo kill commands for Terminal. |
| `PacketCapture` | `true` sets up the packet capture helper at launch (pair it with the managed login item rule below so no one is asked to approve it). `false` removes it and hides its setup. Not set: off on any Mac with a System Sentinel profile (IT pre-approves capture by setting `true`); only an unmanaged Mac lets a user set it up, with an admin approving it once. See "Network fault check and packet capture". |
| `OrganizationName` | A string: whose installation this is, e.g. `Capitec Bank`. The app shows "Managed by Capitec Bank" as a purple tag under its name, at the top of About (with the fleet metrics status, what IT turned off and the serial number, and a Copy for support button), in copied details and diagnostics, and the assistant's `mac_status` returns it. Without it, any key here still shows "Managed by your organisation". |
| `SupportContact` | A string: how to reach IT support: an email address, a web address or words such as `Call 0800 123 456`. Shown in About; an email or web address gets a Contact IT support button. |
| `autoUpdateCheck` | `false` stops the daily update check (also covered by `DisableSelfUpdate`). |
| `UpdateURL` | A string, not a boolean: an HTTPS folder (your S3 bucket) the app updates from instead of GitHub. See [`SELF-HOSTING.md`](SELF-HOSTING.md). |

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
| `MetricsCollectNetwork` | boolean | `true` | `false`: no per-minute network rows (link type, VPN client, Wi-Fi signal, speeds, delays, DNS), and the network test stays at every 3 minutes. |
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
| `setup-aws.sh --keep-days N` | server | `400` | Days the bucket keeps merged reports, which the console reads (S3 lifecycle rule). |
| `setup-aws.sh --raw-days N` | server | `7` | Days the bucket keeps each Mac's own uploads after they are merged. |

What the collection keys leave out is taken out of the report before it is saved on the Mac, so
the "what is sent" window shows exactly what goes. Device facts (model, chip, memory, disk,
macOS, app version), CPU, memory, graphics, power and free space are always in a report: they
say nothing about a person.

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

The Network tab's **Diagnose my network** watches for 1, 2 (the default), 5, 15 or 30 minutes
while the user reproduces the problem, then writes a report for IT (`report.txt`, plus `capture.pcapng` with
the helper) under `~/Library/Application Support/SystemSentinel/Network reports/`, with
`summary.json` (the same findings as data).

Live graphs show what it sees as it runs; clicking one lists the connections behind it (app,
server, network owner, ports, state, data, round trip), sortable and copyable. When it finishes,
the user can **Share…** or **Export PDF…** a one-file PDF (graphs on the first page, the full
report after) to send to IT by Mail, Teams or anything in the share menu. The PDF from Share is
also kept in the check's folder.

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

Without the rule, a user who chooses **Set up** is sent to System Settings, General, Login Items,
where an admin allows it. `DisableAdminActions` hides the setup.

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

| Destination | When | What is sent |
|---|---|---|
| api.github.com, github.com | Update check at launch and every 6 hours, and installs. Your own server instead when `UpdateURL` is set | Nothing about the Mac |
| 1.1.1.1 (ping), captive.apple.com (HTTP) | Every few minutes | Nothing about the Mac |
| One fixed test name (`nxdomain-check-7f3a9c2e.system-sentinel-test.com`) via the Mac's DNS | Every 10 minutes | A DNS lookup that should fail |
| github.com, registry.npmjs.org, pypi.org (TLS certificate check) | Every 30 minutes | Nothing about the Mac |
| 1.1.1.1, 8.8.8.8, cloudflare-dns.com, dns.google, root servers | Only when a person maps a public name in the DNS map | That name |
| ip.zscaler.com | Only when a Zscaler tunnel is present | Nothing about the Mac |
| origin.asn.cymru.com (DNS TXT, via the Mac's DNS) | Only in the DNS map and route trace, for public addresses | Those addresses |

No telemetry, analytics or crash reporting is sent to CloudScale or anyone else. The one exception is fleet metrics: they are off unless your MDM installs the fleet metrics profile, and then they go only to the S3 bucket in your own AWS account (see [metrics/COLLECTOR.md](../metrics/COLLECTOR.md)).

## Recommended for a rollout

- Follow `docs/ROLLOUT.md`.
- Deploy `System-Sentinel-VERSION.pkg` from the GitHub release through MDM, with the profile above.
- Pre-approve the privacy prompts with the profile `scripts/make-pppc.sh` writes. It is tied
  to the publisher's signature. It never approves Terminal.
- To keep GitHub out of the path entirely, serve updates from your own bucket, build the app
  yourself or on each Mac, and sign it with your own certificate: `docs/SELF-HOSTING.md`.
- Releases from 1.0.14 on are signed with a Developer ID (Team ID `6FFVAKTKNB`) and notarised,
  so Gatekeeper and endpoint tools identify the publisher by Team ID (`docs/SIGNING.md`). Copies
  of 1.0.13 and older refuse them as an update, so replace those through MDM as a fresh install.
