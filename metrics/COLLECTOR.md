# Fleet metrics: the collector

Status: builds the report on the Mac and shows it (Settings → Fleet metrics → See what would be
sent). **Uploads nothing yet.** Uploading (with the certificate sign-in in README.md) is the next step.

## When

One report per 10 minute window, aligned to the clock in UTC (10:00, 10:10 ...), built from the
readings the app already takes every few seconds. A window the Mac slept through has no report.
Time asleep never counts: one reading stands for at most 60 seconds.

With `MetricsBucket` forced by a configuration profile, the network test (pings to the router and
1.1.1.1, a DNS lookup, TCP handshakes where pings are blocked) runs every minute instead of every
3 minutes, so every minute of the report has delay and loss.

Size: about 1 KB gzipped for 40 seconds on a busy Mac; a full window is a few KB.

## What is in it

| Part | Fields |
|---|---|
| Device | model, chip, memory, disk size, macOS, app version, hours since restart. `id` comes from the certificate once uploads exist; nil in the preview |
| CPU, graphics | average, 95th percentile, peak (0–100, whole machine) |
| Memory | used % (avg/p95/peak), minutes under pressure and critical, swap used, MB swapped in and out in the window, compressed |
| Power | minutes on battery, battery % at start and end, watts, battery health %, cycles, Low Power Mode, minutes hot, hottest chip °C |
| Network, per minute | link (wifi, ethernet, hotspot, vpn, offline), VPN or zero trust client, Wi-Fi signal, noise, band, link rate, Mbit/s down and up, router and internet delay and loss, DNS time or failure, % of TCP resent. `site` stays nil until the office list exists |
| Storage | total, free, GB a day, days until full; after each 6-hourly scan: sizes of the known folders (`StoragePlace.all` keys only), what could be cleaned as counts and GB, local snapshots, whether Full Disk Access was there |
| Apps | top 15 by CPU, top 15 by memory, top 5 by graphics, top 5 by page-ins, each once: name, version, CPU avg and peak (% of one core), memory peak, MB paged in, graphics share, process count |
| Crashes | crash reports (bug type 309/109) and out-of-memory events in the window, by program and version |

macOS does not say which process uses swap. Memory peak plus page-ins (memory read back from disk)
stand in for it.

## Never sent

Web addresses, window titles, file names and paths, command lines, the Wi-Fi network's name,
IP addresses, who is signed in.

Programs: an app bundle, anything under `~/Library`, `~/Applications` or a hidden folder (`~/.nvm`,
`~/.local`) keeps its name. Any other program in the home folder is someone's own project, and
is sent as "Program in home folder". A crashed program without an app bundle is named only if it
was seen running from somewhere other than the home folder.

Known gap: a person's own tool kept in a hidden folder (`~/.local/bin/mytool`) keeps its name.

## Files

| File | What |
|---|---|
| `Sources/SentinelCore/FleetMetrics.swift` | Report format, the collector, naming rules, crash headers |
| `Sources/SystemSentinel/FleetStore.swift` | Feeds the collector from the app's readings, seals each window, keeps the last report in `~/Library/Application Support/SystemSentinel/fleet-last-report.json` |
| `Sources/SystemSentinel/FleetView.swift` | The "what would be sent" window and the Settings card |
| `Tests/SentinelCoreTests/FleetMetricsTests.swift` | Window maths, statistics, naming, crash headers, size |

Try it without the app: `swift run MetricsProbe --collect 60` prints the report from this Mac's
real readings and its compressed size.
