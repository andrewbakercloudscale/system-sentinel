# Fleet console

One CloudFormation stack per company, in that company's own AWS account. Nothing about their
Macs leaves it. `metrics/setup-aws.sh` creates or updates it. The full install guide is
[INSTALL-AWS.md](INSTALL-AWS.md).

    bash metrics/setup-aws.sh --aws-profile PROFILE --region REGION --stack STACK \
        --ca-cert issuing-ca.pem --mail-from sentinel@example.com \
        --domain sentinel.example.com --admin-email it-lead@example.com

For a pilot without an MDM certificate authority, use `--pilot-ca` instead of `--ca-cert`.

> **New: ISP performance.** Which home and office internet providers actually serve our people
> well, and which should we steer people away from? Every Mac (app 1.0.26 or later, fleet
> network reporting on) names its line's provider automatically: no extra agent, nothing for
> people to do, and behind Zscaler it still finds the real line. The page compares providers on
> latency (median and worst 5%), packet loss, dropouts per 100 tests, DNS failures per 100
> lookups and the busiest download and upload (95th percentile of data actually moved, not a
> speed test), with the Macs and people on each, and each Mac's provider, AS number and public
> IP. Use it to negotiate with office ISPs with evidence, advise work-from-home staff, spot one
> provider failing across many homes at once, and prove it is the ISP, not the Mac.
> [More below](#isp-performance).
>
> **Ask it from an AI assistant.** The same figures answer plain-English questions in Claude or
> Cursor through the read-only fleet MCP server: [mcp/README.md](mcp/README.md).

| Part | What it does |
|---|---|
| S3 bucket | `raw/` the Macs' uploads (kept 7 days, `--raw-days`), `merged/` one file per minute, `pq/` the same reports as Parquet by hour and day, `roll/` a row per Mac (and per app) per day (these three kept 760 days, `--keep-days`, so the console can show two years), `directory/` serial to person, `netdiag/` the network checks people run (90 days, `--netdiag-days`), `athena/` query results (7 days), `cache/` saved answers (1 day), `config/` the console's own settings (the security tools list) |
| Roles Anywhere | Macs sign in with their MDM certificate and can only write their own file, and their own `netdiag/<SERIAL>/` folder |
| Merge job (Lambda, every 5 min) | Joins uploads into one file per minute, forces the device ID to the file name, skips oversized (over 2 MB) or malformed files, keeps made-up Macs (ZZTEST*) in their own files. Then compacts finished hours and days into `pq/` and rolls finished days up into `roll/` |
| Glue + Athena | `reports`, `reports_pq`, `macday`, `appday` and `directory` tables (partition projection by day), a workgroup with a 10 GB per-query cap |
| API (API Gateway + Lambda) | Fixed queries only; no SQL from the browser. Only signed-in people (signed cookie). Answers are saved for 10 minutes (2 minutes for Urgent Attention) |
| Sign-in (Lambda + DynamoDB + SES) | Invited people only. A passkey, a 6-digit code by email, or a one-time invite link. No passwords |
| CloudFront + private bucket | The console, with strict security headers; `/api/*` and `/auth/*` go to the API |

## Using the console

The bar at the top has, on every page:

- **Find a person or serial**: a name, a serial number, or the support code a person reads out
  from System Sentinel's About window (for companies that report without names).
- **Period**: last 24 hours, 3, 7, 14, 30 or 90 days. The choice is remembered.
- **Group by**: office or department (from the people directory).
- **Account**: who is signed in, **Add a passkey**, **Sign out**.
- **Export to PDF** (on each page): **This page**, or **All pages** with an executive summary
  first. A person's page has its own **Export to PDF**.

The footer links to **How the score works** (`#about`): the score, its causes and their weights.

## Pages

The menu, left to right. A ▾ opens a group.

| Menu | Page | What it answers |
|---|---|---|
| Overview | Overview | How the whole fleet is doing: the fleet score with memory, processor, network, heat and storage meters; Macs struggling (score under 70); Macs in use now (reported in the last 15 minutes); counts to call, to fix remotely, needing new hardware, and got worse; where the points go, by cause; experience by office or department, hour by hour; incidents (hours when a whole office or department was slow); short lists: needs more memory, got worse, disk nearly full, apps crashing, battery worn, over-specified Macs |
| Urgent Attention | Urgent Attention | What needs someone now, across the estate, in the last 10 minutes, hour, day, week or month. Refreshes every minute. Groups problems that hit many Macs at once (an office's network, a rollout or policy loop, an app version crashing) and single Macs (suddenly much worse, critical memory pressure, process storms, disk under 5 GB, overheating, a bad network), each with what to do |
| Support ▾ | Call list | The proactive team's worklist: who to call, what to fix remotely through MDM, and what hardware to plan. Click a person for their diagnosis |
| Support ▾ | Issues | For each cause (memory, processor, heat, Wi-Fi, office network, internet, name lookups): is it fleet-wide, one office's or department's, or a few people's? With the people and the slow hours |
| Support ▾ | Investigate a person | Every Mac, worst score first. Type a name, serial, support code, office, department or model. A row opens that Mac's page: score over time and its causes, the apps and security tools that cost it most, crashes, process starts, storage, battery, network, recent changes and its network checks |
| Experience ▾ | Heat map | Offices or departments (or the people slow the longest) by hour, or by day for periods over 7 days. Hover or tap a square for details. Grey: not in use. Several measures to colour by |
| Experience ▾ | Network | Wi-Fi, office network, internet path and name lookups by office or department: network score, internet latency each hour, quality at each step (Mac to router, router to internet, DNS), the DNS doctor, measured speeds, the apps that moved the most data, and internet traffic by app |
| Experience ▾ | Network checks | The "Diagnose my network" checks people ran (see below) |
| Experience ▾ | Apps | Apps that stood out in a report (1% of a core, 200 MB, or top 3 for graphics, disk reads or network). Four tabs: **By usage**, **Impact on Macs**, **Versions & changes**, **Crashes** |
| Experience ▾ | Processes | Short-lived processes: scripts, helpers, updaters and agents that start, run for a moment and exit, thousands of times. Which programs start the most, on which Macs, and how the score falls as starts climb. Needs app 1.0.15 or later |
| Estate ▾ | Inventory & ordering | What to order and when (replacements and new joiners), and what to replace, upgrade, repair or hand on, from how each Mac copes with its person's work. Includes the replacement timeline (now, 1, 3, 6, 12 and 18 months) |
| Estate ▾ | Mac types | Every kind of Mac (model, chip, memory) and how it copes; experience by chip generation and by memory; the fleet's make-up, macOS versions and performance over up to 24 months |
| Estate ▾ | Security | Security tools (endpoint protection, DLP, web gateways, compliance agents): what each costs the Macs running it, when they work, versions over time, Macs with two or more, and the path through the web gateway. You can add your own tools to the list (**Save** stores it for everyone) |
| Estate ▾ | Power | Power Management: energy the Macs used while in use, per hour or day, split by Mac generation; the average per Mac; the Macs using the most. Its own range, up to a year |
| ISP performance | ISP performance | Each internet provider the Macs used, against the others (see below) |
| Insights | Insights | What a change did to the fleet (pick an app or agent: a box names the new and old version and lists what got worse and what got better, with both numbers; a table shows every measure for the 5 versions on the most Macs, with the change old → new in green for better, red for worse, grey for too small to matter; crashes are per 100 hours of use), and where problems cluster: the fleet cut by hardware, macOS and app version, with groups doing clearly worse marked red |

## What it looks like

Taken from the made-up test fleet (`fake-fleet.py`: people called "Test User", serials starting ZZTEST), last 7 days.

| | |
|---|---|
| ![Overview: fleet score, struggling Macs, what stands out, and experience by office](docs/images/overview.png) **Overview** | ![Urgent Attention: problems hitting many Macs now, each with what to do](docs/images/urgent.png) **Urgent Attention** |
| ![Call list: who to call, what to fix remotely and what hardware to plan](docs/images/calls.png) **Call list** | ![Heat map: each office hour by hour, coloured by experience](docs/images/heat.png) **Heat map** |
| ![Network: score, latency and quality by office, and the DNS doctor](docs/images/network.png) **Network** | ![Network checks people ran with Diagnose my network](docs/images/netdiag.png) **Network checks** |
| ![Inventory and ordering: what to replace, upgrade or hand on, and the order forecast](docs/images/refresh.png) **Inventory & ordering** | ![Security: what each security tool costs the Macs](docs/images/security.png) **Security** |

## ISP performance

![ISP performance: providers compared over 7 days, a latency line per provider, and the providers table with a verdict for each](docs/images/isp.png)

![People (admins only): invite someone by email, and the list of people with access, their role, passkeys and who invited them](docs/images/people.png)

Compares the internet providers (ISPs) the Macs used. Hour by hour for the last 24 hours; day by
day for longer periods. API: `GET /api/isp?days=N` (Athena, over the network minutes).

Needs System Sentinel **1.0.26 or later**, with fleet metrics on and `MetricsCollectNetwork` not
turned off. Until then the page says no Mac has reported its provider yet. How the Mac finds its
provider: [COLLECTOR.md](COLLECTOR.md), "Internet provider".

- **Right now: the last 60 minutes** (first on the page, like a status page): red, amber or green
  for each provider, against its own usual over the 7 days before, with 5-minute bars of the hour.
  Refreshes every 2 minutes. API: `GET /api/isp-now`.

  | Colour | When (the higher of the floor and the multiple of its usual) |
  |---|---|
  | Red: problem | Line down in 5+ of 100 tests (or 4x usual), 10%+ of minutes with 5%+ packets lost or a failed name lookup (or 4x usual), median latency 150+ ms (or 2.5x usual), or 5+ of 100 name lookups failed (or 4x usual) |
  | Amber: some trouble | The same at 2 / 4% / 80 ms (1.5x) / 2, or 2x usual |
  | Green: normal | None of those |
  | Grey | Fewer than 10 tests in the hour |

  Providers on fewer than 3 Macs say so: the trouble may be those homes' own lines.
- **Tiles**: providers seen, the one with the lowest latency, the one with the most dropouts,
  the most used.
- **Chart**: one measure per provider over time (the 8 providers with the most Macs). Pick the
  measure, then under it pick **Average, Median, 95th or 99th** (percentile). Each choice is
  explained under the chart title in plain words.

  | Measure | What it is | Better | Starts on |
  |---|---|---|---|
  | Latency | Round trip from the Mac to the internet, ms | Lower | Median |
  | Packet loss | Share of test packets to the internet lost, % | Lower | Average |
  | Dropouts | Internet tests where every packet was lost (the line was down), per 100 tests | Lower | Average |
  | DNS failures | Name lookups that failed, per 100 lookups | Lower | Average |
  | Download | Data the Macs actually moved down, Mbit/s | Higher | 95th |
  | Upload | The same for data sent, Mbit/s | Higher | 95th |
  | Macs on it | Different Macs that used the provider (a count: no average or percentile) | | |

  Latency, loss, download and upload percentiles are across all the minutes. A dropout or DNS
  test either failed or did not, so their percentiles are across the Macs (each Mac's own rate);
  their average is all the tests together. With few Macs on a provider, the 99th is its worst Mac.

- **Providers compared**: every provider with its AS number, a verdict (Good, So-so, Poor, from
  latency, loss and dropouts), Macs and people, latency (median and worst 5%), packet loss,
  dropouts per 100 tests, DNS failures per 100 lookups, busiest download and upload. Fewer than
  3 Macs is marked "few Macs: read with care".
- **Each Mac's provider**: each Mac's provider, AS number and public IP address when last seen,
  newest first (up to 500), and how many providers it used. More than one means the person moved
  between lines (home, office, phone hotspot).
- **Why a Mac may have no provider**: what each Mac needs for this page, and, when some Macs sent
  network readings but no provider, how many and the most likely reason for each (app too old,
  or the lookup blocked or turned off), with a "Show the N Macs" list. When any Mac is missing a
  provider this card moves to the top of the page. Each Mac needs:

  | Needed | Why |
  |---|---|
  | System Sentinel 1.0.26 or later | Older versions do not look up the provider |
  | The network (Zscaler, firewall, proxy) lets the Mac reach `https://ip.zscaler.com` and `https://1.1.1.1/cdn-cgi/trace` | They give the public address of the line. Behind Zscaler, if ip.zscaler.com names only Zscaler's own address, no provider is sent |
  | DNS TXT lookups of `*.origin.asn.cymru.com`, `*.origin6.asn.cymru.com` and `*.asn.cymru.com` through the Mac's own DNS | Team Cymru turns the address into the provider's name and AS number |
  | The profile does not set `DisableISPLookup` to true or `MetricsCollectNetwork` to false | Either one turns the lookup off on purpose |

  The Mac itself also says, in Settings, Fleet metrics, whether the lookup worked and what blocked it.

Busiest download and upload are **not a speed test**. They show what people actually pulled and
sent in their busiest minutes. A provider whose users only read email looks slow here.

Latency, loss, dropouts and DNS come from the automatic network test every Mac runs every 2 to 3 minutes
while sending metrics.

The verdict: **Poor** at a median latency of 120 ms or more, 3% loss or more, or 3 or more
dropouts per 100 tests. **So-so** at 60 ms, 1% or 1 dropout. **Good** below all three.

What to do with it:

| Question | Where to look |
|---|---|
| Is our office line worth what we pay? | Find the office's Macs in "Each Mac's provider" (the office shows under each name); compare their provider's latency, loss and dropouts with the others over 30 or 90 days |
| Which provider should a home worker choose? | "Providers compared", sorted by verdict or latency, ignoring providers with few Macs |
| Is a provider down right now? | Period "Last 24 hours", measure **Dropouts**: one provider's line rising in the same hour, on many Macs |
| Is it the person's Mac or their line? | Their Mac's provider in the list, then that provider's figures for everyone on it |

The fleet MCP server answers the same questions with its `isp_performance` tool
([mcp/README.md](mcp/README.md)).

## Network checks

"Diagnose my network" in the Mac app (Light: each app's connections, no admin; Full: also a
headers-only packet capture) uploads `netdiag/<SERIAL>/<STAMP>/summary.json`, `report.txt` and,
for Full, `capture.pcapng`. The console's **Network checks** page (titled "Network
diagnostics") lists them across the fleet for the chosen period, newest first (at most 300), a
person's page lists theirs, and a check opens in full: the network it was on, each connection in
trouble, what the capture saw, and the whole report. "Download report" and "Download capture"
ask the API for a link signed for 5 minutes (`GET /api/netdiag-file`), so nothing downloadable
is kept in the browser. Downloads are logged with who asked. Read straight from S3, no Athena:
`GET /api/netdiag?range=30` (or `&serial=X`), `GET /api/netdiag-one?serial=X&stamp=S`. Kept 90
days (`--netdiag-days N`).

Every signed-in person can read them, as with everything else in the console. A Full check's
capture holds packet headers (addresses, ports, timing, DNS names), never contents.

## Experience score

Every 2-minute report starts on 100 and loses points by cause (memory, processor, heat, Wi-Fi,
office network, internet and Zscaler, DNS). The console always shows the cause with the score.
The weights are in `metrics/lambda/api/api.py` and on the console's "How the score works" page.

## People directory

`directory/*.csv` with the header `serial,person,department,office`. Export it from the MDM
(Intune: Devices > Export; Jamf: Advanced Computer Search). Without it, Macs show by serial
under "Unassigned". Upload: INSTALL-AWS.md, step 7.

## API

All `GET` unless marked, all under `/api/`, all for signed-in people only. `days` is 1 to 90.

| Path | Page |
|---|---|
| `fleet?days=N` | Overview, Call list, Investigate a person, most others |
| `heat?days=N&by=office\|department\|person` | Overview, Heat map, Issues, Network |
| `network?days=N` | Network |
| `apps?days=N` | Apps, Processes |
| `isp?days=N` | ISP performance |
| `dims?days=N`, `impact?app=A&days=N` | Insights |
| `urgent?minutes=M` | Urgent Attention (10 minutes to 31 days) |
| `device?serial=S&days=N` | A person's Mac |
| `hardware?days=N&months=M` | Mac types |
| `joiners` | Inventory & ordering |
| `trends?months=M` | Mac types, Security, the PDF report |
| `security?days=N`; `security-tools` (GET, and POST to save) | Security; also Overview and Call list |
| `power?range=D` | Power (1 to 366 days) |
| `netdiag`, `netdiag-one`, `netdiag-file` | Network checks |

## Made-up fleet

    python3 metrics/fake-fleet.py --days 7 --upload --stack STACK --aws-profile PROFILE --region REGION
    python3 metrics/fake-fleet.py --delete --stack STACK --aws-profile PROFILE --region REGION

It includes five made-up network checks (two Full with a tiny capture, two run by an assistant)
and made-up internet providers.

## Local preview

The console runs from `metrics/console/` with a `config.json` of `{"local": true}` and any
server that answers `/api/*` (for example by invoking the API Lambda directly).

## Sign-in

- `--admin-email E` adds the first **admin** (the support team lead). Admins invite, remove and
  promote everyone else on the console's **People** page (Account ▾ → People: invite and
  remove): each invite is emailed as a one-time link, or shown with a Copy link button when the
  email cannot be sent. Members see the whole console but cannot manage people.
- `--invite E` adds a member from the command line, `--remove E` takes access away.
  Once the `--mail-from` domain is verified in SES, it emails them a link they can open once
  within 7 days; until then it prints the link for you to send yourself. The link signs them in
  and asks them to add a passkey.
- With `--mail-from`, the sign-in page also offers a 6-digit code by email from that address
  (10 minutes, 5 tries, one email per 30 seconds). Add the 3 DKIM CNAME records it prints. SES
  starts in sandbox mode: codes reach only addresses on the verified domain until AWS grants
  production access.
- `--remove E` takes access away and deletes their passkeys. An open session ends within 12 hours.
- Passkeys belong to the console's address: after moving to a new `--domain`, people add one again.
- The cookie is HttpOnly, Secure, SameSite=Strict, signed with a key in Secrets Manager. Every
  sign-in change must come from the console's own address (Origin checked).
