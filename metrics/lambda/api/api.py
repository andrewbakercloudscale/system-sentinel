"""Console API: fixed Athena queries over merged/, behind the Cognito sign-in.

GET /api/fleet?days=7              one row per Mac, this period and the one before (for "what changed")
GET /api/heat?days=7&by=office     experience by office (or department) and hour
GET /api/network?days=7&by=office  Zscaler vs direct, Wi-Fi vs wired, per office
GET /api/apps?days=7               apps (overall and per version) and crashes across the fleet
GET /api/dims?days=7               the fleet by Mac model, macOS version and app version
GET /api/impact?app=X&days=7       one app by version and hour: the effect of a rollout
GET /api/device?serial=X&days=7    one Mac: timeline, apps, crashes, time away
GET /api/power?range=30           energy used while in use, by day (hour, week), generation and office, up to a year
GET /api/hardware?days=7&months=12  Mac types: performance by model, chip and memory over time; fleet make-up over up to 24 months
GET /api/trends?months=12          versions over up to 24 months: macOS, and each security tool
GET /api/security?days=7          security tooling: each tool's cost to the Macs running it, per Mac, by hour
GET /api/urgent?minutes=60         the last 10 minutes, hour, day, week or month, against the 7 days before: what needs attention now

No SQL comes from the browser: every query is built here from checked parameters.

Experience score (0-100) per 2-minute report: 100 minus points lost to each cause. The console
shows the score and the cause that cost the most points, so "slow" always comes with "because".
  Memory   up to 40: minutes at critical memory pressure, swap-ins
  CPU      up to 20: p95 above 85%
  Heat     up to 10: minutes throttled hot
  Wi-Fi    up to 20: signal weaker than -70 dBm
  Office   up to 25: slow or lossy to the router (the local network)
  Internet up to 35: latency beyond the router over 80 ms, packet loss, under 2 Mbps down
  DNS      up to 15: failed or slow lookups
"""
import base64
import gzip
import hashlib
import hmac
import json
import os
import re
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

import boto3

athena = boto3.client("athena")
s3 = boto3.client("s3")
BUCKET = os.environ.get("BUCKET", "")
WORKGROUP = os.environ["WORKGROUP"]
DATABASE = os.environ["DATABASE"]
TZ = os.environ.get("TIME_ZONE", "UTC")
if not re.fullmatch(r"[A-Za-z_]+(/[A-Za-z_+-]+)*", TZ):
    TZ = "UTC"
CAUSES = ["mem", "cpu", "heat", "wifi", "lan", "net", "dns"]


# Reports are kept two ways. merged/ (the "reports" table) is gzipped JSON, one file per 10 minutes,
# for today and anything not yet compacted. Each finished day is then compacted (merge.py) into
# pq/ (the "reports_pq" table): Parquet, one day a file, sorted by Mac, with each report's network
# summary and score already worked out. Athena then reads only the columns a query uses, skips
# other Macs' rows on a Mac's page, and does the network unnest and the score once per report
# instead of on every query. pq/state.json says how far compaction has got.
RAW = ("schema, serial, device, start_time, end_time, awakeminutes, cpu, memory, gpu, power, network, storage, apps, "
       "crashes, starts, away")
DERIVED = ("rate, lat, loss, lan, lanloss, dns, dnsfail, rssi, down, up, link, vpn, "
           "p_mem, p_cpu, p_heat, p_wifi, p_lan, p_net, p_dns, score")


def scored(where):
    """CTEs r0, n0, f0, sc: reports (JSON) matching `where`, with each report's network summary
    and score. Kept in step with SCORED in merge.py, which writes the same columns to pq/."""
    return f"""r0 AS (
  SELECT r.schema, r.serial, r.device, r.start_time, r.end_time, r.awakeminutes, r.cpu, r.memory, r.gpu, r.power, r.network,
         r.storage, r.apps, r.crashes, r.starts, r.away, from_iso8601_timestamp(r.start_time) ts,
         coalesce(r.starts.count, 0) / (greatest(r.awakeminutes, 0.5) * 60) rate
  FROM reports r WHERE {where}
), n0 AS (
  SELECT serial, ts, avg(n.internetms) lat, avg(n.internetloss) loss, avg(n.routerms) lan, avg(n.routerloss) lanloss,
         avg(n.dnsms) dns, count_if(n.dnsfailed) dnsfail, avg(IF(n.link = 'wifi', n.rssi)) rssi,
         avg(n.downmbps) down, avg(n.upmbps) up, max_by(n.link, n.m) link, max_by(n.vpn, n.m) vpn
  FROM r0 CROSS JOIN UNNEST(r0.network) AS t(n) GROUP BY serial, ts
), f0 AS (
  SELECT r0.*, n0.lat, n0.loss, n0.lan, n0.lanloss, n0.dns, n0.dnsfail, n0.rssi, n0.down, n0.up, n0.link, n0.vpn,
    least(40, 40 * coalesce(r0.memory.criticalminutes, 0) / greatest(r0.awakeminutes, 0.5) + coalesce(r0.memory.swapinmb, 0) / 15) p_mem,
    IF(r0.cpu.p95 > 85, least(20, (r0.cpu.p95 - 85) * 1.5), 0) p_cpu,
    least(10, 5 * coalesce(r0.power.hotminutes, 0)) p_heat,
    IF(n0.rssi < -70, least(20, (-70 - n0.rssi) * 1.5), 0) p_wifi,
    least(25, greatest(0, coalesce(n0.lan, 0) - 15) / 3 + coalesce(n0.lanloss, 0) * 5) p_lan,
    least(35, greatest(0, coalesce(n0.lat, 0) - coalesce(n0.lan, 0) - 80) / 6 + coalesce(n0.loss, 0) * 6
              + IF(n0.down < 2, 8, 0)) p_net,
    least(15, coalesce(n0.dnsfail, 0) * 7.5 + greatest(0, coalesce(n0.dns, 0) - 100) / 20) p_dns
  FROM r0 LEFT JOIN n0 ON n0.serial = r0.serial AND n0.ts = r0.ts
), sc AS (
  SELECT f0.*, greatest(0, 100 - p_mem - p_cpu - p_heat - p_wifi - p_lan - p_net - p_dns) score FROM f0
)"""


_through = {"at": 0, "day": None}


def compacted_through():
    """The last day in pq/ (None before the first compaction), read at most once a minute."""
    if time.time() - _through["at"] > 60:
        try:
            st = json.loads(s3.get_object(Bucket=BUCKET, Key="pq/state.json")["Body"].read())
            _through["day"] = datetime.strptime(st["through"], "%Y-%m-%d").date()
        except Exception:  # noqa: BLE001 - no state yet: read merged/ only
            _through["day"] = None
        _through["at"] = time.time()
    return _through["day"]


