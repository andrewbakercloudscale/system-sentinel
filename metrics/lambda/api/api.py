"""Console API: fixed Athena queries over merged/, behind the Cognito sign-in.

GET /api/fleet?days=7              one row per Mac, this period and the one before (for "what changed")
GET /api/heat?days=7&by=office     experience by office (or department) and hour
GET /api/network?days=7&by=office  Zscaler vs direct, Wi-Fi vs wired, per office
GET /api/apps?days=7               apps (overall and per version) and crashes across the fleet
GET /api/dims?days=7               the fleet by Mac model, macOS version and app version
GET /api/impact?app=X&days=7       one app by version and hour: the effect of a rollout
GET /api/device?serial=X&days=7    one Mac: timeline, apps, crashes, time away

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
WORKGROUP = os.environ["WORKGROUP"]
DATABASE = os.environ["DATABASE"]
TZ = os.environ.get("TIME_ZONE", "UTC")
if not re.fullmatch(r"[A-Za-z_]+(/[A-Za-z_+-]+)*", TZ):
    TZ = "UTC"
CAUSES = ["mem", "cpu", "heat", "wifi", "lan", "net", "dns"]


def base(days, serial=None, both=False):
    """CTEs b (reports + directory) and s (b + network per report + the score's parts)."""
    now = datetime.now(timezone.utc)
    since = now - timedelta(days=days * (2 if both else 1))
    d0 = (since - timedelta(days=1)).strftime("%Y-%m-%d")
    d1 = (now + timedelta(days=1)).strftime("%Y-%m-%d")
    where = f"AND r.serial = '{serial}'" if serial else ""
    return f"""
WITH dir AS (
  SELECT serial, max(person) person, max(department) department, max(office) office FROM directory GROUP BY serial
), b AS (
  SELECT r.serial, r.device, r.awakeminutes aw, r.cpu, r.memory, r.gpu, r.power, r.network, r.storage, r.apps,
         r.crashes, r.away, from_iso8601_timestamp(r.start_time) ts,
         coalesce(nullif(d.person, ''), r.serial) person,
         coalesce(nullif(d.department, ''), 'Unassigned') department,
         coalesce(nullif(d.office, ''), 'Unassigned') office
  FROM reports r LEFT JOIN dir d ON d.serial = r.serial
  WHERE r.dt BETWEEN '{d0}' AND '{d1}' {where}
    AND from_iso8601_timestamp(r.start_time) >= from_iso8601_timestamp('{since:%Y-%m-%dT%H:%M:%SZ}')
), net AS (
  SELECT serial, ts, avg(n.internetms) lat, avg(n.internetloss) loss, avg(n.routerms) lan, avg(n.routerloss) lanloss,
         avg(n.dnsms) dns, count_if(n.dnsfailed) dnsfail, avg(IF(n.link = 'wifi', n.rssi)) rssi,
         avg(n.downmbps) down, avg(n.upmbps) up, max_by(n.link, n.m) link, max_by(n.vpn, n.m) vpn
  FROM b CROSS JOIN UNNEST(b.network) AS t(n) GROUP BY serial, ts
), p AS (
  SELECT b.*, net.lat, net.loss, net.lan, net.lanloss, net.dns, net.dnsfail, net.rssi, net.down, net.up, net.link, net.vpn,
    least(40, 40 * coalesce(b.memory.criticalminutes, 0) / greatest(b.aw, 0.5) + coalesce(b.memory.swapinmb, 0) / 15) p_mem,
    IF(b.cpu.p95 > 85, least(20, (b.cpu.p95 - 85) * 1.5), 0) p_cpu,
    least(10, 5 * coalesce(b.power.hotminutes, 0)) p_heat,
    IF(net.rssi < -70, least(20, (-70 - net.rssi) * 1.5), 0) p_wifi,
    least(25, greatest(0, coalesce(net.lan, 0) - 15) / 3 + coalesce(net.lanloss, 0) * 5) p_lan,
    least(35, greatest(0, coalesce(net.lat, 0) - coalesce(net.lan, 0) - 80) / 6 + coalesce(net.loss, 0) * 6
              + IF(net.down < 2, 8, 0)) p_net,
    least(15, coalesce(net.dnsfail, 0) * 7.5 + greatest(0, coalesce(net.dns, 0) - 100) / 20) p_dns
  FROM b LEFT JOIN net ON net.serial = b.serial AND net.ts = b.ts
), s AS (
  SELECT p.*, greatest(0, 100 - p_mem - p_cpu - p_heat - p_wifi - p_lan - p_net - p_dns) score FROM p
)"""


PARTS = ", ".join(f"avg(p_{c}) p_{c}" for c in CAUSES)


def q_fleet(days):
    since = (datetime.now(timezone.utc) - timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%SZ")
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
  count_if(rssi < -70) * 100.0 / greatest(count(rssi), 1) weak_pct, sum(dnsfail) dnsfail, approx_percentile(lan, 0.5) lan,
  sum(memory.warningminutes) warn_min, max_by(storage.scan.fulldiskaccess, IF(storage.scan IS NULL, NULL, ts)) fda
FROM s GROUP BY 1, 2""",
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
    return {"paths": base(days) + f"""
SELECT {by} grp, coalesce(n.vpn, 'Direct') path, n.link link, count(*) minutes, count(DISTINCT serial) macs,
  approx_percentile(n.internetms, 0.5) lat, approx_percentile(n.internetms, 0.95) lat95,
  approx_percentile(n.routerms, 0.5) lan, avg(n.internetloss) loss, approx_percentile(n.downmbps, 0.5) down,
  approx_percentile(n.upmbps, 0.5) up, approx_percentile(n.dnsms, 0.5) dns, count_if(n.dnsfailed) dnsfail,
  approx_percentile(n.rssi, 0.5) rssi, count_if(n.rssi < -70) * 100.0 / count(*) weak_pct,
  approx_percentile(n.band, 0.5) band, avg(n.resentpercent) resent
FROM b CROSS JOIN UNNEST(b.network) AS t(n) GROUP BY 1, 2, 3"""}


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
, a AS (SELECT s.*, coalesce(x.version, '') version, x.cpuavg appcpu, x.memorymaxmb appmem
          FROM s CROSS JOIN UNNEST(s.apps) AS t(x) WHERE x.name = '{app}')
SELECT version, date_format(at_timezone(ts, '{TZ}'), '%Y-%m-%d %H') h, {FLEETCOLS},
  avg(appcpu) appcpu, approx_percentile(appmem, 0.5) appmem
FROM a GROUP BY 1, 2""",
        "first": b + f"""
, a AS (SELECT s.serial, s.ts, coalesce(x.version, '') version FROM s CROSS JOIN UNNEST(s.apps) AS t(x) WHERE x.name = '{app}')
SELECT version, to_iso8601(min(ts)) first_seen, count(DISTINCT serial) macs FROM a GROUP BY 1""",
    }


def q_device(serial, days):
    b = base(days, serial=serial)
    step = 3600 if days > 2 else 600
    return {
        "info": b + """
SELECT max_by(person, ts) person, max_by(department, ts) department, max_by(office, ts) office,
  max_by(json_format(CAST(device AS JSON)), ts) device, to_iso8601(max(ts)) last_seen, to_iso8601(min(ts)) first_seen,
  max_by(json_format(CAST(storage AS JSON)), ts) storage,
  max_by(json_format(CAST(storage.scan AS JSON)), ts) FILTER (WHERE storage.scan IS NOT NULL) scan,
  max_by(power.batteryhealth, ts) battery, max_by(power.cycles, ts) cycles, avg(score) score, """ + PARTS + """
FROM s""",
        "timeline": b + f"""
SELECT to_iso8601(from_unixtime(floor(to_unixtime(ts) / {step}) * {step})) t, count(*) reports, sum(aw) awake,
  avg(score) score, {PARTS}, avg(cpu.avg) cpu, max(cpu.max) cpumax, avg(memory.usedpercent.avg) mem,
  sum(memory.swapinmb) swapin, avg(gpu.avg) gpu, avg(power.watts.avg) watts, min(power.batteryend) battery,
  approx_percentile(lat, 0.5) lat, avg(lan) lan, avg(loss) loss, avg(down) down, avg(rssi) rssi,
  max_by(link, ts) link, max_by(vpn, ts) vpn, max_by(storage.freegb, ts) free_gb
FROM s GROUP BY 1 ORDER BY 1""",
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
    }


def run(sql):
    qid = athena.start_query_execution(
        QueryString=sql, QueryExecutionContext={"Database": DATABASE}, WorkGroup=WORKGROUP,
        ResultReuseConfiguration={"ResultReuseByAgeConfiguration": {"Enabled": True, "MaxAgeInMinutes": 5}},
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


def handler(event, context):
    if not signed_in(event):
        return reply(401, {"error": "signed out"})
    path = event.get("rawPath", "").rstrip("/").rsplit("/", 1)[-1]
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
    elif path == "device":
        serial = q.get("serial", "")
        if not re.fullmatch(r"[A-Z0-9]{6,20}", serial):
            return reply(400, {"error": "serial must be 6-20 capital letters and digits"})
        queries = q_device(serial, days)
    else:
        return reply(404, {"error": "unknown"})
    started = time.time()
    try:
        with ThreadPoolExecutor(len(queries)) as pool:
            out = dict(zip(queries, pool.map(run, queries.values())))
    except Exception as e:  # noqa: BLE001 - shown to the signed-in admin as is
        print(json.dumps({"path": path, "error": str(e)}))
        return reply(500, {"error": str(e)})
    out["meta"] = {"days": days, "by": by, "timeZone": TZ, "seconds": round(time.time() - started, 1),
                   "at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
    return reply(200, out)
