"""Console API: fixed Athena queries over merged/, behind the Cognito sign-in.

GET /api/fleet?days=7              one row per Mac, this period and the one before (for "what changed")
GET /api/heat?days=7&by=office     experience by office (or department) and hour
GET /api/network?days=7&by=office  Zscaler vs direct, Wi-Fi vs wired, per office
GET /api/apps?days=7               apps (overall and per version) and crashes across the fleet
GET /api/isp?days=7                internet providers against each other: per hour (or day), overall, and each Mac's latest
GET /api/isp-now                   each provider's last hour (red, amber or green), in 5-minute buckets, against its 7 days before
GET /api/dims?days=7              the fleet by Mac model, macOS version and app version
GET /api/impact?app=X&days=7       one app by version and hour: the effect of a rollout
GET /api/device?serial=X&days=7    one Mac: timeline, apps, crashes, time away
GET /api/power?range=30           energy used while in use, by day (hour, week), generation and office, up to a year
GET /api/hardware?days=7&months=12  Mac types: performance by model, chip and memory over time; fleet make-up over up to 24 months
GET /api/trends?months=12          versions over up to 24 months: macOS, and each security tool
GET /api/security?days=7          security tooling: each tool's cost to the Macs running it, per Mac, by hour
GET /api/urgent?minutes=60         the last 10 minutes, hour, day, week or month, against the 7 days before: what needs attention now
GET /api/netdiag?range=30          "Diagnose my network" checks across the fleet, newest first (serial=X: one Mac's)
GET /api/netdiag-one?serial=X&stamp=S   one check: its summary and the whole report
GET /api/netdiag-file?serial=X&stamp=S&file=capture   a 5-minute download link (file=report or capture)

No SQL comes from the browser: every query is built here from checked parameters.

Answers that take a while: a call waits up to about 20 seconds; if the queries are still running it
answers 202 {"pending": true} and the next call for the same page picks up the same queries (kept
in cache/), so a page can take as long as it needs. Big answers (a large fleet's one row per Mac
runs to tens of megabytes) are too big for a Lambda reply (6 MB): they go gzipped to the site
bucket under r/ with a random name, kept a day, and the reply is {"url": "/r/....json", "meta"}.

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
import codecs
import csv
import gzip
import io
import hashlib
import hmac
import json
import os
import re
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

import boto3
from botocore.config import Config
from botocore.exceptions import ClientError

import rollup  # the daily rollups' SQL, shared with merge.py

athena = boto3.client("athena", config=Config(retries={"mode": "standard", "max_attempts": 2}))
# Up to 16 summaries and 11 result files are read at once: a pool big enough that connections are
# kept, not dropped and opened again, and standard retries (with backoff) for S3's SlowDown.
s3 = boto3.client("s3", config=Config(max_pool_connections=32, retries={"mode": "standard", "max_attempts": 4}))
BUCKET = os.environ.get("BUCKET", "")
WORKGROUP = os.environ["WORKGROUP"]
DATABASE = os.environ["DATABASE"]
TZ = os.environ.get("TIME_ZONE", "UTC")
if not re.fullmatch(r"[A-Za-z_]+(/[A-Za-z_+-]+)*", TZ):
    TZ = "UTC"
CAUSES = ["mem", "cpu", "heat", "wifi", "lan", "net", "dns"]
rollup.TZ = TZ


# Reports are kept two ways. merged/ (the "reports" table) is gzipped JSON, one file per minute.
# Each finished hour, and then each finished day, is compacted (merge.py) into pq/ (the
# "reports_pq" table): Parquet, sorted by Mac, with each report's network summary and score
# already worked out. Athena then reads only the columns a query uses, skips other Macs' rows on a
# Mac's page, and does the network unnest and the score once per report instead of on every query.
# pq/state.json says how far compaction has got; only the hour or two after that is read as JSON,
# picking its minute files by name ("$path"), so a query never reads all of today's JSON.
RAW = ("schema, serial, device, start_time, end_time, awakeminutes, cpu, memory, gpu, power, network, storage, apps, "
       "crashes, starts, away")
DERIVED = ("rate, lat, loss, lan, lanloss, dns, dnsfail, rssi, down, up, link, vpn, "
           "p_mem, p_cpu, p_heat, p_wifi, p_lan, p_net, p_dns, score")


def scored(where):
    """CTEs r0, f0, sc: reports (JSON) matching `where`, with each report's network summary
    and score. Kept in step with SCORED in merge.py, which writes the same columns to pq/."""
    return f"""r0 AS (
  SELECT r.schema, r.serial, r.device, r.start_time, r.end_time, r.awakeminutes, r.cpu, r.memory, r.gpu, r.power, r.network,
         r.storage, r.apps, r.crashes, r.starts, r.away, from_iso8601_timestamp(r.start_time) ts,
         coalesce(r.starts.count, 0) / (greatest(r.awakeminutes, 0.5) * 60) rate
  FROM reports r WHERE {where}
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
  FROM r0 CROSS JOIN LATERAL (
    -- Each report's own network minutes, summed up in place: the reports are read once.
    SELECT avg(n.internetms) lat, avg(n.internetloss) loss, avg(n.routerms) lan, avg(n.routerloss) lanloss,
           avg(n.dnsms) dns, IF(count(*) > 0, count_if(n.dnsfailed)) dnsfail, avg(IF(n.link = 'wifi', n.rssi)) rssi,
           avg(n.downmbps) down, avg(n.upmbps) up, max_by(n.link, n.m) link, max_by(n.vpn, n.m) vpn
    FROM UNNEST(r0.network) AS t(n)) n0
), sc AS (
  SELECT f0.*, greatest(0, 100 - p_mem - p_cpu - p_heat - p_wifi - p_lan - p_net - p_dns) score FROM f0
)"""


STATE_KEY = "pq/state.json"
MERGED_URL = f"s3://{BUCKET}/merged/"  # the reports table's location
_through = {"at": 0, "next": None, "rolled": None}


def compacted_until():
    """The first hour not in pq/ (None before the first compaction), read at most once a minute."""
    if time.time() - _through["at"] > 60:
        try:
            st = json.loads(s3.get_object(Bucket=BUCKET, Key=STATE_KEY)["Body"].read())
            nxt = datetime.strptime(st["through"], "%Y-%m-%d").replace(tzinfo=timezone.utc) + timedelta(days=1)
            if st.get("hours"):
                nxt = max(nxt, datetime.strptime(st["hours"], "%Y-%m-%dT%H").replace(tzinfo=timezone.utc) + timedelta(hours=1))
            _through["next"] = nxt
            _through["rolled"] = st.get("rolled")
        except Exception:  # noqa: BLE001 - no state yet: read merged/ only
            _through["next"] = _through["rolled"] = None
        _through["at"] = time.time()
    return _through["next"]


def split(d0, d1, nxt, r=""):
    """Where pq/ and merged/ each answer for the dt partitions d0..d1: the pq/ dt range (None if
    none of it is compacted) and the SQL picking the JSON not yet compacted (r: the table alias)."""
    if not nxt or nxt.date() < d0:
        return None, f"{r}dt BETWEEN '{d0}' AND '{d1}'"
    day = nxt.date()
    pq = (d0, min(day, d1))
    # One test on the file name covers the later days too (dt=... sorts by day), and Athena skips
    # the files it rules out; an OR here would make it read them all.
    js = f"{r}dt BETWEEN '{max(d0, day)}' AND '{d1}' AND {r}\"$path\" >= '{MERGED_URL}dt={day}/{nxt:%H}00'"
    return pq, js


def span(days, minutes=None, both=False, after=None):
    """The period as SQL pieces: since (to the 10 minutes, so the same question asks the same SQL
    and Athena can reuse the answer; or `after`), the first and last dt to read, and where pq/ stops."""
    now = datetime.now(timezone.utc)
    since = after or now - (timedelta(minutes=minutes) if minutes else timedelta(days=days * (2 if both else 1)))
    since = since.replace(second=0, microsecond=0) - timedelta(minutes=since.minute % 10)
    d0, d1 = (since - timedelta(days=1)).date(), (now + timedelta(days=1)).date()
    return since, d0, d1, compacted_until()


def group_of(serial):
    return "test" if serial.startswith("ZZTEST") else "fleet"


def base(days, serial=None, both=False, minutes=None, after=None):
    """CTEs b (reports + directory) and s (the same: b already carries the score and its parts)."""
    since, d0, d1, nxt = span(days, minutes, both, after)
    who = f"AND r.serial = '{serial}'" if serial else ""
    pq, js = split(d0, d1, nxt, "r.")
    fresh = f"{js} {who} AND from_iso8601_timestamp(r.start_time) >= from_iso8601_timestamp('{since:%Y-%m-%dT%H:%M:%SZ}')"
    old = ""
    if pq:
        g = f"AND g = '{group_of(serial)}' AND serial = '{serial}'" if serial else ""
        old = f"""
  UNION ALL
  SELECT {RAW}, with_timezone(ts, 'UTC') ts, {DERIVED} FROM reports_pq
  WHERE dt BETWEEN '{pq[0]}' AND '{pq[1]}' {g} AND ts >= TIMESTAMP '{since:%Y-%m-%d %H:%M:%S}'"""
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


ROLL_FROM = 3  # days: a period this long or longer is read from the daily rollups


def daily(days, both=False, need=("mac", "app"), app_filter=None, since=None):
    """CTEs md (macday: a row per Mac per company day) and ad (appday: per Mac per day, a row per
    app, process starter and crash) over the period, both with serial and dt (the company day), plus
    dir. Whole days come from the rollups; the days after the last one rolled up are worked out from
    the reports by the same SQL (rollup.py). Whole days: the last `days` company days, today included
    (or from the day `since` falls on)."""
    lo = since.strftime("%Y-%m-%d") if since else first_day(days * (2 if both else 1))
    compacted_until()
    r = _through["rolled"]
    if not (r and r >= lo):
        r = None
    # The reports from the start of the company day after the last one rolled up (or the first day).
    nxt = (datetime.strptime(r, "%Y-%m-%d") + timedelta(days=1)).strftime("%Y-%m-%d") if r else lo
    after, keep = local_midnight(nxt), f"{rollup.local_day()} >= '{nxt}'"
    sql = base(None, after=after) + f"""