def span(days, minutes=None, both=False):
    """The period as SQL pieces: since (to the 10 minutes, so the same question asks the same SQL
    and Athena can reuse the answer), the first and last dt to read, and where pq/ stops."""
    now = datetime.now(timezone.utc)
    since = now - (timedelta(minutes=minutes) if minutes else timedelta(days=days * (2 if both else 1)))
    since = since.replace(second=0, microsecond=0) - timedelta(minutes=since.minute % 10)
    d0, d1 = (since - timedelta(days=1)).date(), (now + timedelta(days=1)).date()
    return since, d0, d1, compacted_through()


def group_of(serial):
    return "test" if serial.startswith("ZZTEST") else "fleet"


def base(days, serial=None, both=False, minutes=None):
    """CTEs b (reports + directory) and s (the same: b already carries the score and its parts)."""
    since, d0, d1, cut = span(days, minutes, both)
    who = f"AND r.serial = '{serial}'" if serial else ""
    fresh0 = max(d0, cut + timedelta(days=1)) if cut else d0
    fresh = (f"r.dt BETWEEN '{fresh0}' AND '{d1}' {who} "
             f"AND from_iso8601_timestamp(r.start_time) >= from_iso8601_timestamp('{since:%Y-%m-%dT%H:%M:%SZ}')")
    old = ""
    if cut and cut >= d0:
        g = f"AND g = '{group_of(serial)}' AND serial = '{serial}'" if serial else ""
        old = f"""
  UNION ALL
  SELECT {RAW}, with_timezone(ts, 'UTC') ts, {DERIVED} FROM reports_pq
  WHERE dt BETWEEN '{d0}' AND '{min(cut, d1)}' {g} AND ts >= TIMESTAMP '{since:%Y-%m-%d %H:%M:%S}'"""
    return f"""
WITH dir AS (
  SELECT serial, max(person) person, max(department) department, max(office) office FROM directory GROUP BY serial
), {scored(fresh)}, u AS (
  SELECT {RAW}, ts, {DERIVED} FROM sc{old}
), b AS (
  SELECT u.*, u.awakeminutes aw,
         coalesce(nullif(d.person, ''), u.serial) person,
         coalesce(nullif(d.department, ''), 'Unassigned') department,
         coalesce(nullif(d.office, ''), 'Unassigned') office
  FROM u LEFT JOIN dir d ON d.serial = u.serial
), s AS (SELECT * FROM b)"""


def reports_src(days=None, since_d0=None):
    """Raw reports (no score) over a long period, as a subquery with ts: pq/ for compacted days,
    merged/ for the rest. For the queries that look back months and need only a few columns."""
    since, d0, d1 = since_d0 if since_d0 else span(days)[:3]
    cut = compacted_through()
    fresh0 = max(d0, cut + timedelta(days=1)) if cut else d0
    parts = []
    if cut and cut >= d0:
        parts.append(f"SELECT {RAW}, with_timezone(ts, 'UTC') ts FROM reports_pq "
                     f"WHERE dt BETWEEN '{d0}' AND '{min(cut, d1)}' AND ts >= TIMESTAMP '{since:%Y-%m-%d %H:%M:%S}'")
    parts.append(f"SELECT {RAW}, from_iso8601_timestamp(start_time) ts FROM reports WHERE dt BETWEEN '{fresh0}' AND '{d1}' "
                 f"AND from_iso8601_timestamp(start_time) >= from_iso8601_timestamp('{since:%Y-%m-%dT%H:%M:%SZ}')")
    return "(" + " UNION ALL ".join(parts) + ")"


PARTS = ", ".join(f"avg(p_{c}) p_{c}" for c in CAUSES)


def q_fleet(days):
    since = span(days)[0].strftime("%Y-%m-%dT%H:%M:%SZ")
    return {"macs": base(days, both=True) + f"""
SELECT serial, IF(ts >= from_iso8601_timestamp('{since}'), 'now', 'before') period,
  max_by(person, ts) person, max_by(department, ts) department, max_by(office, ts) office,
  max_by(device.model, ts) model, max_by(device.chip, ts) chip, max_by(device.memorygb, ts) memgb,
  max_by(device.diskgb, ts) diskgb, max_by(device.macos, ts) macos, max_by(device.app, ts) app,
  max_by(device.uptimehours, ts) uptime, to_iso8601(max(ts)) last_seen, count(*) reports, sum(aw) awake_min,
  avg(score) score, count_if(score < 70) * 100.0 / count(*) slow_pct, {PARTS},
  avg(memory.usedpercent.avg) mem_used, sum(memory.criticalminutes) crit_min, sum(memory.swapinmb) swapin_mb,
  max(memory.swapusedmb.max) swap_max, approx_percentile(cpu.p95, 0.5) cpu_p95, avg(cpu.avg) cpu_avg,
  max_by(storage.freegb, ts) free_gb, max_by(storage.totalgb, ts) total_gb, max_by(storage.daysuntilfull, ts) days_full,
  max_by(storage.growthgbperday, ts) growth, max_by(power.batteryhealth, ts) battery, max_by(power.cycles, ts) cycles,
  sum(power.hotminutes) hot_min, sum(power.onbatteryminutes) battery_min,
  sum(reduce(crashes, 0, (a, c) -> a + c.count, a -> a)) crashes,
  approx_percentile(lat, 0.5) lat, avg(loss) loss, approx_percentile(down, 0.5) down, avg(rssi) rssi,
  count_if(link = 'hotspot') * 100.0 / count(*) hotspot_pct, count_if(vpn IS NOT NULL) * 100.0 / count(*) vpn_pct,
  max_by(link, ts) link_now, max_by(vpn, ts) vpn_now, max_by(rssi, ts) rssi_now, max_by(lat, ts) lat_now,
  count_if(rssi < -70) * 100.0 / greatest(count(rssi), 1) weak_pct, sum(dnsfail) dnsfail, approx_percentile(lan, 0.5) lan,
  sum(memory.warningminutes) warn_min, max_by(storage.scan.fulldiskaccess, IF(storage.scan IS NULL, NULL, ts)) fda,
  avg(rate) start_rate, approx_percentile(rate, 0.95) start_p95, count_if(rate >= 30) * 100.0 / count(*) storm_pct,
  avg(starts.kernelavg) kernel, avg(IF(rate >= 30, score)) storm_score, avg(IF(rate < 30, score)) calm_score
FROM s GROUP BY 1, 2""",
        # Per Mac, this period: what started its processes, as an estimated rate (share of the caught
        # starts times the report's rate), over the reports it was seen in.
        "starters": base(days) + """
SELECT serial, x.name, avg(x.share * rate) rate, count(*) reports FROM s CROSS JOIN UNNEST(s.starts.top) AS t(x)
GROUP BY 1, 2 HAVING avg(x.share * rate) >= 1""",
        # Per Mac, this period: the app that kept the processor busiest and the one that held the
        # most memory (seen in 10 reports or more), each app's newest version, and crashes by app.
        "hogs": base(days) + """
, a AS (SELECT s.serial, x.name, avg(x.cpuavg) cpu, approx_percentile(x.memorymaxmb, 0.5) mem
          FROM s CROSS JOIN UNNEST(s.apps) AS t(x) GROUP BY 1, 2 HAVING count(*) >= 10)
SELECT serial, max_by(name, cpu) cpu_app, max(cpu) cpu, max_by(name, mem) mem_app, max(mem) mem FROM a GROUP BY 1""",
        "appver": base(days) + """
, v AS (SELECT s.serial, x.name, max_by(x.version, s.ts) version
          FROM s CROSS JOIN UNNEST(s.apps) AS t(x) WHERE x.version IS NOT NULL GROUP BY 1, 2)
SELECT serial, array_join(array_agg(name || '=' || version), '|') apps FROM v GROUP BY 1""",
        "crashapps": base(days) + """
SELECT serial, c.name, sum(c.count) n FROM s CROSS JOIN UNNEST(s.crashes) AS t(c) GROUP BY 1, 2""",
    }


