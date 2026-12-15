"""Merge job: every 5 minutes, joins the Macs' small uploads into one file per 10 minutes.

Reads   raw/YYYY-MM-DD/HHMM/SERIAL.json.gz   (one per send, one JSON report a line, gzipped)
Writes  merged/dt=YYYY-MM-DD/HHMM-fleet.json.gz  (real Macs)
        merged/dt=YYYY-MM-DD/HHMM-test.json.gz   (made-up Macs, IDs starting ZZTEST, so they can be deleted)

Athena reads merged/. Each window is rebuilt from raw/ when anything in it is newer than the
merged file, so running twice is harmless and a late upload is picked up on the next run.

Checks, because a Mac can write anything into its own file:
  - the device ID is always the file name (the name IAM let it write), never what the file says,
    except that a Mac set to MetricsAnonymous says ANON + 16 hex digits and that replaces its
    serial, so the serial never reaches merged/ (or the console). It can only ever be an ANON ID.
  - files over 2 MB, lines that are not JSON objects and unknown schemas are skipped
  - only the report fields the console knows are kept

Run by hand for a range (made-up data, or catching up):
    {"from": "2026-12-10T00:00:00Z", "to": "2026-12-13T23:59:00Z"}

Compaction, after merging: each finished day (UTC) is rewritten from merged/ into pq/ as Parquet,
sorted by Mac, with each report's network summary and score worked out once (see SCORED, kept in
step with scored() in api.py). Athena then reads only the columns a query needs, and the console's
queries skip the network unnest. A day is finished once the scheduled merge can no longer touch it
(it looks back 70 minutes); a day merged again by hand is marked dirty and compacted again.
    pq/dt=YYYY-MM-DD/g=fleet|test/*.parquet     pq/state.json {"through": day, "dirty": [days]}
Run by hand: {"compact": ["2026-12-10", ...]} or {"compact_all": true} to (re)build every day.
"""
import gzip
import json
import os
import re
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

import time

import boto3
from botocore.config import Config

s3 = boto3.client("s3", config=Config(max_pool_connections=32, retries={"mode": "standard"}))
BUCKET = os.environ["BUCKET"]
MAX_FILE = 2_000_000
SERIAL = re.compile(r"^[A-Z0-9]{6,20}$")
ANON = re.compile(r"^ANON[0-9A-F]{16}$")
FIELDS = {"schema", "device", "from", "to", "awakeMinutes", "cpu", "memory", "gpu", "power",
          "network", "storage", "apps", "crashes", "starts", "away"}
WINDOW = timedelta(minutes=10)
WORKGROUP = os.environ.get("WORKGROUP")
DATABASE = os.environ.get("DATABASE")
athena = boto3.client("athena")
STATE = "pq/state.json"


def floor(t):
    return t.replace(second=0, microsecond=0) - timedelta(minutes=t.minute % 10)


def raw_objects(w):
    for m in range(10):
        t = w + timedelta(minutes=m)
        token = None
        while True:
            kw = {"Bucket": BUCKET, "Prefix": f"raw/{t:%Y-%m-%d}/{t:%H%M}/"}
            if token:
                kw["ContinuationToken"] = token
            r = s3.list_objects_v2(**kw)
            yield from r.get("Contents", [])
            if not r.get("IsTruncated"):
                break
            token = r["NextContinuationToken"]


def merged_key(w, group):
    return f"merged/dt={w:%Y-%m-%d}/{w:%H%M}-{group}.json.gz"


def merged_time(w):
    newest = None
    for g in ("fleet", "test"):
        try:
            t = s3.head_object(Bucket=BUCKET, Key=merged_key(w, g))["LastModified"]
            newest = t if newest is None else max(newest, t)
        except s3.exceptions.ClientError:
            pass
    return newest


def clean(line, serial):
    try:
        d = json.loads(line)
    except ValueError:
        return None
    if not isinstance(d, dict) or d.get("schema") not in (1, 2) or not isinstance(d.get("device"), dict):
        return None
    d = {k: v for k, v in d.items() if k in FIELDS}
    said = d["device"].get("id")
    device = said if isinstance(said, str) and ANON.match(said) else serial
    d["device"]["id"] = device
    d["serial"] = device
    return d


