# Fleet metrics: the collector

Status: builds the report, queues it and sends it to S3 with the certificate sign-in in README.md.
Settings → Fleet metrics shows what is sent, when it last went, and any error.

## When

One report per 2 minute window, aligned to the clock in UTC (10:00, 10:02 ...), built from the
readings the app already takes every few seconds. Sent only once a configuration profile sets
all six `Metrics*` keys (metrics/make-setup.sh).

**Only while the Mac is in use.** Locked, display off, asleep, switched to another user, or
logged out (the app is not running then): nothing is collected, tested or sent, and the part
window is dropped. The first report afterwards carries `away: {since, reason}` once, with
reason `locked`, `displayOff`, `asleep`, `otherUser` or `notRunning`.

With metrics sending, the network test (pings to the router and 1.1.1.1, a DNS lookup, TCP
handshakes where pings are blocked) runs every 2 minutes instead of every 3, on mains power and
not in Low Power Mode.

## Network use

| | |
|---|---|
| One report | about 0.9 KB gzipped (2.5–3.5 KB as JSON) |
| One send | one HTTPS PUT, about 3–4 KB with AWS signing headers, over a connection kept open |
| Sign-in | once an hour, about 4 KB |
| Normal network | a send every 2 minutes in use: about 100 KB an hour, under 1 MB a working day |
| Hotspot or Low Data Mode | reports go together every 10 minutes: about 35 KB an hour |
| Offline | kept on disk (up to 7 days of use, or `MetricsQueueDays`) and sent 30 to a request when back |
| Failing | retries 2, 4, 8 ... minutes apart, at most every 30 minutes |

Kept small by: 8 apps by CPU (only ones over 1% of a core) and 8 by memory (only over 200 MB),
3 by graphics, 3 by swap reads and 3 by data moved; the 6-hourly folder scan sent once, not in every report;
two decimals; gzip.

Off switches: remove the profile (stops at once), or set `MetricsPaused` true in it (stops
sending and the faster network test; waiting reports stay on the Mac).

The profile also decides what is sent, how often and how long it is kept: `MetricsCollectApps`,
`MetricsCollectCrashes`, `MetricsCollectNetwork`, `MetricsCollectStorageScan`, `MetricsAnonymous`
(and `MetricsAnonymousSalt`), `MetricsUploadMinutes` (2–60, reports still made every 2 minutes
and sent together) and `MetricsQueueDays` (1–14, default 7). The table is in
docs/ENTERPRISE.md, "Data collection controls"; the logic in `Sources/SentinelCore/FleetPolicy.swift`.

## File format

`raw/YYYY-MM-DD/HHMM/SERIAL.json.gz` in UTC, HHMM the newest window in the file. Gzipped, one
report a line (usually one line; up to 30 after a hotspot spell or time offline). `schema` 2.

## What is in it

| Part | Fields |
|---|---|
| Device | serial number (`id`, also the certificate's name; `ANON` + 16 hex digits with `MetricsAnonymous`), model, chip, memory, disk size, macOS, app version, hours since restart |
| CPU, graphics | average, 95th percentile, peak (0–100, whole machine) |
| Memory | used % (avg/p95/peak), minutes under pressure and critical, swap used, MB swapped in and out in the window, compressed |
| Power | minutes on battery, battery % at start and end, watts, battery health %, cycles, Low Power Mode, minutes hot, hottest chip °C |
| Network, per minute | link (wifi, ethernet, hotspot, vpn, offline), VPN or zero trust client, Wi-Fi signal, noise, band, link rate, Mbit/s down and up, router and internet delay and loss, DNS time or failure, % of TCP resent. `site` stays nil until the office list exists |
| Internet provider, per network minute (app 1.0.26 and later) | the provider's name (`isp`, for example "Afrihost"), its AS number (`asn`) and the line's public IP address (`ip`). See "Internet provider" below |
| Storage | total, free, GB a day, days until full; after each 6-hourly scan: sizes of the known folders (`StoragePlace.all` keys only), what could be cleaned as counts and GB, local snapshots, whether Full Disk Access was there |
| Apps | top 8 by CPU, top 8 by memory, top 3 by graphics, top 3 by page-ins, top 3 by data moved, each once: name, version, CPU avg and peak (% of one core), memory peak, MB paged in, graphics share, process count, MB received and sent (nettop) |
| Crashes | crash reports (bug type 309/109) and out-of-memory events in the window, by program and version |
| Process starts | how many processes started in the window, the kernel's average share of the processor, and the 5 programs that started the most (name and share). From app 1.0.15 |
| Away | once, after a gap: since when and why (`locked`, `displayOff`, `asleep`, `otherUser`, `notRunning`) |

macOS does not say which process uses swap. Memory peak plus page-ins (memory read back from disk)
stand in for it.

## Internet provider

From app 1.0.26, each network minute also names the internet provider of the line the Mac is on.
The console's **ISP performance** page compares providers with it.

- Looked up only while reports are being sent and `MetricsCollectNetwork` is on. Again when
  the network changes, and every 30 minutes.
- How: the Mac asks `ip.zscaler.com` for the line's public address (through Zscaler, the
  address of the line before Zscaler, not Zscaler's own). If that fails, it asks Cloudflare
  (`https://1.1.1.1/cdn-cgi/trace`). Then it asks Team Cymru over DNS (`*.origin.asn.cymru.com`,
  `AS<n>.asn.cymru.com`) for the address's network (AS number) and the provider's name.
- These services see the Mac's public address, as any web site does. They receive no report
  data.
- What is sent: the provider's name, the AS number and the public address. The public address
  is usually the home or office router's, shared by everyone on that line; it can place a home
  connection roughly.
- To turn it off: `MetricsCollectNetwork` false. That also stops all per-minute network rows.

## Never sent

Web addresses, window titles, file names and paths, command lines, the Wi-Fi network's name,
the Mac's own (local) IP addresses, who is signed in. The line's public IP address **is** sent
from app 1.0.26 (see "Internet provider").

Programs: an app bundle, anything under `~/Library`, `~/Applications` or a hidden folder (`~/.nvm`,
`~/.local`) keeps its name. Any other program in the home folder is someone's own project, and
is sent as "Program in home folder". A crashed program without an app bundle is named only if it
was seen running from somewhere other than the home folder.

Known gap: a person's own tool kept in a hidden folder (`~/.local/bin/mytool`) keeps its name.

## Files

| File | What |
|---|---|
| `Sources/SentinelCore/FleetMetrics.swift` | Report format, the collector, naming rules, crash headers |
| `Sources/SentinelCore/FleetSend.swift` | The queue on disk, when to send, the file format |
| `Sources/SentinelCore/FleetPolicy.swift` | The organisation's data collection controls: sections left out, anonymous ID, upload interval, queue size |
| `Sources/SystemSentinel/FleetUploader.swift` | Sign-in, upload, hotspot detection, backing off |
| `Sources/SystemSentinel/FleetStore.swift` | Feeds the collector from the app's readings, seals each window, keeps the last report in `~/Library/Application Support/SystemSentinel/fleet-last-report.json` |
| `Sources/SystemSentinel/FleetView.swift` | The "what would be sent" window and the Settings card |
| `Tests/SentinelCoreTests/FleetMetricsTests.swift` | Window maths, statistics, naming, crash headers, size |

Try it without the app: `swift run MetricsProbe --collect 60` prints the report from this Mac's
real readings and its compressed size.
