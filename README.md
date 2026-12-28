# System Sentinel

**Find out what is wrong with your Mac, why, and fix it in a click.**

_Formerly CPU Sentinel: installing 0.7.0 replaces it and keeps your settings and history._

System Sentinel lives in the menu bar. It opens on **Checkup**, which finds what is wrong on
its own (running hot, memory short, battery draining fast, the disk filling, an app keeping
the Mac awake or crashing) and lets you pick what feels wrong from twelve symptoms, each with
fix buttons. It samples every process every 5 seconds and shows the load on a gauge, as charts and as plain-English insights. It records which apps used the
most CPU over the last day and week, and explains what each macOS process is for. The
Energy tab shows the Mac's power draw, which apps cost the most battery, what keeps the Mac
awake and how the battery is wearing. When
something gets stuck at high CPU it tells you, and it can kill that process in one click or
automatically.

![The Checkup tab: what was found on its own, each with Fix it and Ignore, and twelve symptoms to pick from](docs/images/checkup-light.png)

## Install

**Easiest:** open Terminal (Cmd+Space, type Terminal, press Return), paste this line and press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/andrewbakercloudscale/system-sentinel/main/install.sh | bash
```

It runs [install.sh](install.sh): downloads the latest release, installs it to Applications,
clears the quarantine flag and opens it. Run it again any time to update. To share it,
click **Share with a friend** in About (or **Share** at the bottom of the main window).

**Or** keep a copy of the script in your home folder. Paste this into Terminal. It saves
[install.sh](install.sh), then runs it:

```bash
curl -fsSL https://raw.githubusercontent.com/andrewbakercloudscale/system-sentinel/main/install.sh -o ~/install-system-sentinel.sh && bash ~/install-system-sentinel.sh
```

Run `bash ~/install-system-sentinel.sh` again any time to update. You need macOS 14 (Sonoma) or later, on an Apple chip (M1 or later) or an Intel Mac. The script checks first and says so if this Mac cannot run it, installs only an app signed by the publisher, and on an account that is not an administrator installs to your own Applications folder.

**Or** download [System-Sentinel.dmg](https://github.com/andrewbakercloudscale/system-sentinel/releases/latest/download/System-Sentinel.dmg), open it and drag the app into Applications.
Look for the red chip ![menu bar icon](docs/images/menubar-normal.png) in the menu bar.

**Or with Homebrew** (the first line is Homebrew's one-time check for a tap that is not its own):

```sh
brew trust --cask andrewbakercloudscale/tap/system-sentinel
brew install --cask andrewbakercloudscale/tap/system-sentinel
```

**For organisations:** updates from your own S3 bucket instead of GitHub, builds you sign with
your own Developer ID, or compiling on each Mac: see [docs/SELF-HOSTING.md](docs/SELF-HOSTING.md).
Fleet rollout through MDM: [docs/ROLLOUT.md](docs/ROLLOUT.md) and [docs/ENTERPRISE.md](docs/ENTERPRISE.md).

**Build from source instead** (needs Xcode or its command line tools, `xcode-select --install`):

```bash
git clone https://github.com/andrewbakercloudscale/system-sentinel.git
cd system-sentinel
bash scripts/build-app.sh      # runs the tests, builds, installs to ~/Applications, launches
```

## Why

On a Mac that feels slow, Activity Monitor gives you a list of numbers. It doesn't tell you:

- **which processes are a problem** rather than a passing spike;
- **what a process is,** like `mediaanalysisd`, `knowledgeconstructiond` or `WindowServer`;
- **whether it's safe to kill** a process;
- **which app used the most CPU** over the last day or week;
- **what is draining the battery,** or keeping the Mac awake with the lid open.

System Sentinel answers each of those. It was built after a macOS energy logger
(`PerfPowerServices`) used one and a half cores for 37 hours and nothing said so.

## Highlights

| | |
|---|---|
| **Checkup: what's wrong, and the fix** | Found on its own, or picked from twelve symptoms (Slow or hot, Battery drains, Disk full, Wi-Fi or internet, Won't sleep, Mic or camera, App crashes or won't open, Bluetooth, Display or dock, Video goes black, iCloud stuck, Restarted by itself). Then the checks, performance first and security last, and the everyday restarts (sound, Bluetooth, Wi-Fi, Finder, iCloud sync). **Ignore** what is on purpose. |
| **Ask your AI assistant** | Ask Claude, Cursor or any MCP client "why is my Mac slow?" or "what is wrong with my network?" and it asks System Sentinel on your Mac. Read-only. IT gets the same for the whole fleet. [More below](#ask-your-ai-assistant-mcp). |
| **ISP performance, for IT** | With fleet metrics on, each Mac reports which internet provider it is on, and the fleet console compares the providers: latency, packet loss, dropouts, DNS failures and busiest download and upload. [More below](#isp-performance). |
| **Route test** | mtr-style, for a minute up to an hour: loss, delay and jitter at every hop, a chart of when it happened, and a report to send your provider. |
| **Insights in plain English** | "WindowServer is busy because the screen is being captured", "Photos is analysing your library", "3 Chrome tab processes use 40% together". Click **More** to see what is happening, each process involved and who started it, and numbered steps to fix it. |
| **One-click fixes** | Insights carry buttons that act, not just advise: **Quit Slack**, **Let the Mac sleep (stop 5 caffeinate)**, **Turn on Low Power Mode**, or the exact System Settings page. A minute after you quit or kill something it tells you what changed: "power 14 W → 6 W, about 4 hours more battery". |
| **Heat and power alerts** | A pop-up when the Mac runs hot or draws more than your chosen watts (default 25 W) for your chosen minutes (default 3), naming the likely culprit with Kill and Ignore buttons. |
| **Explain with ChatGPT** | The sparkles button opens ChatGPT with a ready-made prompt: the process, its CPU history, your Mac model and its busiest processes, asking what it is and how to bring it down. |
| **Battery and energy** | Live power draw in watts and a 7 day chart, time left, energy use and idle wakeups by app with an estimate of the minutes each costs per hour on battery, sleep blockers (including `caffeinate` "on behalf of" a terminal tool) with a Kill button, and battery health: capacity, cycles and macOS's own verdict. |
| **Beyond the CPU** | Memory pressure and swap, graphics load, screen brightness and displays, network and disk by app, how the Mac sleeps (dark wakes and their causes, charge lost with the lid shut), battery wear over time with a projected date for 80%, and charging habits. Chrome's tabs ranked by likely energy use, with Show and Close. |
| **Performance and efficiency cores** | Per-core load on the Overview, split into the efficiency cores macOS uses for background work and the performance cores that draw most of the power. |
| **Reports** | "Today in brief" in plain sentences, comparison with your usual week, apps working far above their own usual, and a weekly report on the Events tab with an optional Monday notification. Export it as Markdown or PDF. |
| **History from 30 minutes to a week** | CPU by app over the last 30 minutes, 3, 6 or 24 hours, or 7 days, the heaviest users and when each one peaked. Kept across restarts and sleep. |
| **Know when a process started** | Every process shows its uptime, so a renderer that has been busy for 13 days is easy to spot. |
| **Kill anything, carefully** | One-click kill for your own processes, your password for root ones, a separate sudo button with a warning for core macOS processes, and Force kill (kill -9) for anything that ignores a kill. **Kill many at once:** filter on `python`, a script's name or any part of a command line, Select all, untick what to keep, Kill selected; scripts are listed by name with the folder they were started in; each family in Why is it slow?, optionally with the parents that keep starting them, or stop the background service that relaunches them. A banner says whether it worked and who relaunched it if it came back. |
| **Heavy processes, remembered** | Anything that kept a whole core busy or used 1 GB is kept for 7 days on the Events tab with its script, command, folder and parent, so a runaway that has already ended can still be named. A **memory runaway** alarm (2 GB in 3 minutes) names the script and offers Kill before the Mac starts swapping. |
| **Rules that remember** | Per app: alert (the default), ignore, ignore during work hours or overnight, auto-kill, auto-kill on battery, or auto-kill only under 30% battery. Auto-kill is limited to 3 kills an hour per app. Rules (a page on Settings) also lists every launch agent and daemon that starts by itself, with its CPU. |
| **Dark mode, and a window you can move** | Every screen is designed for light and dark. **Open in window** moves the panel into a normal window you can drag and resize. The menu bar can show CPU load, watts or battery beside the icon. |

## Screenshots

### Overview
The load on a gauge, what is using the CPU now and over the last hour, cores and memory.

![The Overview tab: a load gauge, a donut of what is using CPU now, and a last-hour chart by app](docs/images/overview-light.png)

### Processes
The top 30, each with uptime, a 15 minute trend, averages, memory and Kill.

![Processes tab](docs/images/processes-light.png)

### Trends
A page on Overview. CPU by hour, stacked by app, and the heaviest users over 24 hours or 7 days.

![Trends page](docs/images/trends-light.png)

### Energy

Power draw, energy by app, what keeps the Mac awake, and battery health.

![Energy tab](docs/images/energy-light.png)

### Events
Everything flagged, killed or auto-killed over 7 days.

![Events tab](docs/images/events-light.png)

### Settings
What counts as a stuck process, and launch at login.

![Settings tab](docs/images/settings-light.png)

### Dark mode
Every screen has its own dark design.

![Trends page in dark mode](docs/images/trends-dark.png)

## For companies (Enterprise)

Roll System Sentinel out to your company's Macs through MDM (Jamf, Intune, Kandji/Iru, Mosyle,
Workspace ONE or similar) and, if you want it, run **System Sentinel Fleet**: a web console in
**your own AWS account** that shows how every Mac copes with its person's work. Each Mac writes
straight to a bucket you own; nothing about your Macs is sent to anyone else.

**Step-by-step setup guide: [cloudscale.consulting/system-sentinel/enterprise/](https://cloudscale.consulting/system-sentinel/enterprise/)**

**Full rollout guide (AWS, MDM, security review, pilot checks): [web page](https://andrewbakercloudscale.github.io/system-sentinel/rollout-guide/), [PDF](https://andrewbakercloudscale.github.io/system-sentinel/rollout-guide/System-Sentinel-Rollout-Guide.pdf) and a [one-page MDM checklist](https://andrewbakercloudscale.github.io/system-sentinel/rollout-guide/checklist.html).**

In short:

1. **Deploy the console** with `metrics/setup-aws.sh --region R --ca-cert issuing-ca.pem`
   (plus `--domain`, `--mail-from`, `--time-zone`, `--admin-email`; `--pilot-ca` for a few Macs
   without MDM). It creates everything and prints the DNS records to add.
2. **Sign in** with the one-time invite link it prints, then a passkey (or a 6-digit code by
   email). `--admin-email` makes that first person an admin, who then invites, promotes and
   removes the rest of the team on the console's **People** page. No passwords.
3. **Upload the people directory**, a CSV of `serial,person,department,office`, to
   `directory/people.csv` in the bucket. Every page can then group by office or department.
4. **Configure the Macs:** `metrics/make-setup.sh --mdm jamf|intune|kandji|mosyle|workspaceone|other
   --issuer "Your issuing CA"` writes the settings profile; your MDM issues each Mac a certificate
   named after its serial; push [SystemSentinel-Managed.mobileconfig](docs/SystemSentinel-Managed.mobileconfig),
   the `.pkg` from the releases, and optionally a privacy profile from `scripts/make-pppc.sh` (or right-click Help > Save privacy profile for IT in the app).
5. **Mark your security tools** on the console's Security page ("Your security tools"): 46
   are known by name; add your own by part of the program's name. Macs never send paths, so
   matching is by name only.
6. **Roll out:** a pilot of 10 to 20 Macs for a week, then waves of about 10%, 40% and the rest.

What a Mac sends, and never sends (web addresses, window titles, file paths, command lines, the
Wi-Fi network's name, IP addresses other than the line's public address described below),
anonymous IDs with support codes, costs, updates, troubleshooting and uninstall are all in the
guide.

### ISP performance

Which internet provider is letting your people down? With fleet metrics on, every Mac reports
the provider of the line it is on, by itself: the provider's name, its network (AS number) and
the public address. Behind Zscaler it reports the real line underneath, not Zscaler's own
address. The console's **ISP performance** page then compares the providers, day by day or hour
by hour:

- latency (median and worst 5%) and packet loss;
- dropouts per 100 tests (tests where every packet was lost) and DNS failures per 100 lookups;
- busiest download and upload: the 95th percentile of data the Macs actually moved, not a speed
  test;
- how many Macs and people use each provider, and each Mac's current provider and the ones it
  used before.

Use it to:

- bring evidence to the table when you negotiate with your offices' providers;
- advise people who work from home which providers hold up and which do not;
- spot a provider's outage across many homes at once, before the tickets arrive;
- show that a complaint is the line, not the Mac.

It needs app 1.0.26 or later, fleet metrics set up, and `MetricsCollectNetwork` on (the
default). The lookup and exactly what it sends are in
[ENTERPRISE.md](docs/ENTERPRISE.md#data-collection-controls-fleet-metrics). The fleet MCP's
`isp_performance` tool answers the same questions in plain English.

Docs in this repository: [managed settings and network traffic](docs/ENTERPRISE.md),
[rollout checklist](docs/ROLLOUT.md), [self-hosting: your own bucket, build and
signature](docs/SELF-HOSTING.md), [signing](docs/SIGNING.md). The fleet console's code is in
`metrics/`, with its full install guide `metrics/INSTALL-AWS.md`. Its newest parts, the ISP
performance page and the fleet MCP (`metrics/mcp/`), are on the `metrics` branch until they are
merged. Fleet metrics need an app version that includes them (Settings shows a **Fleet
metrics** card).

## Ask your AI assistant (MCP)

Two MCP servers let an AI assistant (Claude, Cursor or any MCP client) answer in plain English
from what System Sentinel measures. Both are read-only: they never kill, clean or change
anything.

### On your Mac: `sentinel-mcp`

It ships inside the app, at `Contents/MacOS/sentinel-mcp`. Everything runs as you, no admin
needed, and nothing leaves the Mac except what you send your assistant. Ask, for example:

- "Why is my Mac slow?"
- "What is using my battery?"
- "My video calls keep freezing. Watch my network for a minute while I make it happen."
- "What did System Sentinel kill or flag this week?"

| Tool | What it answers |
|---|---|
| `why_is_it_slow` | What is wrong right now, worst first, with why and what to do |
| `mac_status` | CPU, memory pressure and swap, GPU, heat, battery, disk, uptime, busiest apps |
| `checkup` | Every check behind one symptom: `slow`, `battery`, `disk` or `sleep` |
| `top_apps` | The apps using the most CPU or memory, helpers folded into their app |
| `recent_events` | What System Sentinel flagged or killed over the last days |
| `network_now` | The network in a few seconds: connection type, VPN or security client, router delay and loss, DNS |
| `diagnose_network` | Watches every connection for 10–120 s while you make the problem happen, then names each app-to-server connection in trouble (no answer, resets, zero window, retransmits, slow round trips), with names, network owners and a route test. Saved like the app's own checks |
| `network_reports` | Earlier network checks, including the app's Full checks with packet capture, in full on request |

Network checks are saved in `~/Library/Application Support/SystemSentinel/Network reports/`. Where your
organisation runs the fleet console, the app sends each one to IT support (see
[ENTERPRISE.md](docs/ENTERPRISE.md#network-fault-check-and-packet-capture)). A packet capture needs the
admin-approved helper and runs only from the app's Full check.

Claude Code:

```bash
claude mcp add system-sentinel -- "/Applications/System Sentinel.app/Contents/MacOS/sentinel-mcp"
```

Claude Desktop (`~/Library/Application Support/Claude/claude_desktop_config.json`):

```json
{ "mcpServers": { "system-sentinel": { "command": "/Applications/System Sentinel.app/Contents/MacOS/sentinel-mcp" } } }
```

Try one tool from Terminal: `".../sentinel-mcp" --call why_is_it_slow`.

### For IT, the whole fleet: the fleet MCP

`metrics/mcp/fleet_mcp.py` (on the `metrics` branch, with its README) asks your fleet console
the same way. It signs in with your own AWS identity and calls the console's API function
directly (`aws lambda invoke`): no new web address, no password, Python 3 and the AWS CLI only.
Only console admins should have the AWS permissions it needs. Ask, for example:

- "How is the fleet doing this week, and who is struggling most?"
- "Is anything on fire right now?"
- "Which internet provider has the most dropouts this month?"
- "What did Thandi's network check find?"

| Tool | What it answers |
|---|---|
| `fleet_summary` | Macs, average score and change, struggling Macs, points lost by cause, each office or department, the 10 worst |
| `struggling_macs` | The worst Macs, or the worst for one cause (memory, processor, heat, Wi-Fi, office network, internet, name lookups) |
| `urgent_now` | Macs far below their usual in the last minutes, and apps crashing now |
| `find_mac` | A person's Mac by part of their name or serial |
| `mac_detail` | One Mac: score and causes, worst days, heaviest apps, crashes, process storms, recent changes |
| `apps` | The heaviest apps, the ones crashing on the most Macs, process storms |
| `security_tools` | What each security tool costs the Macs, versions, Macs with two or more |
| `network` | Internet and office network round trip, loss, speed, DNS and Wi-Fi by office or department |
| `isp_performance` | Internet providers compared: latency, loss, dropouts, DNS failures, busiest download and upload, Macs and people on each, over time, and which provider each Mac is on |
| `network_diagnostics` | The "Diagnose my network" checks people ran, newest first, and one in full |

## Things to know

**Figures**

- **History is kept 90 days by default**; 7, 14 or 28 in Settings. After a week, hourly app history folds the smallest apps into "Other apps"; after 28 days, memory and power keep one reading per 10 minutes.
- **Power per app is an estimate.** The Mac measures only its total draw. Each hour, the draw
  above idle (2.5 W for screen and idle chip) is split between apps by their Energy Impact.
- **Swap per app includes compressed memory.** macOS reports how much of an app's memory is
  out of RAM, but does not split compressed from swapped.
- **Top 10 memory users** come from the five largest apps at each reading, so averages are
  over the readings an app was among them.
- **Graphics history** is kept from version 0.8.64.
- **Next Mac** prices are Apple's US list prices before tax, with estimated upgrade steps.
  Memory counts as short only when macOS reported memory pressure, not because RAM is full.

**Installing and updating**

- **Signed with a Developer ID** (Developer ID Application: Andrew Baker, Team ID `6FFVAKTKNB`) **and notarised by Apple** from 1.0.14 on. Copies of 1.0.13 and
  older refuse it as an update, because the signer changed: install it once with the line above,
  the .dmg or the .pkg. macOS may ask again for permissions such as Full Disk Access.
- **Updates install only from the same signer** as the copy already installed, and never
  roll back. A build signed by anyone else is refused.
- **Changing signer** (to an organisation's own Developer ID) is a fresh install through MDM,
  not an update. Make a new privacy profile from the new build too.
- **Own update bucket** (`UpdateURL`): Macs fetch over plain HTTPS without credentials, so the
  bucket must be readable without them. Limit it to the corporate network or put CloudFront
  in front ([details](docs/SELF-HOSTING.md#bucket-access)).
- **Compiled on each Mac** without a certificate: the copy runs only on that Mac, asks for its
  privacy permissions again after each rebuild, and refuses prebuilt updates. Run the
  installer again to update.

## Documentation

- **[Online user guide](https://cloudscale.consulting/system-sentinel/):** every screen with
  screenshots. **Help** (Cmd ?) in the app opens it.
- **[User guide](docs/guide.md):** every screen, reading the charts, insights, killing
  processes, rules, notifications, privacy, reset, uninstall and troubleshooting.
- **[Process guide](docs/processes.md):** what the common macOS background processes are,
  why they get busy, and whether to kill them.
- **For IT:** [rollout checklist](docs/ROLLOUT.md), [managed settings and network
  traffic](docs/ENTERPRISE.md), [self-hosting: your own bucket, build and
  signature](docs/SELF-HOSTING.md), [signing](docs/SIGNING.md).
- **[PLAN.md](PLAN.md):** why it was built, the design and what is next.

## Safety, in short

- Core macOS processes (WindowServer, kernel_task, launchd, Finder, Dock and others) are never
  killed automatically and have no Kill button. Their **sudo kill** button warns you what will
  happen first.
- Root processes need your admin password and are never auto-killed.
- Auto-kill applies only to apps you opted in, at most 3 times an hour each.

## Privacy

Nothing about you, your files or your apps is uploaded, and there is no tracking, unless your
organisation turns on fleet metrics, which go only to its own AWS account. History stays in
`~/Library/Application Support/SystemSentinel/`. To test the connection the app itself pings
1.1.1.1 every 3 minutes, asks your DNS servers about www.apple.com and one made-up name and
loads captive.apple.com every 10 minutes, checks the certificates of github.com, npm and PyPI
every 30 minutes, and asks GitHub for updates every 6 hours. The speed test, route test and DNS
map contact Apple, Cloudflare, Google, Zscaler and Team Cymru only when you run them.
**Explain** copies a prompt describing the process and your Mac and opens ChatGPT; OpenAI
receives it only if you paste and send it. Every destination, for IT:
[ENTERPRISE.md](docs/ENTERPRISE.md#network-traffic). [Details](docs/guide.md#files-and-privacy).

## Uninstall

Quit it (Quit at the bottom of the panel), then in Terminal:

```bash
rm -rf "/Applications/System Sentinel.app" ~/Library/Application\ Support/SystemSentinel
defaults delete consulting.cloudscale.systemsentinel
```

Then remove it from System Settings, General, Login Items, and from Privacy & Security if you
gave it Full Disk Access or Automation. To start fresh without uninstalling, use **Settings,
Diagnostics, Reset all settings…**.

## Development

```bash
swift test                     # the tests, including a real CPU burner that must be flagged and killed
swift build                    # debug build
bash scripts/build-app.sh      # test, build, bundle, install to ~/Applications, launch
bash scripts/release.sh        # universal zip, .dmg and .pkg in dist/, signed with the publisher's
                               # Developer ID and notarised (docs/SIGNING.md)