, sd AS (SELECT s.*, {rollup.local_day()} dt FROM s WHERE {keep})"""
    if "mac" in need:
        cols = ", ".join(["serial", "dt"] + [c for c, _, _ in rollup.MAC])
        old = f"SELECT {cols} FROM macday WHERE dt BETWEEN '{lo}' AND '{r}' UNION ALL " if r else ""
        sql += f"""
, md AS ({old}SELECT {cols} FROM ({rollup.mac_select('sd', keys='serial, dt')}))"""
    if "app" in need:
        cols = ", ".join(["serial", "dt"] + [c for c, _ in rollup.APP])
        f = f" AND {app_filter}" if app_filter else ""
        old = f"SELECT {cols} FROM appday x WHERE dt BETWEEN '{lo}' AND '{r}'{f} UNION ALL " if r else ""
        sql += f"""
, ad AS ({old}SELECT {cols} FROM ({rollup.app_select('sd', keys='serial, dt', app_filter=app_filter)}))"""
    return sql


def today():
    """The company's date now."""
    try:
        from zoneinfo import ZoneInfo
        return datetime.now(ZoneInfo(TZ)).date()
    except Exception:  # noqa: BLE001 - no time zone data
        return datetime.now(timezone.utc).date()


def local_midnight(day):
    """When the company day `day` (YYYY-MM-DD) starts, in UTC (or a little before)."""
    try:
        from zoneinfo import ZoneInfo
        return datetime.strptime(day, "%Y-%m-%d").replace(tzinfo=ZoneInfo(TZ)).astimezone(timezone.utc)
    except Exception:  # noqa: BLE001 - no time zone data: 14 hours before UTC's covers every zone
        return datetime.strptime(day, "%Y-%m-%d").replace(tzinfo=timezone.utc) - timedelta(hours=14)


def first_day(days):
    """The first of the last `days` company days, today included."""
    return (today() - timedelta(days=days - 1)).strftime("%Y-%m-%d")


def avg_of(s, c):
    """The average from a rollup's sum and count columns."""
    return f"sum({s}) / nullif(sum({c}), 0)"


R_PARTS = ", ".join(f"sum(p_{c}) / sum(n) p_{c}" for c in CAUSES)
R_DIR = """max(coalesce(nullif(d.person, ''), m.serial)) person, max(coalesce(nullif(d.department, ''), 'Unassigned')) department,
  max(coalesce(nullif(d.office, ''), 'Unassigned')) office"""
UTC_ISO = "to_iso8601(with_timezone({0}, 'UTC'))"


def reports_src(days=None, since_d0=None):
    """Raw reports (no score) over a long period, as a subquery with ts: pq/ for compacted days,
    merged/ for the rest. For the queries that look back months and need only a few columns."""
    since, d0, d1 = since_d0 if since_d0 else span(days)[:3]
    pq, js = split(d0, d1, compacted_until())
    parts = []
    if pq:
        parts.append(f"SELECT {RAW}, with_timezone(ts, 'UTC') ts FROM reports_pq "
                     f"WHERE dt BETWEEN '{pq[0]}' AND '{pq[1]}' AND ts >= TIMESTAMP '{since:%Y-%m-%d %H:%M:%S}'")
    parts.append(f"SELECT {RAW}, from_iso8601_timestamp(start_time) ts FROM reports WHERE {js} "
                 f"AND from_iso8601_timestamp(start_time) >= from_iso8601_timestamp('{since:%Y-%m-%dT%H:%M:%SZ}')")
    return "(" + " UNION ALL ".join(parts) + ")"


PARTS = ", ".join(f"avg(p_{c}) p_{c}" for c in CAUSES)


def q_fleet(days):
    if days >= ROLL_FROM:
        return q_fleet_daily(days)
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