def merge(w, objects):
    out = {"fleet": [], "test": []}
    seen = set()
    skipped = 0

    def fetch(o):
        serial = o["Key"].rsplit("/", 1)[1].removesuffix(".json.gz")
        if o["Size"] > MAX_FILE or not SERIAL.match(serial):
            return serial, None
        try:
            return serial, gzip.decompress(s3.get_object(Bucket=BUCKET, Key=o["Key"])["Body"].read())
        except (OSError, EOFError):
            return serial, None

    with ThreadPoolExecutor(32) as pool:
        bodies = list(pool.map(fetch, objects))
    for serial, body in bodies:
        if body is None:
            skipped += 1
            continue
        for line in body.splitlines():
            d = clean(line, serial)
            if d is None:
                skipped += 1
                continue
            # A send retried after a lost reply arrives twice; keep one.
            if (d["serial"], d.get("from")) in seen:
                continue
            seen.add((d["serial"], d.get("from")))
            out["test" if serial.startswith("ZZTEST") else "fleet"].append(json.dumps(d, separators=(",", ":")))
    for g, lines in out.items():
        key = merged_key(w, g)
        if lines:
            s3.put_object(Bucket=BUCKET, Key=key, Body=gzip.compress(("\n".join(lines) + "\n").encode(), mtime=0),
                          ContentType="application/x-ndjson", ContentEncoding="gzip")
        else:
            s3.delete_object(Bucket=BUCKET, Key=key)
    return {g: len(v) for g, v in out.items()} | {"skipped": skipped}


def run(w, force=False):
    objects = list(raw_objects(w))
    if not objects:
        return None
    done = merged_time(w)
    if not force and done and max(o["LastModified"] for o in objects) <= done:
        return None
    return merge(w, objects)


# ---- Compaction: merged/ (JSON, 10-minute files) -> pq/ (Parquet, a day a file) ----

SCORED = """
WITH r0 AS (
  SELECT r.schema, r.serial, r.device, r.start_time, r.end_time, r.awakeminutes, r.cpu, r.memory, r.gpu, r.power, r.network,
         r.storage, r.apps, r.crashes, r.starts, r.away, from_iso8601_timestamp(r.start_time) ts,
         coalesce(r.starts.count, 0) / (greatest(r.awakeminutes, 0.5) * 60) rate
  FROM reports r WHERE r.dt = '{day}' AND {group}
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
)
SELECT schema, serial, device, start_time, end_time, awakeminutes, cpu, memory, gpu, power, network, storage, apps, crashes,
  starts, away, CAST(ts AS timestamp) ts, rate, lat, loss, lan, lanloss, dns, dnsfail, rssi, down, up, link, vpn,
  p_mem, p_cpu, p_heat, p_wifi, p_lan, p_net, p_dns,
  greatest(0, 100 - p_mem - p_cpu - p_heat - p_wifi - p_lan - p_net - p_dns) score
FROM f0 ORDER BY serial, ts"""


def athena_run(sql):
    qid = athena.start_query_execution(QueryString=sql, QueryExecutionContext={"Database": DATABASE},
                                       WorkGroup=WORKGROUP)["QueryExecutionId"]
    delay = 0.5
    while True:
        st = athena.get_query_execution(QueryExecutionId=qid)["QueryExecution"]["Status"]
        if st["State"] == "SUCCEEDED":
            return
        if st["State"] in ("FAILED", "CANCELLED"):
            raise RuntimeError(st.get("StateChangeReason", st["State"]))
        time.sleep(delay)
        delay = min(delay * 1.5, 3)


def keys(prefix):
    out, token = [], None
    while True:
        kw = {"Bucket": BUCKET, "Prefix": prefix}
        if token:
            kw["ContinuationToken"] = token
        r = s3.list_objects_v2(**kw)
        out += [o["Key"] for o in r.get("Contents", [])]
        if not r.get("IsTruncated"):
            return out
        token = r["NextContinuationToken"]


def delete(ks):
    for i in range(0, len(ks), 1000):
        s3.delete_objects(Bucket=BUCKET, Delete={"Objects": [{"Key": k} for k in ks[i:i + 1000]], "Quiet": True})