bash scripts/publish-release.sh NOTES.md  # release.sh, a 60 s live test, then tag, push, publish the zip,
                               # both .dmg files, the .pkg and SHA256SUMS, check the website's
                               # .dmg link serves it, and copy the .dmg files to S3
bash scripts/publish-s3.sh --bucket B --region R  # a release to an organisation's own bucket (docs/SELF-HOSTING.md)
bash scripts/build-on-device.sh  # compile and install on this Mac, ad-hoc or SIGN_IDENTITY signed
```

To render every tab, in light and dark, to PNG files without touching your data:

```bash
"build/System Sentinel.app/Contents/MacOS/SystemSentinel" --snapshot /tmp/shots --after 600 --expand 2
```

`--after` sets how many seconds to sample before rendering (default 22). `--expand` opens
only the first n insights (default all). The README screenshots are made this way.

The code is split into `SentinelCore` (sampling, detection, history, insights; tested) and
`SystemSentinel` (the SwiftUI app).

## Licence

MIT. See [LICENSE](LICENSE).

Data built into the app:

- Country and network owner of an IP address: [DB-IP](https://db-ip.com) IP to Country Lite and IP to ASN Lite, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- World map: [Natural Earth](https://www.naturalearthdata.com), public domain.
- Threat lists: [Tor Project](https://metrics.torproject.org/onionoo.html) relay list (public) and [abuse.ch Feodo Tracker](https://feodotracker.abuse.ch) (CC0). Refreshed daily, with [Emerging Threats](https://rules.emergingthreats.net) compromised IPs and [Spamhaus DROP](https://www.spamhaus.org/blocklists/do-not-route-or-peer/), which are downloaded but not redistributed.