def q_heat(days, by):
    return {"heat": base(days) + f"""
SELECT {by} grp, date_format(at_timezone(ts, '{TZ}'), '%Y-%m-%d %H') h, count(DISTINCT serial) macs,
  avg(score) score, {PARTS}, approx_percentile(lat, 0.5) lat, avg(loss) loss, approx_percentile(down, 0.5) down,
  avg(memory.usedpercent.avg) mem, approx_percentile(cpu.p95, 0.5) cpu
FROM s GROUP BY 1, 2"""}


def q_heat_people(days, top=25):
    """The heat map by person: the people who were slow longest, hour by hour. Worst first."""
    return {"heat": base(days) + f"""
, w AS (SELECT serial, count_if(score < 70) slow, avg(score) avg FROM s GROUP BY serial HAVING count(*) >= 5
        ORDER BY slow DESC, avg ASC LIMIT {top})
SELECT s.serial grp, max(s.person) person, max(w.slow) slow, date_format(at_timezone(s.ts, '{TZ}'), '%Y-%m-%d %H') h, 1 macs,
  avg(s.score) score, {PARTS}, approx_percentile(s.lat, 0.5) lat, avg(s.loss) loss, approx_percentile(s.down, 0.5) down,
  avg(s.memory.usedpercent.avg) mem, approx_percentile(s.cpu.p95, 0.5) cpu
FROM s JOIN w ON w.serial = s.serial GROUP BY 1, 4"""}


def q_network(days, by):
    fmt = "%Y-%m-%d %H" if days <= 14 else "%Y-%m-%d"
    return {"paths": base(days) + f"""
SELECT {by} grp, coalesce(n.vpn, 'Direct') path, n.link link, count(*) minutes, count(DISTINCT serial) macs,
  approx_percentile(n.internetms, 0.5) lat, approx_percentile(n.internetms, 0.95) lat95,
  approx_percentile(n.routerms, 0.5) lan, avg(n.internetloss) loss, approx_percentile(n.downmbps, 0.5) down,
  approx_percentile(n.upmbps, 0.5) up, approx_percentile(n.dnsms, 0.5) dns, count_if(n.dnsfailed) dnsfail,
  approx_percentile(n.rssi, 0.5) rssi, count_if(n.rssi < -70) * 100.0 / count(*) weak_pct,
  approx_percentile(n.band, 0.5) band, avg(n.resentpercent) resent
FROM b CROSS JOIN UNNEST(b.network) AS t(n) GROUP BY 1, 2, 3""",
        # Speed and name lookups over time, by office: hourly, or daily past two weeks.
        "speed": base(days) + f"""
SELECT date_format(at_timezone(ts, '{TZ}'), '{fmt}') t, {by} grp, count(DISTINCT serial) macs,
  approx_percentile(n.downmbps, 0.5) down, approx_percentile(n.upmbps, 0.5) up, max(n.downmbps) downmax, max(n.upmbps) upmax,
  approx_percentile(n.dnsms, 0.5) dns, approx_percentile(n.dnsms, 0.95) dns95, count_if(n.dnsfailed) dnsfail, count(*) samples
FROM b CROSS JOIN UNNEST(b.network) AS t(n) GROUP BY 1, 2""",
        # Data each app moved over the internet, per hour or day.
        "traffic": base(days) + f"""
, a AS (SELECT date_format(at_timezone(ts, '{TZ}'), '{fmt}') t, x.name, coalesce(x.netdownmb, 0) d, coalesce(x.netupmb, 0) u
        FROM b CROSS JOIN UNNEST(b.apps) AS t(x))
SELECT t, name, sum(d) down, sum(u) up FROM a GROUP BY 1, 2 HAVING sum(d) + sum(u) > 0""",
        # Office DNS: median and slow lookups, failures, and the Macs with the most failures.
        "dnsmacs": base(days) + f"""
SELECT serial, max(person) person, max({by}) grp, approx_percentile(n.dnsms, 0.5) dns, approx_percentile(n.dnsms, 0.95) dns95,
  count_if(n.dnsfailed) dnsfail, count(*) samples
FROM b CROSS JOIN UNNEST(b.network) AS t(n) GROUP BY 1 HAVING count_if(n.dnsfailed) > 0 OR approx_percentile(n.dnsms, 0.95) > 150
ORDER BY count_if(n.dnsfailed) DESC LIMIT 50"""}