def q_fleet_daily(days):
    """q_fleet from the daily rollups: the same columns, by whole days."""
    now = first_day(days)
    last = ", ".join(f"max_by({c}, last) {c}" for c in ("model", "chip", "memgb", "diskgb", "macos", "app", "uptime", "free_gb",
                                                        "total_gb", "days_full", "growth", "battery", "cycles", "link_now",
                                                        "vpn_now", "rssi_now", "lat_now"))
    a = daily(days, need=("app",))
    return {"macs": daily(days, both=True, need=("mac",)) + f"""
SELECT m.serial, IF(m.dt >= '{now}', 'now', 'before') period, {R_DIR},
  {last}, {UTC_ISO.format("max(last)")} last_seen,
  sum(n) reports, sum(aw) awake_min, sum(score_s) / sum(n) score, sum(slow) * 100.0 / sum(n) slow_pct, {R_PARTS},
  {avg_of("mem_s", "mem_c")} mem_used, sum(crit) crit_min, sum(swapin) swapin_mb, max(swapmax) swap_max,
  approx_percentile(cpu95_m, n, 0.5) cpu_p95, {avg_of("cpu_s", "cpu_c")} cpu_avg, sum(hot) hot_min, sum(bat) battery_min,
  sum(crashes) crashes, approx_percentile(lat_m, n, 0.5) lat, {avg_of("loss_s", "loss_c")} loss,
  approx_percentile(down_m, n, 0.5) down, {avg_of("rssi_s", "rssi_c")} rssi, sum(hotspot) * 100.0 / sum(n) hotspot_pct,
  sum(vpn_n) * 100.0 / sum(n) vpn_pct, sum(weak) * 100.0 / greatest(sum(rssi_c), 1) weak_pct, sum(dnsfail) dnsfail,
  approx_percentile(lan_m, n, 0.5) lan, sum(warn) warn_min, max_by(fda, fda_t) fda, sum(rate_s) / sum(n) start_rate,
  {rollup.pct("rate_qs", 0.95)} start_p95, sum(storm) * 100.0 / sum(n) storm_pct, {avg_of("kern_s", "kern_c")} kernel,
  sum(storm_ss) / nullif(sum(storm), 0) storm_score, sum(calm_ss) / nullif(sum(n) - sum(storm), 0) calm_score
FROM md m LEFT JOIN dir d ON d.serial = m.serial GROUP BY 1, 2""",
        "starters": a + """
SELECT serial, name, sum(est_s) / sum(n) rate, sum(n) reports FROM ad WHERE kind = 'start'
GROUP BY 1, 2 HAVING sum(est_s) / sum(n) >= 1""",
        "hogs": a + """
, a AS (SELECT serial, name, sum(cpu_s) / nullif(sum(cpu_c), 0) cpu, approx_percentile(mem_m, n, 0.5) mem
          FROM ad WHERE kind = 'app' GROUP BY 1, 2 HAVING sum(n) >= 10)
SELECT serial, max_by(name, cpu) cpu_app, max(cpu) cpu, max_by(name, mem) mem_app, max(mem) mem FROM a GROUP BY 1""",
        "appver": a + """
, v AS (SELECT serial, name, max_by(version, last) version FROM ad WHERE kind = 'app' AND version IS NOT NULL GROUP BY 1, 2)
SELECT serial, array_join(array_agg(name || '=' || version), '|') apps FROM v GROUP BY 1""",
        "crashapps": a + """
SELECT serial, name, sum(crash_n) n FROM ad WHERE kind = 'crash' GROUP BY 1, 2""",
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


ISP_STATS = ", ".join(
    [f"avg(n.{c}) {k}avg" for c, k in (("internetms", "lat"), ("downmbps", "down"), ("upmbps", "up"))]
    + ["approx_percentile(n.internetms, 0.99) lat99"]
    + [f"approx_percentile(n.internetloss, {q}) loss{p}" for q, p in ((0.5, 50), (0.95, 95), (0.99, 99))]
    + [f"approx_percentile(n.{c}, {q}) {k}{p}" for c, k in (("downmbps", "down"), ("upmbps", "up")) for q, p in ((0.5, 50), (0.99, 99))])


def q_isp(days):
    """Internet providers against each other over time, from each Mac's network minutes (the app
    looks up the line's provider): hourly up to two days, daily after. Speeds are the data the
    Macs actually moved in their busiest minutes (95th percentile), not a speed test; latency,
    loss and DNS come from the automatic network tests."""
    fmt = "%Y-%m-%d %H" if days <= 2 else "%Y-%m-%d"
    cols = """count(DISTINCT serial) macs, count(DISTINCT person) people, count(*) minutes,
  approx_percentile(n.downmbps, 0.95) down95, approx_percentile(n.upmbps, 0.95) up95,
  approx_percentile(n.internetms, 0.5) lat, approx_percentile(n.internetms, 0.95) lat95, avg(n.internetloss) loss,
  count_if(n.internetms IS NOT NULL OR n.internetloss IS NOT NULL) tests, count_if(n.internetloss >= 100) dropouts,
  count_if(n.dnsfailed) dnsfail, count_if(n.dnsfailed IS NOT NULL) dnstests"""
    src = base(days) + """
, n AS (SELECT b.serial, b.person, b.office, b.ts, t.n FROM b CROSS JOIN UNNEST(b.network) AS t(n) WHERE t.n.isp IS NOT NULL)"""
    return {
        # The chart can show each measure as an average or the 50th, 95th or 99th percentile:
        # of the minutes for latency, loss and speeds, of the Macs for dropouts and DNS failures
        # (a minute either went down or did not, so only a share per Mac has a spread).
        "series": src + f"""
SELECT date_format(at_timezone(ts, '{TZ}'), '{fmt}') t, n.isp isp, {cols}, {ISP_STATS} FROM n GROUP BY 1, 2""",
        "spread": src + f"""
, m AS (SELECT date_format(at_timezone(ts, '{TZ}'), '{fmt}') t, n.isp isp, serial,
  100.0 * count_if(n.internetloss >= 100) / nullif(count_if(n.internetms IS NOT NULL OR n.internetloss IS NOT NULL), 0) dropr,
  100.0 * count_if(n.dnsfailed) / nullif(count_if(n.dnsfailed IS NOT NULL), 0) dnsfr
  FROM n GROUP BY 1, 2, 3)
SELECT t, isp, {", ".join(f"approx_percentile({k}r, {q}) {k}{n}" for k in ("drop", "dnsf") for q, n in ((0.5, 50), (0.95, 95), (0.99, 99)))}
FROM m GROUP BY 1, 2""",
        "summary": src + f"""
SELECT n.isp isp, max(n.asn) asn, {cols} FROM n GROUP BY 1""",
        # Each Mac's provider and public address when last seen, newest first.
        "macs": src + """
SELECT serial, max(person) person, max(office) office, max_by(n.isp, ts) isp, max_by(n.asn, ts) asn, max_by(n.ip, ts) ip,
  max(ts) last, count(DISTINCT n.isp) isps FROM n GROUP BY 1 ORDER BY max(ts) DESC LIMIT 500""",
        # Macs that sent network minutes but never a provider: an app older than 1.0.26, the
        # lookup blocked (ip.zscaler.com, 1.1.1.1, Team Cymru DNS) or turned off (DisableISPLookup).
        "missing": base(days) + """
SELECT serial, max(person) person, max(office) office, max_by(device.app, ts) app, max(ts) last
FROM b WHERE cardinality(network) > 0 GROUP BY 1
HAVING sum(cardinality(filter(network, x -> x.isp IS NOT NULL))) = 0
ORDER BY max(ts) DESC LIMIT 500""",
    }


def q_apps(days):
    if days >= ROLL_FROM:
        return q_apps_daily(days)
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
  to_iso8601(max(ts)) last, array_join(array_sort(array_agg(DISTINCT date_format(at_timezone(ts, '{TZ}'), '%Y-%m-%d'))), ',') days
FROM s CROSS JOIN UNNEST(s.crashes) AS t(c) GROUP BY 1, 2 ORDER BY n DESC LIMIT 40""",
    }


def q_apps_daily(days):
    """q_apps from the daily rollups."""
    a, m = daily(days, need=("app",)), daily(days, need=("mac",))
    am = daily(days)
    mac = f"""{avg_of("swapin_s", "swapin_c")} * 30 swap_h, {avg_of("maccpu_s", "maccpu_c")} maccpu,
  {avg_of("macmem_s", "macmem_c")} macmem, {R_PARTS}"""
    bands = " UNION ALL ".join(f"""
SELECT {i} band, sum(b{i}_n) reports, count(DISTINCT IF(b{i}_n > 0, serial)) macs, sum(b{i}_score) / nullif(sum(b{i}_n), 0) score,
  {avg_of(f"b{i}_kern_s", f"b{i}_kern_c")} kernel, {avg_of(f"b{i}_p95_s", f"b{i}_p95_c")} maccpu FROM md HAVING sum(b{i}_n) > 0"""
                           for i in range(5))
    return {
        "apps": a + f"""
SELECT name, count(DISTINCT serial) macs, sum(n) reports, approx_percentile(cpu_m, n, 0.5) cpu, max(cpumax) cpumax,
  approx_percentile(mem_m, n, 0.5) mem, max(memmax) memmax, sum(pagein_s) / count(DISTINCT serial) pagein,
  {avg_of("pagein_s", "pagein_c")} * 30 pagein_h, sum(net_s) / sum(n) * 30 net_h, max(netmax) * 30 netmax_h,
  {avg_of("gpu_s", "gpu_c")} gpu, count(DISTINCT version) versions, max_by(version, last) latest, sum(score_s) / sum(n) score, {mac}
FROM ad WHERE kind = 'app' GROUP BY 1 ORDER BY sum(n) * approx_percentile(cpu_m, n, 0.5) DESC LIMIT 60""",
        "appdays": am + """
, x AS (SELECT name, serial, dt, sum(n) n FROM ad WHERE kind = 'app' GROUP BY 1, 2, 3)
SELECT x.name, count(*) macdays, sum(x.n) reports, sum(md.n) inuse FROM x JOIN md ON md.serial = x.serial AND md.dt = x.dt GROUP BY 1""",
        "fleet": m + f"""
SELECT sum(n) reports, sum(score_s) / sum(n) score, {avg_of("swapin", "swapin_c")} * 30 swap_h, {avg_of("cpu95_s", "cpu95_c")} maccpu,
  {avg_of("mem_s", "mem_c")} macmem, {R_PARTS} FROM md""",
        "versions": a + f"""
SELECT name, coalesce(version, '') version, count(DISTINCT serial) macs, sum(n) reports, approx_percentile(cpu_m, n, 0.5) cpu,
  approx_percentile(mem_m, n, 0.5) mem, {avg_of("gpu_s", "gpu_c")} gpu, sum(score_s) / sum(n) score, {UTC_ISO.format("max(last)")} last
FROM ad WHERE kind = 'app' GROUP BY 1, 2 ORDER BY sum(n) DESC LIMIT 400""",
        "starters": a + f"""
SELECT name, count(DISTINCT serial) macs, sum(n) reports, sum(est_s) / sum(n) rate, max(est_max) peak, {avg_of("kern_s", "kern_c")} kernel,
  {avg_of("maccpu_s", "maccpu_c")} maccpu, sum(score_s) / sum(n) score, sum(est_storm) storm_reports
FROM ad WHERE kind = 'start' GROUP BY 1 HAVING sum(est_s) / sum(n) >= 0.5 ORDER BY count(DISTINCT serial) * sum(est_s) / sum(n) DESC LIMIT 40""",
        "startbands": m + bands,
        "crashes": a + f"""
SELECT name, coalesce(version, '') version, count(DISTINCT serial) macs, sum(crash_n) n, {UTC_ISO.format("max(last)")} last,
  array_join(array_sort(array_agg(DISTINCT dt)), ',') days
FROM ad WHERE kind = 'crash' GROUP BY 1, 2 ORDER BY n DESC LIMIT 40""",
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


def custom_tools():
    try:
        body = s3.get_object(Bucket=BUCKET, Key=TOOLS_KEY)["Body"].read(1_000_000)
        items = json.loads(body).get("custom", [])
    except ClientError as e:
        if e.response.get("Error", {}).get("Code") in ("NoSuchKey", "404", "AccessDenied"):
            return []  # none saved yet (AccessDenied: S3's answer for a missing key without ListBucket there)
        raise
    except (ValueError, AttributeError):
        log("custom_tools_unreadable")
        return []
    return [t for t in items if isinstance(t, dict) and isinstance(t.get("match"), str) and MATCH_OK.fullmatch(t["match"])] \
        if isinstance(items, list) else []


def sec_filter(custom):
    """The SQL test for a security tool: the built-in list plus the company's own names, taken literally."""
    extra = "".join("|" + re.sub(r"([.+()&-])", r"\\\1", t["match"].lower()) for t in custom)
    return f"regexp_like(lower(x.name), '{SECURITY_RE}{extra}')"


def save_tools(event):
    """POST security-tools: replace the company's list. The custom header keeps other sites from posting it."""
    if (event.get("headers") or {}).get("x-sentinel") != "1":
        return reply(403, {"error": "missing x-sentinel header"})
    raw = event.get("body") or ""
    if len(raw) > 200_000:  # 200 tools of 60 characters is about 30 KB
        return reply(413, {"error": "the list is too long"})
    try:
        if event.get("isBase64Encoded"):
            raw = base64.b64decode(raw).decode()
        items = json.loads(raw).get("custom", [])
    except (ValueError, AttributeError, UnicodeDecodeError):
        return reply(400, {"error": "body must be JSON {custom: [...]}"})
    out = []
    for t in items[:200] if isinstance(items, list) else []:
        if not isinstance(t, dict):
            return reply(400, {"error": "each tool must be {match, name, kind}"})
        m, n, k = str(t.get("match", "")).strip(), str(t.get("name", "")).strip()[:60], t.get("kind")
        if not MATCH_OK.fullmatch(m):
            return reply(400, {"error": f"'{m[:60]}': use 2-60 letters, digits, spaces or . _ + ( ) & -"})
        if k not in KINDS:
            return reply(400, {"error": f"kind must be one of {', '.join(KINDS)}"})
        out.append({"match": m, "name": n or m, "kind": k})
    s3.put_object(Bucket=BUCKET, Key=TOOLS_KEY, ContentType="application/json",
                  Body=json.dumps({"custom": out}, indent=1).encode())
    log("security_tools_saved", tools=len(out))
    return reply(200, {"custom": out})


def q_security(days, custom=()):
    """Security tooling across the estate: what each tool costs the Macs running it, per Mac, and by hour."""
    if days >= ROLL_FROM:
        return q_security_daily(days, custom)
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


def q_security_daily(days, custom=()):
    """q_security from the daily rollups."""
    a = daily(days, need=("app",), app_filter=sec_filter(custom)) + "\n, a AS (SELECT * FROM ad WHERE kind = 'app')"
    cpu, score = avg_of("cpu_s", "cpu_c"), "sum(score_s) / sum(n)"
    return {
        "tools": a + f"""
SELECT name, count(DISTINCT serial) macs, sum(n) reports, count(DISTINCT coalesce(version, '')) versions,
  max_by(coalesce(version, ''), last) latest, {cpu} cpu, {rollup.pct("cpu_qs", 0.95)} cpu95, max(cpumax) cpumax,
  approx_percentile(mem_m, n, 0.5) mem, {avg_of("pagein_s", "pagein_c")} * 30 pagein_h, sum(net_s) / sum(n) * 30 net_h,
  {score} score, {avg_of("maccpu_s", "maccpu_c")} maccpu
FROM a GROUP BY 1 ORDER BY count(DISTINCT serial) * {cpu} DESC""",
        "macs": a + f"""
SELECT serial, name, max_by(coalesce(version, ''), last) version, {cpu} cpu, max(cpumax) cpumax, sum(mem_m * n) / sum(n) mem,
  sum(n) reports, {score} score FROM a GROUP BY 1, 2""",
        "hours": a + """
SELECT h, name, sum(element_at(hcpu, h)) / nullif(sum(element_at(hcnt, h)), 0) cpu, count(DISTINCT serial) macs
FROM a CROSS JOIN UNNEST(map_keys(hn)) AS u(h) GROUP BY 1, 2""",
        "versions": a + f"""
SELECT name, coalesce(version, '') version, count(DISTINCT serial) macs, {cpu} cpu, approx_percentile(mem_m, n, 0.5) mem,
  {score} score, {UTC_ISO.format("min(first)")} first FROM a GROUP BY 1, 2""",
    }


def q_power(days):
    """Energy the fleet used while in use: watts times minutes awake, by day (by hour for a day,
    by week past 90 days), by Mac generation and by office, and the Macs that used the most.
    Lean on purpose (no network unnest): it reads up to a year of reports."""
    if days > 2:
        return q_power_daily(days)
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


def q_power_daily(days):
    """q_power from the daily rollups (by day, or week past 90 days)."""
    bucket = "date_format(date_trunc('week', date(dt)), '%Y-%m-%d')" if days > 90 else "dt"
    r = daily(days, need=("mac",)) + f"""
, r AS (
  SELECT m.serial, {bucket} t, wh, w_s, w_c, w_aw aw, w_bat bat,
    IF(regexp_like(m.chip, 'Intel'), 'Intel', coalesce(regexp_extract(m.chip, 'M[0-9]+'), 'Other')) gen,
    coalesce(nullif(d.office, ''), 'Unassigned') office, coalesce(nullif(d.department, ''), 'Unassigned') department,
    coalesce(nullif(d.person, ''), m.serial) person
  FROM md m LEFT JOIN dir d ON d.serial = m.serial WHERE m.w_c > 0)"""
    return {
        "series": r + """
SELECT t, count(DISTINCT serial) macs, sum(wh) wh, sum(w_s) / sum(w_c) watts, sum(aw) aw, sum(bat) bat FROM r GROUP BY 1 ORDER BY 1""",
        "gens": r + """
SELECT t, gen, count(DISTINCT serial) macs, sum(wh) wh, sum(w_s) / sum(w_c) watts FROM r GROUP BY 1, 2""",
        "groups": r + """
SELECT office, department, gen, count(DISTINCT serial) macs, sum(wh) wh, sum(w_s) / sum(w_c) watts, sum(aw) aw FROM r GROUP BY 1, 2, 3""",
        "macs": r + """
SELECT serial, max(person) person, max(office) office, max(gen) gen, sum(wh) wh, sum(w_s) / sum(w_c) watts, sum(aw) aw,
  count(*) days FROM r GROUP BY 1 ORDER BY 5 DESC""",
    }


def months_since(months):
    """The start of a look back over months (midnight UTC, so the SQL stays the same all day)."""
    since = datetime.now(timezone.utc) - timedelta(days=int(months * 30.5))
    return since.replace(hour=0, minute=0, second=0, microsecond=0)


def mix_daily(months):
    """The periods for a look back over months, from a rollup's company day (dt): the day up to a
    month, the week up to 6, then the month."""
    return ("dt" if months <= 1 else "date_format(date_trunc('week', date(dt)), '%Y-%m-%d')" if months <= 6 else
            "date_format(date_trunc('month', date(dt)), '%Y-%m')")


def q_trends(months, custom=()):
    """Versions over up to 24 months: Macs on each macOS version, and on each version of each security tool."""
    since, t = months_since(months), mix_daily(months)
    return {
        "os": daily(None, need=("mac",), since=since) + f"""
SELECT {t} t, u.v macos, count(DISTINCT serial) macs FROM md CROSS JOIN UNNEST(macoses) AS u(v) GROUP BY 1, 2""",
        "sec": daily(None, need=("app",), since=since, app_filter=sec_filter(custom)) + f"""
SELECT {t} t, name, coalesce(version, '') version, count(DISTINCT serial) macs FROM ad WHERE kind = 'app' GROUP BY 1, 2, 3""",
    }


def q_hardware(days, months):
    """Mac types: how each model, chip and memory performs over the period, and the fleet's make-up
    over up to 24 months (Macs seen each day, week or month, by model, chip and memory)."""
    step = "date_format(at_timezone(ts, '{0}'), '%Y-%m-%d %H')" if days <= 2 else "date_format(at_timezone(ts, '{0}'), '%Y-%m-%d')"
    since = months_since(months)
    return {
        "perf": base(days) + f"""
SELECT {step.format(TZ)} t, device.model model, device.chip chip, device.memorygb memgb, count(DISTINCT serial) macs, count(*) reports,
  avg(score) score, {PARTS}, avg(cpu.avg) cpu, avg(memory.usedpercent.avg) mem, avg(memory.swapinmb) * 30 swap_h,
  avg(power.watts.avg) watts, avg(gpu.avg) gpu, avg(rate) starts
FROM s GROUP BY 1, 2, 3, 4""",
        "mix": daily(None, need=("mac",), since=since) + f"""
SELECT {mix_daily(months)} t, model, chip, memgb, count(DISTINCT serial) macs FROM md GROUP BY 1, 2, 3, 4""",
    }


def q_joiners():
    """For the order forecast: the day each Mac first reported, over up to 24 months, with its person.
    The console counts new people per month (a person's first Mac, not a replacement) to forecast joiners.
    Reads only serial and dt, so it costs little even at 20,000 Macs."""
    now = datetime.now(timezone.utc)
    d0, d1 = (now - timedelta(days=731)).date(), (now + timedelta(days=1)).date()
    pq, js = split(d0, d1, compacted_until())
    parts = []
    if pq:
        parts.append(f"SELECT serial, min(dt) dt FROM reports_pq WHERE dt BETWEEN '{pq[0]}' AND '{pq[1]}' GROUP BY 1")
    parts.append(f"SELECT serial, min(dt) dt FROM reports WHERE {js} GROUP BY 1")
    return {"first": f"""
WITH f AS (SELECT serial, min(dt) dt FROM ({" UNION ALL ".join(parts)}) GROUP BY 1),
dir AS (SELECT serial, max(person) person FROM directory GROUP BY serial)
SELECT f.serial, coalesce(nullif(d.person, ''), f.serial) person, f.dt first FROM f LEFT JOIN dir d ON d.serial = f.serial"""}


def q_isp_now(minutes=60):
    """Each provider's last hour, like a status page: its readings now, five-minute buckets of how
    many of its Macs had a problem (a test with the line down or 5% or more lost, or a failed name
    lookup), and its usual readings over the 7 days before, to tell a bad hour from a slow line."""
    hit = "(n.internetloss >= 5 OR n.dnsfailed)"
    cols = f"""count(DISTINCT serial) macs, count(*) minutes, count_if({hit}) hitmin,
  approx_percentile(n.internetms, 0.5) lat, avg(n.internetloss) loss,
  count_if(n.internetms IS NOT NULL OR n.internetloss IS NOT NULL) tests, count_if(n.internetloss >= 100) dropouts,
  count_if(n.dnsfailed) dnsfail, count_if(n.dnsfailed IS NOT NULL) dnstests"""
    def src(b):
        return b + """
, n AS (SELECT b.serial, b.ts, t.n FROM b CROSS JOIN UNNEST(b.network) AS t(n) WHERE t.n.isp IS NOT NULL)"""
    now = src(base(1, minutes=minutes))
    since = span(1, minutes)[0]
    return {
        "now": now + f"""
SELECT n.isp isp, max(n.asn) asn, {cols}, count(DISTINCT CASE WHEN {hit} THEN serial END) hitmacs,
  to_iso8601(max(ts)) last FROM n GROUP BY 1""",
        "buckets": now + f"""
SELECT n.isp isp, CAST(floor(to_unixtime(ts) / 300) * 300 AS bigint) t, count(DISTINCT serial) macs, count(*) minutes,
  count_if({hit}) hitmin, count(DISTINCT CASE WHEN {hit} THEN serial END) hitmacs, count_if(n.internetloss >= 100) dropouts FROM n GROUP BY 1, 2""",
        "usual": src(base(7)) + f"""
SELECT n.isp isp, {cols} FROM n WHERE ts < from_iso8601_timestamp('{since:%Y-%m-%dT%H:%M:%SZ}') GROUP BY 1""",
    }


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


def start(sql):
    """The query's id; None if Athena is busy. It runs 20 queries at once per account (a page sends
    up to 11), and refuses more for a moment: the console asks again and the rest start then."""
    try:
        return athena.start_query_execution(
            QueryString=sql, QueryExecutionContext={"Database": DATABASE}, WorkGroup=WORKGROUP,
            ResultReuseConfiguration={"ResultReuseByAgeConfiguration": {"Enabled": True, "MaxAgeInMinutes": 10}},
        )["QueryExecutionId"]
    except athena.exceptions.TooManyRequestsException:
        return None
    except ClientError as e:
        if e.response.get("Error", {}).get("Code") in ("ThrottlingException", "TooManyRequestsException"):
            return None
        raise


class QueryFailed(Exception):
    """An Athena query that failed; its reason is logged, never sent to the browser."""


def wait(qids, until):
    """The queries' results file (s3://...csv) each, once all have finished; None if `until` (a
    time.time()) comes first. A query that failed raises."""
    delay, left = 0.2, dict(qids)
    while True:
        try:
            # One call for all of a page's queries (up to 11), not one each: fewer calls against
            # Athena's per-account API rate when several admins are polling at once.
            got = athena.batch_get_query_execution(QueryExecutionIds=list(left.values()))
        except ClientError as e:
            if e.response.get("Error", {}).get("Code") not in ("ThrottlingException", "TooManyRequestsException"):
                raise
            got = {}  # throttled: look again after the pause
        by_id = {e["QueryExecutionId"]: e for e in got.get("QueryExecutions", [])}
        for name, qid in list(left.items()):
            e = by_id.get(qid)
            if e is None and got.get("UnprocessedQueryExecutionIds"):
                # Left out of the batch (rare): asked on its own, which raises for an id Athena
                # no longer knows (a stale job file), so the page starts afresh.
                e = athena.get_query_execution(QueryExecutionId=qid)["QueryExecution"]
            if e is None:
                continue
            st = e["Status"]
            if st["State"] == "SUCCEEDED":
                left.pop(name)
                qids = {**qids, name: e["ResultConfiguration"]["OutputLocation"]}
            elif st["State"] in ("FAILED", "CANCELLED"):
                raise QueryFailed(st.get("StateChangeReason", st["State"]))
        if not left:
            return qids
        if time.time() + delay > until:
            return None
        time.sleep(delay)
        delay = min(delay * 1.5, 1.0)


def rows(location):
    """A query's answer, read from its results file in one go (GetQueryResults gives 1,000 rows a
    call: 20 seconds for a 20,000 Mac fleet's one row per Mac). Unquoted empty is NULL, as there."""
    bucket, key = location[5:].split("/", 1)
    r = csv.reader(_lines(s3.get_object(Bucket=bucket, Key=key)["Body"]), quoting=csv.QUOTE_NOTNULL)
    cols = next(r, [])
    return [dict(zip(cols, v)) for v in r]


def _lines(body, size=1 << 20):
    """The results file's lines, read and decoded a megabyte at a time, not whole and then copied
    (a big fleet's answer is tens of MB). A quoted value with a line break spans two lines; the
    csv reader joins them, as it would reading a file."""
    dec, rest = codecs.getincrementaldecoder("utf-8")(), ""
    while True:
        chunk = body.read(size)
        text = rest + dec.decode(chunk or b"", final=not chunk)
        if not chunk:
            if text:
                yield text
            return
        parts = text.split("\n")
        rest = parts.pop()
        for part in parts:
            yield part + "\n"


SITE_BUCKET = os.environ.get("SITE_BUCKET", "")
BIG = 1_000_000  # bytes: a reply bigger than this goes by r/


_big = {}  # answer's cache key -> (time, r/ name): a saved answer opened again reuses its file


def reply(code, body, reuse=None):
    """The response. A 200 bigger than BIG goes to the site bucket under r/ (see the module doc);
    `reuse` (the answer's cache key) lets the same saved answer use the file already written: the
    console reads meta from this reply, not from the file, so the file's own meta may be older."""
    hit = _big.get(reuse) if reuse else None
    if code == 200 and hit and time.time() - hit[0] < CACHE_TTL:
        text = json.dumps({"url": "/" + hit[1], "meta": body.get("meta")}, separators=(",", ":"))
    else:
        text = json.dumps(body, separators=(",", ":"))
        if code == 200 and len(text) > BIG and SITE_BUCKET:
            name = f"r/{base64.urlsafe_b64encode(os.urandom(18)).decode()}.json"
            s3.put_object(Bucket=SITE_BUCKET, Key=name, Body=gzip.compress(text.encode(), 6), ContentType="application/json",
                          ContentEncoding="gzip", CacheControl="private, max-age=86400")
            if reuse:
                if len(_big) > 500:
                    _big.clear()
                _big[reuse] = (time.time(), name)
            text = json.dumps({"url": "/" + name, "meta": body.get("meta")}, separators=(",", ":"))
    return {"statusCode": code, "body": text,
            "headers": {"content-type": "application/json", "cache-control": "no-store", "x-content-type-options": "nosniff"}}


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
        if len(body) > 4096:
            return None
        want = base64.urlsafe_b64encode(hmac.new(_secret, body.encode(), hashlib.sha256).digest()).rstrip(b"=").decode()
        if not sig or not hmac.compare_digest(sig.encode(), want.encode()):
            return None
        try:  # signed by us, so well formed; checked anyway
            s = json.loads(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4)))
            x, e = s.get("x", 0), s.get("e")
            return e if isinstance(e, str) and isinstance(x, (int, float)) and x > time.time() else None
        except (ValueError, AttributeError):
            return None
    return None