def compact_day(day):
    """One day into pq/: written to a fresh folder first, then moved into place, so a query never
    sees the day half there for longer than the move takes."""
    run_id = f"{int(time.time())}"

    def one(g):
        tmp = f"pqtmp/{run_id}/dt={day}/g={g}/"
        group = "r.serial LIKE 'ZZTEST%'" if g == "test" else "r.serial NOT LIKE 'ZZTEST%'"
        athena_run(f"UNLOAD ({SCORED.format(day=day, group=group)}) TO 's3://{BUCKET}/{tmp}' "
                   "WITH (format = 'PARQUET', compression = 'SNAPPY')")
        new, dest = keys(tmp), f"pq/dt={day}/g={g}/"
        old = keys(dest)
        for k in new:
            s3.copy_object(Bucket=BUCKET, Key=dest + k.rsplit("/", 1)[1], CopySource={"Bucket": BUCKET, "Key": k})
        delete([k for k in old if dest + k.rsplit("/", 1)[1] not in {dest + n.rsplit("/", 1)[1] for n in new}] + new)
        return len(new)

    with ThreadPoolExecutor(2) as pool:
        return dict(zip(("fleet", "test"), pool.map(one, ("fleet", "test"))))


def load_state():
    try:
        return json.loads(s3.get_object(Bucket=BUCKET, Key=STATE)["Body"].read())
    except s3.exceptions.ClientError:
        return {}


def save_state(st):
    st["dirty"] = sorted(set(st.get("dirty", [])))
    s3.put_object(Bucket=BUCKET, Key=STATE, Body=json.dumps(st).encode(), ContentType="application/json")


def merged_days():
    days, token = [], None
    while True:
        kw = {"Bucket": BUCKET, "Prefix": "merged/", "Delimiter": "/"}
        if token:
            kw["ContinuationToken"] = token
        r = s3.list_objects_v2(**kw)
        days += [p["Prefix"].split("dt=")[1].rstrip("/") for p in r.get("CommonPrefixes", [])]
        if not r.get("IsTruncated"):
            return sorted(days)
        token = r["NextContinuationToken"]


def compact(context, only=None):
    """Compact what is due, oldest first, while there is time: dirty days, then each finished day
    after `through`. `only` (by hand) compacts just those days."""
    if not WORKGROUP:
        return {}
    st = load_state()
    finished = (datetime.now(timezone.utc) - timedelta(minutes=80)).date() - timedelta(days=1)
    if only is not None:
        todo = sorted(only)
    else:
        through = st.get("through")
        days = [d for d in merged_days() if "2026-01-01" <= d <= finished.isoformat()]
        todo = sorted(set(st.get("dirty", [])) & set(days)) + [d for d in days if not through or d > through]
    done = {}
    for day in todo:
        if context and context.get_remaining_time_in_millis() < 60_000:
            break
        done[day] = compact_day(day)
        st = load_state()
        st["dirty"] = [d for d in st.get("dirty", []) if d != day]
        # through only moves forward over an unbroken run of compacted days.
        if only is None and day > st.get("through", ""):
            st["through"] = day
        save_state(st)
    return done


def mark_dirty(days):
    st = load_state()
    through = st.get("through")
    st["dirty"] = st.get("dirty", []) + [d for d in days if through and d <= through]
    save_state(st)


def handler(event, context):
    event = event or {}
    results = {}
    if "compact" in event or event.get("compact_all"):
        return compact(context, only=[d for d in merged_days() if d >= "2026-01-01"] if event.get("compact_all") else event["compact"])
    if "from" in event:
        w = floor(datetime.fromisoformat(event["from"].replace("Z", "+00:00")))
        end = datetime.fromisoformat(event["to"].replace("Z", "+00:00"))
        while w <= end:
            if context and context.get_remaining_time_in_millis() < 20_000:
                results["stopped"] = f"{w:%Y-%m-%dT%H:%MZ}"  # run again from here
                break
            r = run(w, force=True)
            if r:
                results[f"{w:%Y-%m-%dT%H:%MZ}"] = r
            w += WINDOW
        mark_dirty(sorted({k[:10] for k in results if k != "stopped"}))
        return results
    # Scheduled every 5 minutes: the window now filling (so the console is at most ~7 minutes
    # behind) and the hour before it, rebuilt only where something new arrived.
    last = floor(datetime.now(timezone.utc))
    for i in range(7):
        w = last - i * WINDOW
        r = run(w)
        if r:
            results[f"{w:%Y-%m-%dT%H:%MZ}"] = r
    try:
        results["compacted"] = compact(context)
    except Exception as e:  # noqa: BLE001 - the merge is done; compaction tries again next run
        results["compact_error"] = str(e)[:300]
    print(json.dumps(results))
    return results