def q_apps(days):
    b = base(days)
    return {
        # Per app: what it used itself (CPU, memory, graphics, disk reads, data moved), and how the
        # Mac fared while it was busy (swap, processor, the score and its parts), against "fleet".
        # Per hour figures: a report is 2 minutes, so the average per report times 30.
        "apps": b + f"""
, a AS (SELECT s.*, x.name, x.version, x.cpuavg, x.cpumax, x.memorymaxmb, x.pageinmb, x.gpuavg,
               coalesce(x.netdownmb, 0) + coalesce(x.netupmb, 0) netmb
          FROM s CROSS JOIN UNNEST(s.apps) AS t(x))
SELECT name, count(DISTINCT serial) macs, count(*) reports, approx_percentile(cpuavg, 0.5) cpu, max(cpumax) cpumax,
  approx_percentile(memorymaxmb, 0.5) mem, max(memorymaxmb) memmax, sum(pageinmb) / count(DISTINCT serial) pagein,
  avg(pageinmb) * 30 pagein_h, avg(netmb) * 30 net_h, max(netmb) * 30 netmax_h,
  avg(gpuavg) gpu, count(DISTINCT version) versions, max_by(version, ts) latest, avg(score) score,
  avg(memory.swapinmb) * 30 swap_h, avg(cpu.p95) maccpu, avg(memory.usedpercent.avg) macmem, {PARTS}
FROM a GROUP BY 1 ORDER BY count(*) * approx_percentile(cpuavg, 0.5) DESC LIMIT 60""",
        # Per person per day: on the days someone used the app, how long it was busy and what
        # share of their time in use that was.
        "appdays": b + """
, d AS (SELECT serial, date_format(at_timezone(ts, '""" + TZ + """'), '%Y-%m-%d') d, count(*) n FROM s GROUP BY 1, 2)
, ad AS (SELECT x.name, s.serial, date_format(at_timezone(s.ts, '""" + TZ + """'), '%Y-%m-%d') d, count(*) n
           FROM s CROSS JOIN UNNEST(s.apps) AS t(x) GROUP BY 1, 2, 3)
SELECT ad.name, count(*) macdays, sum(ad.n) reports, sum(d.n) inuse
FROM ad JOIN d ON d.serial = ad.serial AND d.d = ad.d GROUP BY 1""",
        "fleet": b + f"""
SELECT count(*) reports, avg(score) score, avg(memory.swapinmb) * 30 swap_h, avg(cpu.p95) maccpu,
  avg(memory.usedpercent.avg) macmem, {PARTS} FROM s""",
        "versions": b + """
, a AS (SELECT s.serial, s.ts, s.score, x.name, coalesce(x.version, '') version, x.cpuavg, x.memorymaxmb, x.gpuavg
          FROM s CROSS JOIN UNNEST(s.apps) AS t(x))
SELECT name, version, count(DISTINCT serial) macs, count(*) reports, approx_percentile(cpuavg, 0.5) cpu,
  approx_percentile(memorymaxmb, 0.5) mem, avg(gpuavg) gpu, avg(score) score, to_iso8601(max(ts)) last
FROM a GROUP BY 1, 2 ORDER BY count(*) DESC LIMIT 400""",
        # Short-lived processes across the estate: who starts them, on how many Macs, and what a Mac
        # is like while it happens. rate = new processes a second in that report.
        "starters": b + """
, x AS (SELECT s.serial, s.ts, s.score, s.rate, s.starts.kernelavg kernel, s.cpu.p95 p95, t.x.name, t.x.share * s.rate est
          FROM s CROSS JOIN UNNEST(s.starts.top) AS t(x))
SELECT name, count(DISTINCT serial) macs, count(*) reports, avg(est) rate, max(est) peak, avg(kernel) kernel,
  avg(p95) maccpu, avg(score) score, count_if(est >= 10) storm_reports
FROM x GROUP BY 1 HAVING avg(est) >= 0.5 ORDER BY count(DISTINCT serial) * avg(est) DESC LIMIT 40""",
        # Every report by how many processes a second started: does the score fall as the rate climbs?
        "startbands": b + """
SELECT CASE WHEN rate < 3 THEN 0 WHEN rate < 10 THEN 1 WHEN rate < 30 THEN 2 WHEN rate < 100 THEN 3 ELSE 4 END band,
  count(*) reports, count(DISTINCT serial) macs, avg(score) score, avg(starts.kernelavg) kernel, avg(cpu.p95) maccpu
FROM s WHERE starts IS NOT NULL GROUP BY 1""",
        "crashes": b + f"""
SELECT c.name, coalesce(c.version, '') version, count(DISTINCT serial) macs, sum(c.count) n,
  to_iso8601(max(ts)) last, array_join(array_agg(DISTINCT date_format(at_timezone(ts, '{TZ}'), '%Y-%m-%d')), ',') days
FROM s CROSS JOIN UNNEST(s.crashes) AS t(c) GROUP BY 1, 2 ORDER BY n DESC LIMIT 40""",
    }


# Per report: battery used per hour on battery (percentage points), when the Mac ran on battery for a while.
DRAIN = ("IF(power.onbatteryminutes >= 1 AND power.batterystart IS NOT NULL AND power.batteryend IS NOT NULL,"
         " (power.batterystart - power.batteryend) * 60.0 / power.onbatteryminutes)")
FLEETCOLS = f"""count(DISTINCT serial) macs, count(*) reports, avg(score) score, {PARTS},
  avg(cpu.avg) cpu, avg(memory.usedpercent.avg) mem, avg(power.watts.avg) watts, avg({DRAIN}) drain,
  sum(reduce(crashes, 0, (a, c) -> a + c.count, a -> a)) crashes, approx_percentile(power.batteryhealth, 0.5) health"""


def q_dims(days):
    """The fleet cut by hardware and macOS: where do recurring problems cluster?"""
    b = base(days)
    return {
        "models": b + f"""
SELECT concat(device.chip, ' · ', CAST(CAST(device.memorygb AS integer) AS varchar), ' GB') value, {FLEETCOLS}
FROM s GROUP BY 1 ORDER BY 2 DESC""",
        "macos": b + f"""
SELECT device.macos value, {FLEETCOLS} FROM s GROUP BY 1 ORDER BY 2 DESC""",
        "agents": b + f"""
, a AS (SELECT s.*, x.name app, coalesce(x.version, '') version FROM s CROSS JOIN UNNEST(s.apps) AS t(x))
SELECT app, version value, {FLEETCOLS} FROM a GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 400""",
    }


def q_impact(app, days):
    """One app (a security agent, say) by version and hour: what did a new version do to the Macs running it?"""
    b = base(days)
    return {
        "hours": b + f"""
, a AS (SELECT s.*, coalesce(x.version, '') version, x.cpuavg appcpu, x.memorymaxmb appmem, x.gpuavg appgpu,
               x.pageinmb apppagein, coalesce(x.netdownmb, 0) + coalesce(x.netupmb, 0) appnet
          FROM s CROSS JOIN UNNEST(s.apps) AS t(x) WHERE x.name = '{app}')
SELECT version, date_format(at_timezone(ts, '{TZ}'), '%Y-%m-%d %H') h, {FLEETCOLS},
  avg(appcpu) appcpu, approx_percentile(appmem, 0.5) appmem, avg(coalesce(appgpu, 0)) appgpu,
  avg(coalesce(apppagein, 0)) * 30 apppagein_h, avg(appnet) * 30 appnet_h, avg(gpu.avg) gpu,
  avg(memory.swapinmb) * 30 swap_h, approx_percentile(lat, 0.5) lat, avg(rate) starts
FROM a GROUP BY 1, 2""",
        "first": b + f"""
, a AS (SELECT s.serial, s.ts, coalesce(x.version, '') version FROM s CROSS JOIN UNNEST(s.apps) AS t(x) WHERE x.name = '{app}')
SELECT version, to_iso8601(min(ts)) first_seen, count(DISTINCT serial) macs FROM a GROUP BY 1""",
    }