# ---- Saved answers: whole responses in S3 (cache/, kept a day), and in this Lambda's memory ----
CACHE_TTL = 600
CACHE_PREFIX = "cache/"
# Answers kept in this Lambda's memory, bounded by their size as JSON: at 20,000 Macs one page's
# answer is ~40 MB of JSON and several times that as Python objects, so a count alone (200 such)
# would run the function out of memory. Oldest out first.
MEM_BUDGET = 96_000_000
_mem = {}  # key -> (time, answer, size)


def _mem_put(key, at, out, size):
    _mem.pop(key, None)
    if size > MEM_BUDGET // 2:
        return  # too big to keep here; S3 has it
    while _mem and sum(v[2] for v in _mem.values()) + size > MEM_BUDGET:
        _mem.pop(next(iter(_mem)))  # dicts keep insertion order: the oldest first
    _mem[key] = (at, out, size)


def cache_get(key, ttl):
    hit = _mem.get(key)
    if hit and time.time() - hit[0] < ttl:
        return hit[1]
    try:
        o = s3.get_object(Bucket=BUCKET, Key=key)
        if time.time() - o["LastModified"].timestamp() >= ttl:
            return None
        text = gzip.decompress(o["Body"].read())
        out = json.loads(text)
        _mem_put(key, o["LastModified"].timestamp(), out, len(text))
        return out
    except Exception:  # noqa: BLE001 - not saved yet (or unreadable): ask Athena
        return None