DAY = f"date_format(at_timezone(ts, '{TZ}'), '%Y-%m-%d')"


def q_device(serial, days):
    b = base(days, serial=serial)
    b14 = base(max(days, 14), serial=serial)
    step = 3600 if days > 2 else 600
    return {
        "info": b + """
SELECT max_by(person, ts) person, max_by(department, ts) department, max_by(office, ts) office,
  max_by(json_format(CAST(device AS JSON)), ts) device, to_iso8601(max(ts)) last_seen, to_iso8601(min(ts)) first_seen,
  max_by(json_format(CAST(storage AS JSON)), ts) storage,
  max_by(json_format(CAST(storage.scan AS JSON)), ts) FILTER (WHERE storage.scan IS NOT NULL) scan,
  max_by(power.batteryhealth, ts) battery, max_by(power.cycles, ts) cycles, avg(score) score, """ + PARTS + """
FROM s""",
        # Every folder scan in the period (one every few hours), for each folder's size over time.
        "scans": b + """
SELECT to_iso8601(ts) t, json_format(CAST(storage.scan.folders AS JSON)) folders,
  json_format(CAST(transform_values(storage.scan.recoverable, (k, v) -> v.gb) AS JSON)) recoverable
FROM s WHERE storage.scan IS NOT NULL ORDER BY ts""",
        "timeline": b + f"""
SELECT to_iso8601(from_unixtime(floor(to_unixtime(ts) / {step}) * {step})) t, count(*) reports, sum(aw) awake,
  avg(score) score, {PARTS}, avg(cpu.avg) cpu, max(cpu.max) cpumax, avg(memory.usedpercent.avg) mem,
  sum(memory.swapinmb) swapin, avg(gpu.avg) gpu, avg(power.watts.avg) watts, min(power.batteryend) battery,
  approx_percentile(lat, 0.5) lat, avg(lan) lan, avg(loss) loss, avg(down) down, avg(rssi) rssi,
  max_by(link, ts) link, max_by(vpn, ts) vpn, max_by(storage.freegb, ts) free_gb,
  avg(rate) starts, avg(starts.kernelavg) kernel
FROM s GROUP BY 1 ORDER BY 1""",
        "starters": b + """
SELECT x.name, avg(x.share * rate) rate, max(x.share * rate) peak, count(*) reports
FROM s CROSS JOIN UNNEST(s.starts.top) AS t(x) GROUP BY 1 ORDER BY rate * reports DESC LIMIT 10""",
        "apps": b + """
SELECT x.name, max_by(x.version, ts) version, count(*) reports, avg(x.cpuavg) cpu, max(x.cpumax) cpumax,
  max(x.memorymaxmb) mem, sum(x.pageinmb) pagein, avg(x.gpuavg) gpu, avg(score) score
FROM s CROSS JOIN UNNEST(s.apps) AS t(x) GROUP BY 1 ORDER BY count(*) * avg(x.cpuavg) DESC LIMIT 25""",
        "crashes": b + """
SELECT c.name, coalesce(c.version, '') version, sum(c.count) n, to_iso8601(max(ts)) last
FROM s CROSS JOIN UNNEST(s.crashes) AS t(c) GROUP BY 1, 2 ORDER BY n DESC""",
        # Versions this Mac ran in the period, with when each was first and last seen: what changed.
        "changes": b + """
SELECT 'app' kind, x.name name, coalesce(x.version, '') version, to_iso8601(min(ts)) first, to_iso8601(max(ts)) last
FROM s CROSS JOIN UNNEST(s.apps) AS t(x) WHERE x.version IS NOT NULL GROUP BY 1, 2, 3
UNION ALL SELECT 'os', 'macOS', device.macos, to_iso8601(min(ts)), to_iso8601(max(ts)) FROM s GROUP BY 1, 2, 3
UNION ALL SELECT 'app', 'System Sentinel', device.app, to_iso8601(min(ts)), to_iso8601(max(ts)) FROM s GROUP BY 1, 2, 3""",
        "away": b + """
SELECT away.since since, away.reason reason, to_iso8601(ts) back FROM s WHERE away IS NOT NULL ORDER BY ts DESC LIMIT 200""",
        # Slowdown check: the last 14 days (or the period, if longer) day by day, for the Mac, for
        # each app and for each process starter, so the console can find when it got slow and
        # what changed then.
        "days": b14 + f"""
SELECT {DAY} d, count(*) reports, sum(aw) awake, avg(score) score, {PARTS}, avg(cpu.avg) cpu, avg(gpu.avg) gpu,
  avg(memory.usedpercent.avg) mem, sum(memory.swapinmb) swapin, sum(memory.warningminutes) + sum(memory.criticalminutes) pressure_min,
  avg(memory.compressedmb) compressed, avg(starts.kernelavg) kernel, avg(rate) starts, sum(power.hotminutes) hot_min,
  max(power.chipmaxc) chip_c, count_if(power.lowpowermode) * 100.0 / count(*) lowpower_pct, min(storage.freegb) free_gb,
  max(storage.totalgb) total_gb, max(device.uptimehours) uptime, max_by(device.macos, ts) macos,
  approx_percentile(lat, 0.5) lat, max_by(vpn, ts) vpn, avg(power.watts.avg) watts
FROM s GROUP BY 1 ORDER BY 1""",
        "appdays": b14 + f"""
SELECT {DAY} d, x.name, max_by(x.version, ts) version, min_by(x.version, ts) version0, count(*) n,
  sum(x.cpuavg) cpu_sum, approx_percentile(x.memorymaxmb, 0.5) mem, max(x.memorymaxmb) mem_max,
  sum(coalesce(x.pageinmb, 0)) pagein, avg(coalesce(x.processes, 0)) procs,
  sum(coalesce(x.netdownmb, 0) + coalesce(x.netupmb, 0)) net, to_iso8601(min(ts)) first
FROM s CROSS JOIN UNNEST(s.apps) AS t(x) GROUP BY 1, 2""",
        "starterdays": b14 + f"""
SELECT {DAY} d, x.name, sum(x.share * rate) rate_sum, count(*) n
FROM s CROSS JOIN UNNEST(s.starts.top) AS t(x) GROUP BY 1, 2 HAVING sum(x.share * rate) > 0""",
    }


# Known security tooling, matched on the app or process name: endpoint protection and antivirus,
# data loss prevention, secure web gateways and VPNs, and management and compliance agents.
# Kept in step with SECURITY in console/app.js, which names the product and its kind.
SECURITY_RE = ("crowdstrike|falcon|sentinel ?one|sentineld|defender|wdav|sophos|trend ?micro|carbon ?black|cbagent|cortex xdr"
               "|palo alto|traps|jamf ?protect|malwarebytes|bitdefender|symantec|norton|mcafee|trellix|cylance|kaspersky|webroot"
               "|\\beset\\b|fortidlp|forticlient|fortinet|forcepoint|digital ?guardian|code42|incydr|proofpoint|observeit|teramind"
               "|nightfall|varonis|zscaler|netskope|umbrella|anyconnect|cisco secure|globalprotect|pangps|cloudflare warp|menlo"
               "|tanium|qualys|rapid7|ir_agent|tenable|nessus|wazuh|osquery|elastic (agent|endpoint)|splunk|absolute|beyondtrust"
               "|cyberark|nexthink|santa|little snitch|lulu")

# The company's own additions, made on the Security page: {"custom": [{"match", "name", "kind"}]}.
# "match" is part of the program's name as the Macs report it, compared without case.
TOOLS_KEY = "config/security-tools.json"
KINDS = ("edr", "dlp", "net", "mgmt")
MATCH_OK = re.compile(r"[A-Za-z0-9 ._+()&-]{2,60}")
s3 = boto3.client("s3")


def custom_tools():
    try:
        body = s3.get_object(Bucket=os.environ["BUCKET"], Key=TOOLS_KEY)["Body"].read()
        return [t for t in json.loads(body).get("custom", []) if MATCH_OK.fullmatch(t.get("match", ""))]
    except s3.exceptions.NoSuchKey:
        return []


def sec_filter(custom):
    """The SQL test for a security tool: the built-in list plus the company's own names, taken literally."""
    extra = "".join("|" + re.sub(r"([.+()&-])", r"\\\1", t["match"].lower()) for t in custom)
    return f"regexp_like(lower(x.name), '{SECURITY_RE}{extra}')"


def save_tools(event):
    """POST security-tools: replace the company's list. The custom header keeps other sites from posting it."""
    if (event.get("headers") or {}).get("x-sentinel") != "1":
        return reply(403, {"error": "missing x-sentinel header"})
    try:
        raw = event.get("body") or ""
        if event.get("isBase64Encoded"):
            raw = base64.b64decode(raw).decode()
        items = json.loads(raw).get("custom", [])
    except (ValueError, AttributeError):
        return reply(400, {"error": "body must be JSON {custom: [...]}"})
    out = []
    for t in items[:200] if isinstance(items, list) else []:
        m, n, k = str(t.get("match", "")).strip(), str(t.get("name", "")).strip()[:60], t.get("kind")
        if not MATCH_OK.fullmatch(m):
            return reply(400, {"error": f"'{m[:60]}': use 2-60 letters, digits, spaces or . _ + ( ) & -"})
        if k not in KINDS:
            return reply(400, {"error": f"kind must be one of {', '.join(KINDS)}"})
        out.append({"match": m, "name": n or m, "kind": k})
    s3.put_object(Bucket=os.environ["BUCKET"], Key=TOOLS_KEY, ContentType="application/json",
                  Body=json.dumps({"custom": out}, indent=1).encode())
    return reply(200, {"custom": out})


def q_security(days, custom=()):
    """Security tooling across the estate: what each tool costs the Macs running it, per Mac, and by hour."""
    b = base(days)
    SEC = sec_filter(custom)
    a = f"""
, a AS (SELECT s.serial, s.ts, s.score, s.cpu.p95 maccpu, s.memory.swapinmb swapin, x.name, coalesce(x.version, '') version,
               x.cpuavg, x.cpumax, x.memorymaxmb, x.pageinmb, coalesce(x.netdownmb, 0) + coalesce(x.netupmb, 0) netmb
          FROM s CROSS JOIN UNNEST(s.apps) AS t(x) WHERE {SEC})"""
    return {
        "tools": b + a + """
SELECT name, count(DISTINCT serial) macs, count(*) reports, count(DISTINCT version) versions, max_by(version, ts) latest,
  avg(cpuavg) cpu, approx_percentile(cpuavg, 0.95) cpu95, max(cpumax) cpumax, approx_percentile(memorymaxmb, 0.5) mem,
  avg(pageinmb) * 30 pagein_h, avg(netmb) * 30 net_h, avg(score) score, avg(maccpu) maccpu
FROM a GROUP BY 1 ORDER BY count(DISTINCT serial) * avg(cpuavg) DESC""",
        "macs": b + a + """
SELECT serial, name, max_by(version, ts) version, avg(cpuavg) cpu, max(cpumax) cpumax, approx_percentile(memorymaxmb, 0.5) mem,
  count(*) reports, avg(score) score FROM a GROUP BY 1, 2""",
        "hours": b + a + f"""
SELECT hour(at_timezone(ts, '{TZ}')) h, name, avg(cpuavg) cpu, count(DISTINCT serial) macs FROM a GROUP BY 1, 2""",
        "versions": b + a + """
SELECT name, version, count(DISTINCT serial) macs, avg(cpuavg) cpu, approx_percentile(memorymaxmb, 0.5) mem, avg(score) score,
  to_iso8601(min(ts)) first FROM a GROUP BY 1, 2""",
    }


def q_power(days):
    """Energy the fleet used while in use: watts times minutes awake, by day (by hour for a day,
    by week past 90 days), by Mac generation and by office, and the Macs that used the most.
    Lean on purpose (no network unnest): it reads up to a year of reports."""
    bucket = ("date_format(at_timezone(ts, '{0}'), '%Y-%m-%d %H')" if days <= 2 else
              "date_format(date_trunc('week', at_timezone(ts, '{0}')), '%Y-%m-%d')" if days > 90 else
              "date_format(at_timezone(ts, '{0}'), '%Y-%m-%d')").format(TZ)
    r = f"""
WITH dir AS (SELECT serial, max(office) office, max(department) department, max(person) person FROM directory GROUP BY serial),
r AS (
  SELECT r.serial, r.ts, r.awakeminutes aw, r.power.watts.avg w, r.power.onbatteryminutes bat,
    IF(regexp_like(r.device.chip, 'Intel'), 'Intel', coalesce(regexp_extract(r.device.chip, 'M[0-9]+'), 'Other')) gen,
    coalesce(nullif(d.office, ''), 'Unassigned') office, coalesce(nullif(d.department, ''), 'Unassigned') department,
    coalesce(nullif(d.person, ''), r.serial) person
  FROM {reports_src(days)} r LEFT JOIN dir d ON d.serial = r.serial
  WHERE r.power.watts.avg IS NOT NULL)"""
    return {
        "series": r + f"""
SELECT {bucket} t, count(DISTINCT serial) macs, sum(w * aw) / 60 wh, avg(w) watts, sum(aw) aw, sum(bat) bat
FROM r GROUP BY 1 ORDER BY 1""",
        "gens": r + f"""
SELECT {bucket} t, gen, count(DISTINCT serial) macs, sum(w * aw) / 60 wh, avg(w) watts FROM r GROUP BY 1, 2""",
        "groups": r + """
SELECT office, department, gen, count(DISTINCT serial) macs, sum(w * aw) / 60 wh, avg(w) watts, sum(aw) aw FROM r GROUP BY 1, 2, 3""",
        "macs": r + """
SELECT serial, max(person) person, max(office) office, max(gen) gen, sum(w * aw) / 60 wh, avg(w) watts, sum(aw) aw,
  count(DISTINCT date(ts)) days FROM r GROUP BY 1 ORDER BY 5 DESC""",
    }