def cache_put(key, out):
    text = json.dumps(out).encode()
    _mem_put(key, time.time(), out, len(text))
    try:
        s3.put_object(Bucket=BUCKET, Key=key, Body=gzip.compress(text, 1),
                      ContentType="application/json", ContentEncoding="gzip")
    except Exception as e:  # noqa: BLE001 - the answer still goes back
        log("cache_put_failed", error=str(e)[:200])


def job_get(key):
    """The queries already started for this answer, if any (started in the last 10 minutes)."""
    try:
        o = s3.get_object(Bucket=BUCKET, Key=key + ".job")
        if time.time() - o["LastModified"].timestamp() < 600:
            return json.loads(o["Body"].read())
    except Exception:  # noqa: BLE001 - none
        pass
    return None


def job_drop(key):
    try:
        s3.delete_object(Bucket=BUCKET, Key=key + ".job")
    except ClientError as e:  # it is ignored after 10 minutes anyway
        log("job_drop_failed", error=str(e)[:200])


# ---- Network diagnostics: "Diagnose my network" checks the Macs upload themselves ----
# netdiag/<SERIAL>/<STAMP>/summary.json, report.txt and (Full checks) capture.pcapng, STAMP the UTC
# start as YYYYMMDDTHHMMSSZ. A Mac writes summary.json last, so a set without it is still arriving
# and is not shown. Read straight from S3 (no Athena): a set is a few files, kept 90 days.
NETDIAG = "netdiag/"
STAMP_OK = re.compile(r"\d{8}T\d{6}Z")
SERIAL_OK = re.compile(r"[A-Z0-9]{6,20}")
ND_FILES = {"report": ("report.txt", "text/plain; charset=utf-8"), "capture": ("capture.pcapng", "application/octet-stream")}
ND_LIST_MAX = 300      # sets in one list (newest first); summaries are read for these only
ND_LIST_PAGES = 60     # 60,000 keys (20,000 sets) at most per listing
_nd_summaries = {}     # key -> summary: a set never changes once its summary is there
ND_KEEP_MAX = 64_000   # bytes: a bigger summary is read each time, not kept (a Mac can write 1 MB ones)
_nd_list = {}          # prefix -> (time, sets): the listing, for ND_LIST_TTL seconds
ND_LIST_TTL = 30
_nd_dir = {"at": 0, "people": {}}