def months_bucket(months):
    """For a look back over months: the SQL for each period (day up to a month, week up to 6, then month),
    the dt partitions to read and the start time."""
    now = datetime.now(timezone.utc)
    since = now - timedelta(days=int(months * 30.5))
    since = since.replace(hour=0, minute=0, second=0, microsecond=0)
    d0, d1 = (since - timedelta(days=1)).date(), (now + timedelta(days=1)).date()
    t = ("date_format(at_timezone(ts, '{0}'), '%Y-%m-%d')" if months <= 1 else
         "date_format(date_trunc('week', at_timezone(ts, '{0}')), '%Y-%m-%d')" if months <= 6 else
         "date_format(date_trunc('month', at_timezone(ts, '{0}')), '%Y-%m')").format(TZ)
    return t, d0, d1, since


def q_trends(months, custom=()):
    """Versions over up to 24 months: Macs on each macOS version, and on each version of each security tool."""
    t, d0, d1, since = months_bucket(months)
    src = reports_src(since_d0=(since, d0, d1))
    return {
        "os": f"""
SELECT {t} t, device.macos macos, count(DISTINCT serial) macs FROM {src} GROUP BY 1, 2""",
        "sec": f"""
SELECT {t} t, x.name name, coalesce(x.version, '') version, count(DISTINCT serial) macs
FROM {src} CROSS JOIN UNNEST(apps) AS a(x) WHERE {sec_filter(custom)} GROUP BY 1, 2, 3""",
    }


def q_hardware(days, months):
    """Mac types: how each model, chip and memory performs over the period, and the fleet's make-up
    over up to 24 months (Macs seen each day, week or month, by model, chip and memory)."""
    step = "date_format(at_timezone(ts, '{0}'), '%Y-%m-%d %H')" if days <= 2 else "date_format(at_timezone(ts, '{0}'), '%Y-%m-%d')"
    mix, d0, d1, since = months_bucket(months)
    return {
        "perf": base(days) + f"""
SELECT {step.format(TZ)} t, device.model model, device.chip chip, device.memorygb memgb, count(DISTINCT serial) macs, count(*) reports,
  avg(score) score, {PARTS}, avg(cpu.avg) cpu, avg(memory.usedpercent.avg) mem, avg(memory.swapinmb) * 30 swap_h,
  avg(power.watts.avg) watts, avg(gpu.avg) gpu, avg(rate) starts
FROM s GROUP BY 1, 2, 3, 4""",
        "mix": f"""
SELECT {mix} t, device.model model, device.chip chip, device.memorygb memgb, count(DISTINCT serial) macs
FROM {reports_src(since_d0=(since, d0, d1))}
GROUP BY 1, 2, 3, 4""",
    }


def q_joiners():
    """For the order forecast: the day each Mac first reported, over up to 24 months, with its person.
    The console counts new people per month (a person's first Mac, not a replacement) to forecast joiners.
    Reads only serial and dt, so it costs little even at 20,000 Macs."""
    now = datetime.now(timezone.utc)
    d0, d1 = (now - timedelta(days=731)).date(), (now + timedelta(days=1)).date()
    cut = compacted_through()
    fresh0 = max(d0, cut + timedelta(days=1)) if cut else d0
    parts = []
    if cut and cut >= d0:
        parts.append(f"SELECT serial, min(dt) dt FROM reports_pq WHERE dt BETWEEN '{d0}' AND '{min(cut, d1)}' GROUP BY 1")
    parts.append(f"SELECT serial, min(dt) dt FROM reports WHERE dt BETWEEN '{fresh0}' AND '{d1}' GROUP BY 1")
    return {"first": f"""
WITH f AS (SELECT serial, min(dt) dt FROM ({" UNION ALL ".join(parts)}) GROUP BY 1),
dir AS (SELECT serial, max(person) person FROM directory GROUP BY serial)
SELECT f.serial, coalesce(nullif(d.person, ''), f.serial) person, f.dt first FROM f LEFT JOIN dir d ON d.serial = f.serial"""}