def nd_stamp_time(stamp):
    return datetime.strptime(stamp, "%Y%m%dT%H%M%SZ").replace(tzinfo=timezone.utc)


def nd_sets(serial=None):
    """(serial, stamp, has_capture) of every complete set, newest first. Kept ND_LIST_TTL seconds:
    at 20,000 sets the listing is 60 calls one after another."""
    prefix = NETDIAG + (serial + "/" if serial else "")
    hit = _nd_list.get(prefix)
    if hit and time.time() - hit[0] < ND_LIST_TTL:
        return hit[1]
    seen, cap, token = set(), set(), None
    for _ in range(ND_LIST_PAGES):
        kw = {"Bucket": BUCKET, "Prefix": prefix}
        if token:
            kw["ContinuationToken"] = token
        r = s3.list_objects_v2(**kw)
        for o in r.get("Contents", []):
            parts = o["Key"].split("/")
            if len(parts) != 4 or not SERIAL_OK.fullmatch(parts[1]) or not STAMP_OK.fullmatch(parts[2]):
                continue
            if parts[3] == "summary.json":
                seen.add((parts[1], parts[2]))
            elif parts[3] == "capture.pcapng" and o.get("Size", 0) > 0:
                cap.add((parts[1], parts[2]))
        if not r.get("IsTruncated"):
            break
        token = r["NextContinuationToken"]
    out = sorted(((s, t, (s, t) in cap) for s, t in seen), key=lambda x: x[1], reverse=True)
    if len(_nd_list) > 200:
        _nd_list.clear()
    _nd_list[prefix] = (time.time(), out)
    return out


def nd_summary(serial, stamp):
    """The set's summary.json ({} if missing or unreadable), kept in memory once read."""
    key = f"{NETDIAG}{serial}/{stamp}/summary.json"
    if key in _nd_summaries:
        return _nd_summaries[key]
    try:
        body = s3.get_object(Bucket=BUCKET, Key=key)["Body"].read(1_000_001)
        d = json.loads(body) if len(body) <= 1_000_000 else {}
    except (ClientError, ValueError):
        return {}
    d = d if isinstance(d, dict) else {}
    if len(body) > ND_KEEP_MAX:
        return d  # 5,000 of these kept would be gigabytes: a Mac decides its summary's size
    if len(_nd_summaries) > 5000:
        _nd_summaries.clear()
    _nd_summaries[key] = d
    return d


def nd_people():
    """serial -> person from directory/*.csv (the same file Athena's directory table reads), every 10 minutes."""
    if time.time() - _nd_dir["at"] > 600:
        people = {}
        try:
            for o in s3.list_objects_v2(Bucket=BUCKET, Prefix="directory/").get("Contents", [])[:50]:
                if not o["Key"].endswith(".csv"):
                    continue
                text = s3.get_object(Bucket=BUCKET, Key=o["Key"])["Body"].read().decode("utf-8", "replace")
                for row in csv.DictReader(io.StringIO(text)):
                    s, p = (row.get("serial") or "").strip(), (row.get("person") or "").strip()
                    if s and p:
                        people[s] = p
        except Exception as e:  # noqa: BLE001 - no directory: show the Mac's own name
            log("netdiag_directory_failed", error=str(e)[:200])
        _nd_dir.update(at=time.time(), people=people)
    return _nd_dir["people"]


def nd_text(v, n=300):
    return v[:n] if isinstance(v, str) else None


def nd_row(serial, stamp, has_capture, d, people):
    """A set as one list row: the summary's headline facts, never its full detail."""
    troubles = [t for t in d.get("troubles") or [] if isinstance(t, dict)]
    link = d.get("link") if isinstance(d.get("link"), dict) else {}
    return {"serial": serial, "stamp": stamp, "at": nd_stamp_time(stamp).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "person": people.get(serial), "mac_name": nd_text(d.get("mac_name"), 120),
            "source": d.get("source") if d.get("source") in ("app", "assistant") else None,
            "flavour": d.get("flavour") if d.get("flavour") in ("light", "full") else None,
            "seconds": d.get("seconds") if isinstance(d.get("seconds"), (int, float)) else None,
            # None: the check said nothing about connections (not the same as none in trouble).
            "headline": nd_text(d.get("headline"), 400), "troubles": len(troubles) if isinstance(d.get("troubles"), list) else None,
            "worst": nd_text(troubles[0].get("worst"), 40) if troubles else None,
            "network": nd_text(link.get("network"), 160), "app_version": nd_text(d.get("app_version"), 40),
            # What is in the bucket, not what the summary says: a capture that never arrived is not offered.
            "has_capture": bool(has_capture), "capture_expected": d.get("has_capture") is True,
            "contacts": nd_contacts(d.get("contacts"))}


ND_LISTS = ("botnet", "drop", "compromised", "organisation", "tor")


def nd_contacts(c):
    """Who the Mac talked to during the check (1.0.30 or later), as list facts: None from older Macs."""
    if not isinstance(c, dict):
        return None
    concerns = [x for x in c.get("concerns") or [] if isinstance(x, dict)]
    kinds = set()
    for x in concerns:
        kinds.update(k for k in x.get("lists") or [] if k in ND_LISTS)
        if not x.get("lists"):
            kinds.add("watched")
    n = lambda v: v if isinstance(v, int) and not isinstance(v, bool) else None  # noqa: E731
    return {"addresses": n(c.get("addresses")), "countries": n(c.get("countries_count")), "networks": n(c.get("networks_count")),
            "flagged": len(concerns), "serious": sum(1 for x in concerns if x.get("serious") is True),
            "kinds": sorted(kinds), "top_countries": [nd_text(x.get("name"), 60) for x in (c.get("countries") or [])[:3] if isinstance(x, dict)]}