def q_urgent(minutes):
    """What needs attention now: each Mac and each office over the last `minutes`, the crashes in
    that time, and each Mac's usual score over the 7 days before, to tell a bad hour from a bad Mac."""
    now = base(1, minutes=minutes)
    return {
        "macs": now + f"""
SELECT serial, max_by(person, ts) person, max_by(office, ts) office, max_by(department, ts) department,
  max_by(device.chip, ts) chip, max_by(device.memorygb, ts) memgb, to_iso8601(max(ts)) last_seen, count(*) reports,
  avg(score) score, min(score) worst, count_if(score < 70) * 100.0 / count(*) slow_pct, {PARTS},
  sum(memory.criticalminutes) crit_min, sum(memory.swapinmb) swapin_mb, max(cpu.p95) cpu_p95, sum(power.hotminutes) hot_min,
  max_by(storage.freegb, ts) free_gb, max_by(storage.totalgb, ts) total_gb, max_by(power.batteryend, ts) battery_pct,
  avg(rate) start_rate, max(rate) start_peak, max_by(starts.top[1].name, rate) starter,
  approx_percentile(lat, 0.5) lat, avg(loss) loss, sum(dnsfail) dnsfail, avg(rssi) rssi, max_by(vpn, ts) vpn, max_by(link, ts) link,
  sum(reduce(crashes, 0, (a, c) -> a + c.count, a -> a)) crashes
FROM s GROUP BY 1""",
        "crashes": now + """
SELECT c.name, coalesce(c.version, '') version, count(DISTINCT serial) macs, sum(c.count) n, to_iso8601(max(ts)) last
FROM s CROSS JOIN UNNEST(s.crashes) AS t(c) GROUP BY 1, 2 ORDER BY n DESC LIMIT 20""",
        "usual": base(max(7, -(-minutes // 1440) * 2)) + """
SELECT serial, avg(score) score, count_if(score < 70) * 100.0 / count(*) slow_pct, avg(lat) lat, avg(rate) start_rate
FROM s GROUP BY 1""",
    }


def run(sql):
    qid = athena.start_query_execution(
        QueryString=sql, QueryExecutionContext={"Database": DATABASE}, WorkGroup=WORKGROUP,
        ResultReuseConfiguration={"ResultReuseByAgeConfiguration": {"Enabled": True, "MaxAgeInMinutes": 10}},
    )["QueryExecutionId"]
    delay = 0.2
    while True:
        st = athena.get_query_execution(QueryExecutionId=qid)["QueryExecution"]["Status"]
        if st["State"] == "SUCCEEDED":
            break
        if st["State"] in ("FAILED", "CANCELLED"):
            raise RuntimeError(st.get("StateChangeReason", st["State"]))
        time.sleep(delay)
        delay = min(delay * 1.5, 1.0)
    rows, cols, token = [], None, None
    while True:
        kw = {"QueryExecutionId": qid, "MaxResults": 1000}
        if token:
            kw["NextToken"] = token
        r = athena.get_query_results(**kw)
        for row in r["ResultSet"]["Rows"]:
            vals = [c.get("VarCharValue") for c in row["Data"]]
            if cols is None:
                cols = vals
                continue
            rows.append(dict(zip(cols, vals)))
        token = r.get("NextToken")
        if not token:
            return rows


def reply(code, body):
    return {"statusCode": code, "headers": {"content-type": "application/json", "cache-control": "no-store"},
            "body": json.dumps(body, separators=(",", ":"))}


_secret = None
COOKIE = "__Host-sentinel"


def signed_in(event):
    """The auth Lambda's cookie: base64url(JSON {e, x}) + "." + HMAC-SHA256 with the shared secret."""
    global _secret
    if _secret is None:
        _secret = boto3.client("secretsmanager").get_secret_value(SecretId=os.environ["SECRET_ARN"])["SecretString"].encode()
    for c in event.get("cookies") or []:
        if not c.startswith(COOKIE + "="):
            continue
        body, _, sig = c[len(COOKIE) + 1:].partition(".")
        want = base64.urlsafe_b64encode(hmac.new(_secret, body.encode(), hashlib.sha256).digest()).rstrip(b"=").decode()
        if not sig or not hmac.compare_digest(sig, want):
            return None
        s = json.loads(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4)))
        return s["e"] if s.get("x", 0) > time.time() else None
    return None


# ---- Saved answers: whole responses in S3 (cache/, kept a day), and in this Lambda's memory ----
CACHE_TTL = 600
_mem = {}


def cache_get(key, ttl):
    hit = _mem.get(key)
    if hit and time.time() - hit[0] < ttl:
        return hit[1]
    try:
        o = s3.get_object(Bucket=BUCKET, Key=key)
        if time.time() - o["LastModified"].timestamp() >= ttl:
            return None
        out = json.loads(gzip.decompress(o["Body"].read()))
        _mem[key] = (o["LastModified"].timestamp(), out)
        return out
    except Exception:  # noqa: BLE001 - not saved yet (or unreadable): ask Athena
        return None


def cache_put(key, out):
    if len(_mem) > 200:
        _mem.clear()
    _mem[key] = (time.time(), out)
    try:
        s3.put_object(Bucket=BUCKET, Key=key, Body=gzip.compress(json.dumps(out).encode()),
                      ContentType="application/json", ContentEncoding="gzip")
    except Exception as e:  # noqa: BLE001 - the answer still goes back
        print(json.dumps({"cache_put": str(e)[:200]}))


def handler(event, context):
    if not signed_in(event):
        return reply(401, {"error": "signed out"})
    path = event.get("rawPath", "").rstrip("/").rsplit("/", 1)[-1]
    method = event.get("requestContext", {}).get("http", {}).get("method", "GET")
    if path == "security-tools":
        return save_tools(event) if method == "POST" else reply(200, {"custom": custom_tools()})
    if method != "GET":
        return reply(405, {"error": "GET only"})
    q = event.get("queryStringParameters") or {}
    try:
        days = min(90, max(1, int(q.get("days", "7"))))
    except ValueError:
        return reply(400, {"error": "days must be a number"})
    by = q.get("by", "office")
    if by not in ("office", "department", "person"):
        return reply(400, {"error": "by must be office, department or person"})
    if by == "person" and path != "heat":
        by = "office"
    if path == "fleet":
        queries = q_fleet(days)
    elif path == "heat":
        queries = q_heat_people(days) if by == "person" else q_heat(days, by)
    elif path == "network":
        queries = q_network(days, by)
    elif path == "apps":
        queries = q_apps(days)
    elif path == "dims":
        queries = q_dims(days)
    elif path == "impact":
        app = q.get("app", "")
        if not re.fullmatch(r"[A-Za-z0-9 ._+()&-]{1,80}", app):
            return reply(400, {"error": "app must be 1-80 letters, digits, spaces or . _ + ( ) & -"})
        queries = q_impact(app, days)
    elif path == "power":
        try:
            pdays = min(366, max(1, int(q.get("range", "30"))))
        except ValueError:
            pdays = 30
        queries = q_power(pdays)
    elif path == "hardware":
        try:
            months = min(24, max(1, int(q.get("months", "12"))))
        except ValueError:
            months = 12
        queries = q_hardware(days, months)
    elif path == "joiners":
        queries = q_joiners()
    elif path == "trends":
        try:
            months = min(24, max(1, int(q.get("months", "12"))))
        except ValueError:
            months = 12
        queries = q_trends(months, custom_tools())
    elif path == "security":
        custom = custom_tools()
        queries = q_security(days, custom)
    elif path == "urgent":
        try:
            minutes = int(q.get("minutes", "60"))
        except ValueError:
            minutes = 60
        queries = q_urgent(min(44640, max(10, minutes)))
    elif path == "device":
        serial = q.get("serial", "")
        if not re.fullmatch(r"[A-Z0-9]{6,20}", serial):
            return reply(400, {"error": "serial must be 6-20 capital letters and digits"})
        queries = q_device(serial, days)
    else:
        return reply(404, {"error": "unknown"})
    started = time.time()
    # The same questions (the SQL is rounded to 10 minutes) get the saved answer for a while.
    ttl = 120 if path == "urgent" else CACHE_TTL
    key = "cache/" + hashlib.sha256(json.dumps(queries, sort_keys=True).encode()).hexdigest() + ".json.gz"
    out = cache_get(key, ttl)
    if out is None:
        try:
            with ThreadPoolExecutor(len(queries)) as pool:
                out = dict(zip(queries, pool.map(run, queries.values())))
        except Exception as e:  # noqa: BLE001 - shown to the signed-in admin as is
            print(json.dumps({"path": path, "error": str(e)}))
            return reply(500, {"error": str(e)})
        cache_put(key, out)
    if path == "security":
        out["custom"] = custom
    out["meta"] = {"days": days, "by": by, "timeZone": TZ, "seconds": round(time.time() - started, 1),
                   "at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
    return reply(200, out)