def netdiag_list(q):
    """GET netdiag?range=30 (every Mac) or netdiag?serial=X: the checks, newest first."""
    serial = q.get("serial")
    if serial is not None and not SERIAL_OK.fullmatch(serial):
        return reply(400, {"error": "serial must be 6-20 capital letters and digits"})
    try:
        days = min(366, max(1, int(q.get("range", "30"))))
    except ValueError:
        days = 30
    since = (datetime.now(timezone.utc) - timedelta(days=days)).strftime("%Y%m%dT%H%M%SZ")
    sets = [x for x in nd_sets(serial) if x[1] >= since]
    total, sets = len(sets), sets[:ND_LIST_MAX if not serial else 100]
    with ThreadPoolExecutor(16) as pool:
        sums = list(pool.map(lambda x: nd_summary(x[0], x[1]), sets))
    people = nd_people()
    # An unreadable summary (not JSON, or empty) is left out: there is nothing to show for it.
    return reply(200, {"checks": [nd_row(s, t, c, d, people) for (s, t, c), d in zip(sets, sums) if d],
                       "meta": {"range": days, "total": total, "shown": len(sets), "serial": serial, "timeZone": TZ,
                                "at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}})


def nd_key(q, name):
    serial, stamp = q.get("serial", ""), q.get("stamp", "")
    if not SERIAL_OK.fullmatch(serial) or not STAMP_OK.fullmatch(stamp):
        return None
    return f"{NETDIAG}{serial}/{stamp}/{name}"


def netdiag_one(q):
    """GET netdiag-one?serial=X&stamp=S: one check in full, its summary and the whole report."""
    key = nd_key(q, "summary.json")
    if not key:
        return reply(400, {"error": "serial and stamp (YYYYMMDDTHHMMSSZ) are required"})
    serial, stamp = q["serial"], q["stamp"]
    d = nd_summary(serial, stamp)
    if not d:
        return reply(404, {"error": "no such check, or it is still uploading"})
    report, cap = None, 0
    try:
        o = s3.get_object(Bucket=BUCKET, Key=nd_key(q, "report.txt"))
        report = o["Body"].read(2_000_001).decode("utf-8", "replace")
        if len(report) > 2_000_000:
            report = report[:2_000_000] + "\n\n[cut here: download the report for the rest]"
    except ClientError:
        pass
    try:
        cap = s3.head_object(Bucket=BUCKET, Key=nd_key(q, "capture.pcapng"))["ContentLength"]
    except ClientError:
        pass
    row = nd_row(serial, stamp, cap > 0, d, nd_people())
    return reply(200, {**row, "summary": d, "report": report, "has_report": report is not None, "capture_bytes": cap or None,
                       "meta": {"timeZone": TZ, "at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}})


_presigner = None


def netdiag_file(q, who=None):
    """GET netdiag-file?serial=X&stamp=S&file=report|capture: a link to download it, good for 5 minutes.
    Signed for the bucket's own region, so it works in opt-in regions (af-south-1) too."""
    global _presigner
    name, ctype = ND_FILES.get(q.get("file", ""), (None, None))
    key = nd_key(q, name) if name else None
    if not key:
        return reply(400, {"error": "serial, stamp and file (report or capture) are required"})
    try:
        size = s3.head_object(Bucket=BUCKET, Key=key)["ContentLength"]
    except ClientError:
        return reply(404, {"error": f"this check has no {name}"})
    if _presigner is None:
        region = os.environ.get("AWS_REGION") or s3.meta.region_name
        _presigner = boto3.client("s3", region_name=region, endpoint_url=f"https://s3.{region}.amazonaws.com",
                                  config=Config(signature_version="s3v4", s3={"addressing_style": "virtual"}))
    fname = f"{q['serial']}-{q['stamp']}-{name}"
    url = _presigner.generate_presigned_url("get_object", ExpiresIn=300, Params={
        "Bucket": BUCKET, "Key": key, "ResponseContentType": ctype,
        "ResponseContentDisposition": f'attachment; filename="{fname}"'})
    log("netdiag_download", key=key, by=who)
    return reply(200, {"url": url, "file": fname, "bytes": size, "expires_in": 300})


_req = {"id": None}


def log(event, **kw):
    """One JSON line per event, with the request id (the same id is in the error the browser sees)."""
    print(json.dumps({"event": event, "request_id": _req["id"], **kw}, default=str, separators=(",", ":")))


def failed(path, e):
    """A 500 that says what to try, never the exception itself: Athena's reasons name the bucket,
    tables and SQL. The details go to the log under the request id shown."""
    reason = str(e)
    log("error", route=path, kind=type(e).__name__, error=reason[:2000])
    if "Bytes scanned limit" in reason:
        msg = "This page reads more than a query may (10 GB). Try a shorter period."
    elif "exhausted resources" in reason.lower():
        msg = "Athena ran out of memory for this page. Try a shorter period."
    else:
        msg = "Something went wrong on the server. Try again; if it keeps happening, give IT this reference."
    return reply(500, {"error": f"{msg} (ref {_req['id'] or 'local'})"})


def handler(event, context):
    """Signs in, answers, and logs one line per request: route, status, time, who."""
    t0 = time.time()
    _req["id"] = getattr(context, "aws_request_id", None)
    event = event if isinstance(event, dict) else {}
    path = str(event.get("rawPath", "")).rstrip("/").rsplit("/", 1)[-1][:40]
    who, res = None, None
    try:
        who = signed_in(event)
        res = route(event, context, who, path) if who else reply(401, {"error": "signed out"})
    except Exception as e:  # noqa: BLE001 - a clean JSON error, whatever went wrong
        res = failed(path, e)
    q = event.get("queryStringParameters") or {}
    log("request", route=path, method=event.get("requestContext", {}).get("http", {}).get("method"),
        status=res["statusCode"], ms=int((time.time() - t0) * 1000), user=who,
        params={k: str(v)[:40] for k, v in list(q.items())[:8]}, bytes=len(res.get("body") or ""))
    return res


def route(event, context, who, path):
    method = event.get("requestContext", {}).get("http", {}).get("method", "GET")
    if path == "security-tools":
        return save_tools(event) if method == "POST" else reply(200, {"custom": custom_tools()})
    if method != "GET":
        return reply(405, {"error": "GET only"})
    q = event.get("queryStringParameters") or {}
    if path.startswith("netdiag"):
        try:
            if path == "netdiag":
                return netdiag_list(q)
            if path == "netdiag-one":
                return netdiag_one(q)
            if path == "netdiag-file":
                return netdiag_file(q, who)
            return reply(404, {"error": "unknown"})
        except Exception as e:  # noqa: BLE001 - a clean JSON error; the details go to the log
            return failed(path, e)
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
    elif path == "isp":
        queries = q_isp(days)
    elif path == "isp-now":
        queries = q_isp_now(60)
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
    ttl = 120 if path in ("urgent", "isp-now") else CACHE_TTL
    key = CACHE_PREFIX + hashlib.sha256(json.dumps(queries, sort_keys=True).encode()).hexdigest() + ".json.gz"
    out = cache_get(key, ttl)
    if out is None:
        # Wait while there is time to read and send the answer too (API Gateway gives up at 30 s).
        until = time.time() + min(20, (context.get_remaining_time_in_millis() / 1000 - 8) if context else 20)
        try:
            qids = job_get(key) or {}
            todo = [n for n in queries if not qids.get(n)]
            if todo:
                with ThreadPoolExecutor(len(todo)) as pool:
                    qids.update(zip(todo, pool.map(start, (queries[n] for n in todo))))
                s3.put_object(Bucket=BUCKET, Key=key + ".job", Body=json.dumps(qids).encode(), ContentType="application/json")
                if not all(qids.values()):  # Athena busy: start the rest when the console asks again
                    return reply(202, {"pending": True})
            done = wait(qids, until)
            # Not done yet, or done too late to read a big answer (40,000 rows at 20,000 Macs) in
            # the time left: the console asks again, and the next call reads it with time to spare.
            if done is None or (context and context.get_remaining_time_in_millis() < 15_000):
                return reply(202, {"pending": True})
            with ThreadPoolExecutor(len(done)) as pool:
                out = dict(zip(done, pool.map(rows, done.values())))
        except Exception as e:  # noqa: BLE001 - a clean JSON error; the next ask starts the queries afresh
            job_drop(key)
            return failed(path, e)
        cache_put(key, out)
        job_drop(key)
    if path == "security":
        out["custom"] = custom
    out["meta"] = {"days": days, "by": by, "timeZone": TZ, "seconds": round(time.time() - started, 1),
                   "at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
    return reply(200, out, reuse=key)
