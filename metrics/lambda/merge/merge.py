"""Merge job: every 5 minutes, joins the Macs' small uploads into one file per minute.

Reads   raw/YYYY-MM-DD/HHMM/SERIAL.json.gz    (one per send, one JSON report a line, gzipped)
Writes  merged/dt=YYYY-MM-DD/HHMMm-fleet.json.gz  (real Macs)
        merged/dt=YYYY-MM-DD/HHMMm-test.json.gz   (made-up Macs, IDs starting ZZTEST, so they can be deleted)

Athena reads merged/. Each minute's folder is rebuilt from raw/ when anything in it is newer than
its merged file, so running twice is harmless and a late upload is picked up on the next run.
Each minute is merged by its own invocation of this function (the run that found them waits for
them), so a big fleet is merged side by side: 20,000 Macs send about 10,000 files a minute.
Before 1 minute files there were 10 minute ones (HHMM-fleet.json.gz, HHMM a multiple of 10); a
minute rebuilt in a window that still has one replaces it (all ten minutes are then merged anew).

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
(it looks back 70 to 79 minutes); a day merged again by hand is marked dirty and compacted again.
Until its day is, each finished hour goes into pq/ on its own (hHH-*.parquet beside where the day
will be; the day's compaction replaces them), so the console reads only the last hour or two as
JSON: at 20,000 Macs a day of JSON is 4-5 GB, read again by every query on every page.
    pq/dt=YYYY-MM-DD/g=fleet|test/*.parquet
    pq/state.json {"through": day, "dirty": [days], "hours": "YYYY-MM-DDTHH" (the last hour in pq/),
                   "rolled": company day, "reroll": [company days]}
Then each company day (TIME_ZONE) whose UTC days are both compacted is rolled up (rollup.py): a row
per Mac, and per Mac a row per app, starter and crash, into roll/mac/ and roll/app/. Pages looking
back weeks or months read those: at 20,000 Macs they are about 700 times smaller than the reports.
A day compacted again is rolled up again.
Run by hand: {"compact": ["2026-12-10", ...]} or {"compact_all": true} to (re)build every day.
"""
import gzip
import json
import os
import re
import tempfile
import zlib
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

import time

import boto3
import rollup
from botocore.config import Config
from botocore.exceptions import ClientError, ParamValidationError

s3 = boto3.client("s3", config=Config(max_pool_connections=64, retries={"mode": "standard"}))
BUCKET = os.environ["BUCKET"]
MAX_FILE = 2_000_000
# What one upload may unpack to. A real one is 30 reports at most (about 100 KB); gzip packs up to
# about 1000:1, so without a cap one Mac's 2 MB file could unpack to 2 GB and stop the merge of
# every Mac's minute (64 are read at once).
MAX_UNZIPPED = 16_000_000
CHUNK = 5000  # uploads read at a time
SERIAL = re.compile(r"^[A-Z0-9]{6,20}$")
ANON = re.compile(r"^ANON[0-9A-F]{16}$")
FIELDS = {"schema", "device", "from", "to", "awakeMinutes", "cpu", "memory", "gpu", "power",
          "network", "storage", "apps", "crashes", "starts", "away"}
MINUTE = timedelta(minutes=1)
HOUR = timedelta(hours=1)
LOOKBACK = 70  # minutes the scheduled run checks for new uploads (late clocks, a missed run)
PARALLEL = 10  # minutes merged at once
WORKGROUP = os.environ.get("WORKGROUP")
DATABASE = os.environ.get("DATABASE")
athena = boto3.client("athena", config=Config(retries={"mode": "standard", "max_attempts": 6}))
STATE = "pq/state.json"
TMP = "pqtmp/"  # UNLOAD writes here first
ROLL = "roll/"  # the daily rollups (rollup.py): roll/mac/dt=.../g=.../ and roll/app/...
MERGED_URL = f"s3://{BUCKET}/merged/"  # the reports table's location


_req = {"id": None}


def log(event, **kw):
    """One JSON line per event, with the invocation's request id (CloudWatch Logs Insights can filter on it)."""
    print(json.dumps({"event": event, "request_id": _req["id"], **kw}, default=str, separators=(",", ":")))


# Compaction, rollups and the hourly files are rewritten by one run at a time. Two scheduled runs
# can overlap (a run may take longer than 5 minutes at 20,000 Macs) and both would compact the same
# day: each moves its own Parquet files in before deleting the files from before, so the day would
# be in pq/ twice. A lock in S3 (a conditional write) keeps the second run out.
LOCK = "pq/maintenance.lock"
LEASE = 960  # seconds: longer than the function's 900 s timeout, so an older lock is a dead run's


def take_lock():
    """True if this run now holds the lock (or S3 conditional writes are unavailable to this SDK)."""
    body = json.dumps({"request_id": _req["id"], "at": time.time()}).encode()
    try:
        s3.put_object(Bucket=BUCKET, Key=LOCK, Body=body, IfNoneMatch="*")
        return True
    except ParamValidationError:
        log("lock_unsupported")  # boto3 older than conditional writes: go on as before, unlocked
        return True
    except ClientError as e:
        if e.response.get("Error", {}).get("Code") not in ("PreconditionFailed", "ConditionalRequestConflict", "412"):
            raise
    try:
        h = s3.head_object(Bucket=BUCKET, Key=LOCK)
    except ClientError:
        return False  # released this moment: the next run does it
    if time.time() - h["LastModified"].timestamp() < LEASE:
        return False
    try:  # a run that died holding it: take it over, unless another run just did
        s3.put_object(Bucket=BUCKET, Key=LOCK, Body=body, IfMatch=h["ETag"])
        log("lock_taken_over", age=int(time.time() - h["LastModified"].timestamp()))
        return True
    except (ClientError, ParamValidationError):
        return False


def drop_lock():
    try:
        s3.delete_object(Bucket=BUCKET, Key=LOCK)
    except ClientError as e:  # it expires after LEASE anyway
        log("lock_release_failed", error=str(e)[:200])


def floor(t, minutes=1):
    return t.replace(second=0, microsecond=0) - timedelta(minutes=t.minute % minutes)


def listing(prefix):
    out, token = [], None
    while True:
        kw = {"Bucket": BUCKET, "Prefix": prefix}
        if token:
            kw["ContinuationToken"] = token
        r = s3.list_objects_v2(**kw)
        out += r.get("Contents", [])
        if not r.get("IsTruncated"):
            return out
        token = r["NextContinuationToken"]


def raw_objects(m):
    return listing(f"raw/{m:%Y-%m-%d}/{m:%H%M}/")


def merged_key(m, group):
    return f"merged/dt={m:%Y-%m-%d}/{m:%H%M}m-{group}.json.gz"


def old_keys(m):
    """The 10 minute files from before (merged/dt=.../HHMM-fleet.json.gz) of m's window."""
    w = floor(m, 10)
    return [f"merged/dt={w:%Y-%m-%d}/{w:%H%M}-{g}.json.gz" for g in ("fleet", "test")]


def gunzip(data, limit=MAX_UNZIPPED):
    """gzip.decompress (members one after another, too), but None past `limit` bytes or if broken."""
    out, size = [], 0
    while data:
        z = zlib.decompressobj(wbits=31)
        try:
            chunk = z.decompress(data, limit - size + 1)
        except zlib.error:
            return None
        size += len(chunk)
        if size > limit or z.unconsumed_tail:
            return None
        if not z.eof:
            return None  # cut short
        out.append(chunk)
        data = z.unused_data.lstrip(b"\0")  # gzip allows zero padding between members
    return b"".join(out)


def clean(line, serial):
    try:
        d = json.loads(line)
    except ValueError:
        return None
    if not isinstance(d, dict) or d.get("schema") not in (1, 2) or not isinstance(d.get("device"), dict):
        return None
    if not isinstance(d.get("from"), str):  # the duplicate check below uses it as a key
        return None
    d = {k: v for k, v in d.items() if k in FIELDS}
    said = d["device"].get("id")
    device = said if isinstance(said, str) and ANON.match(said) else serial
    d["device"]["id"] = device
    d["serial"] = device
    return d


def merge(w, objects, listed=None):
    """Streamed, so memory stays flat however many Macs there are: the uploads are read a chunk at a
    time and each line goes straight into a gzip file in /tmp, uploaded at the end."""
    counts, files, seen, skipped = {"fleet": 0, "test": 0}, {}, set(), 0

    def fetch(o):
        serial = o["Key"].rsplit("/", 1)[1].removesuffix(".json.gz")
        if o["Size"] > MAX_FILE or not SERIAL.match(serial):
            return serial, None
        try:
            return serial, gunzip(s3.get_object(Bucket=BUCKET, Key=o["Key"])["Body"].read(MAX_FILE + 1))
        except ClientError as e:
            if e.response.get("Error", {}).get("Code") in ("NoSuchKey", "404"):
                return serial, None  # gone since the listing (the raw/ lifecycle rule)
            raise

    def out(g):
        if g not in files:
            f = tempfile.TemporaryFile(dir="/tmp")
            files[g] = (f, gzip.GzipFile(fileobj=f, mode="wb", mtime=0))
        return files[g][1]

    try:
        with ThreadPoolExecutor(64) as pool:
            for i in range(0, len(objects), CHUNK):
                for serial, body in pool.map(fetch, objects[i:i + CHUNK]):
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
                        g = "test" if serial.startswith("ZZTEST") else "fleet"
                        out(g).write((json.dumps(d, separators=(",", ":")) + "\n").encode())
                        counts[g] += 1
        for g in counts:
            key = merged_key(w, g)
            if g in files:
                f, z = files[g]
                z.close()
                f.seek(0)
                extra = {"ContentType": "application/x-ndjson", "ContentEncoding": "gzip"}
                if listed:
                    extra["Metadata"] = {"listed": listed}
                s3.upload_fileobj(f, BUCKET, key, ExtraArgs=extra)
            else:
                s3.delete_object(Bucket=BUCKET, Key=key)
    finally:
        for f, _ in files.values():
            f.close()
    return counts | {"skipped": skipped}


def merge_minute(m):
    """One minute: the invocation each minute gets."""
    t0, listed = time.time(), datetime.now(timezone.utc).isoformat()
    objects = raw_objects(m)
    out = merge(m, objects, listed) if objects else None
    log("merge_minute", minute=f"{m:%Y-%m-%dT%H:%MZ}", uploads=len(objects), result=out, ms=int((time.time() - t0) * 1000))
    return out


def due(minutes, force=False):
    """The minutes with uploads newer than their merged file (all with uploads, if force)."""
    minutes = sorted(minutes)
    with ThreadPoolExecutor(16) as pool:
        raw = dict(zip(minutes, pool.map(raw_objects, minutes)))
        days = sorted({f"{m:%Y-%m-%d}" for m in minutes})
        merged = {o["Key"]: o["LastModified"] for part in pool.map(lambda d: listing(f"merged/dt={d}/"), days) for o in part}
    # A 10 minute file from before still in a window being merged: all its minutes again, and it goes.
    old = {k: floor(m, 10) for m in minutes if raw[m] for k in old_keys(m) if k in merged}

    def stale(m):
        if not raw[m]:
            return False
        if force or set(old_keys(m)) & old.keys():
            return True
        key = next((merged_key(m, g) for g in ("fleet", "test") if merged_key(m, g) in merged), None)
        if key is None:
            return True
        # Newer than when the merge listed the folder (not when it finished writing: an upload
        # landing while it ran would be missed), less a minute for uploads still in flight then.
        try:
            listed = datetime.fromisoformat(s3.head_object(Bucket=BUCKET, Key=key)["Metadata"]["listed"])
        except (KeyError, ValueError, s3.exceptions.ClientError):
            listed = merged[key] - timedelta(minutes=15)  # written before this was recorded
        return max(o["LastModified"] for o in raw[m]) > listed - MINUTE

    with ThreadPoolExecutor(16) as pool:
        return [m for m, x in zip(minutes, pool.map(stale, minutes)) if x], old


def merge_minutes(minutes, context, force=False):
    """Merge these minutes, each in its own invocation (inline when run outside Lambda)."""
    todo, old = due(minutes, force)
    results = {}
    if context and todo:
        lam = boto3.client("lambda", config=Config(read_timeout=900, retries={"max_attempts": 0}))

        def one(m):
            if context.get_remaining_time_in_millis() < 200_000:
                return m, "not started: out of time"
            try:
                r = lam.invoke(FunctionName=context.invoked_function_arn, Payload=json.dumps({"minute": f"{m:%Y-%m-%dT%H:%MZ}"}))
                body = json.loads(r["Payload"].read() or "null")
            except Exception as e:  # noqa: BLE001 - throttled or timed out: this minute is merged next run
                return m, {"error": f"{type(e).__name__}: {str(e)[:250]}"}
            return m, {"error": str(body)[:300]} if r.get("FunctionError") else body

        with ThreadPoolExecutor(PARALLEL) as pool:
            done = list(pool.map(one, todo))
    else:
        done = [(m, merge_minute(m)) for m in todo]
    for m, r in done:
        if r:
            results[f"{m:%Y-%m-%dT%H:%MZ}"] = r
    failed = {floor(m, 10) for m, r in done if not isinstance(r, dict) or "error" in r}
    gone = [k for k, w in old.items() if w not in failed]
    if gone:
        delete(gone)
    return results


# ---- Compaction: merged/ (JSON, 10-minute files) -> pq/ (Parquet, a day a file) ----

SCORED = """
WITH r0 AS (
  SELECT r.schema, r.serial, r.device, r.start_time, r.end_time, r.awakeminutes, r.cpu, r.memory, r.gpu, r.power, r.network,
         r.storage, r.apps, r.crashes, r.starts, r.away, from_iso8601_timestamp(r.start_time) ts,
         coalesce(r.starts.count, 0) / (greatest(r.awakeminutes, 0.5) * 60) rate
  FROM (SELECT *, row_number() OVER (PARTITION BY serial, start_time ORDER BY end_time) rn FROM reports
        WHERE {where}) r
  WHERE r.rn = 1 AND {group}  -- a send retried after a lost reply can be there twice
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


def unload(where, day, name="", replace=""):
    """The reports matching `where` into pq/dt=day/ (both groups): written to a fresh folder first,
    then moved into place (each file's name prefixed by `name`), and then the files there starting
    with `replace` that were not just written go. A query never sees it half there for longer than
    the move takes."""
    run_id = f"{int(time.time() * 1000)}"

    def one(g):
        tmp = f"{TMP}{run_id}/dt={day}/g={g}/"
        group = "r.serial LIKE 'ZZTEST%'" if g == "test" else "r.serial NOT LIKE 'ZZTEST%'"
        athena_run(f"UNLOAD ({SCORED.format(where=where, group=group)}) TO 's3://{BUCKET}/{tmp}' "
                   "WITH (format = 'PARQUET', compression = 'SNAPPY')")
        new, dest = keys(tmp), f"pq/dt={day}/g={g}/"
        old = [k for k in keys(dest + replace)]
        moved = set()
        for k in new:
            moved.add(dest + name + k.rsplit("/", 1)[1])
            s3.copy_object(Bucket=BUCKET, Key=dest + name + k.rsplit("/", 1)[1], CopySource={"Bucket": BUCKET, "Key": k})
        delete([k for k in old if k not in moved] + new)
        return len(new)

    with ThreadPoolExecutor(2) as pool:
        return dict(zip(("fleet", "test"), pool.map(one, ("fleet", "test"))))


def compact_day(day):
    """One day into pq/, replacing everything there (its hours too)."""
    return unload(f"dt = '{day}'", day)


def compact_hour(h):
    """One hour of merged/ (its minute files: HHMMm-... and, from before, HHM0-...) into pq/ as
    hHH-*.parquet, replacing that hour's files from before."""
    day, lo = f"{h:%Y-%m-%d}", f"{MERGED_URL}dt={h:%Y-%m-%d}/{h:%H}00"
    hi = f"{MERGED_URL}dt={h:%Y-%m-%d}/{h.hour + 1:02d}00"  # 2400 for the last hour: still after 2359
    where = f"dt = '{day}' AND \"$path\" >= '{lo}' AND \"$path\" < '{hi}'"
    return unload(where, day, name=f"h{h:%H}-", replace=f"h{h:%H}-")


def load_state():
    try:
        return json.loads(s3.get_object(Bucket=BUCKET, Key=STATE)["Body"].read())
    except s3.exceptions.ClientError:
        return {}


def save_state(st):
    st["dirty"] = sorted(set(st.get("dirty", [])))
    st["reroll"] = sorted(set(st.get("reroll", [])))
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
        if context and context.get_remaining_time_in_millis() < 400_000:  # a 20,000 Mac day takes 2-4 minutes
            break
        done[day] = compact_day(day)
        st = load_state()
        st["dirty"] = [d for d in st.get("dirty", []) if d != day]
        # The company days it touches, if already rolled up, are rolled up again.
        st["reroll"] = st.get("reroll", []) + [d for d in (day_add(day, -1), day, day_add(day, 1)) if d <= st.get("rolled", "")]
        # through only moves forward over an unbroken run of compacted days.
        if only is None and day > st.get("through", ""):
            st["through"] = day
        save_state(st)
    return done


def compact_hours(context, most=8):
    """Each finished hour after the last day compacted and the last hour done, oldest first, up to
    `most` a run (at 20,000 Macs an hour takes 20-40 seconds). An hour is finished once the scheduled
    merge can no longer touch it: LOOKBACK minutes, and 10 more, after it ends."""
    if not WORKGROUP:
        return {}
    st = load_state()
    if not st.get("through"):
        return {}  # nothing compacted yet: the first runs compact whole days
    h = datetime.strptime(st["through"], "%Y-%m-%d").replace(tzinfo=timezone.utc) + timedelta(days=1)
    if st.get("hours"):
        h = max(h, datetime.strptime(st["hours"], "%Y-%m-%dT%H").replace(tzinfo=timezone.utc) + HOUR)
    last = floor(datetime.now(timezone.utc) - HOUR - timedelta(minutes=LOOKBACK + 10), 60)
    done, files = {}, {}
    while h <= last and len(done) < most:
        if context and context.get_remaining_time_in_millis() < 240_000:
            break
        day = f"{h:%Y-%m-%d}"
        if day not in files:
            files[day] = {k.rsplit("/", 1)[1][:2] for k in keys(f"merged/dt={day}/")}
        if f"{h:%H}" in files[day]:
            done[f"{h:%Y-%m-%dT%H}"] = compact_hour(h)
        st = load_state()
        if day <= st.get("through", ""):
            break  # the day itself was compacted meanwhile
        st["hours"] = f"{h:%Y-%m-%dT%H}"
        save_state(st)
        h += HOUR
    return done


# ---- Daily rollups (rollup.py): pq/ -> roll/mac/ and roll/app/, by the company's day ----

PQ_COLS = (f"{', '.join(c for c in ('schema serial device start_time end_time awakeminutes cpu memory gpu power network '
                                     'storage apps crashes starts away').split())}, with_timezone(ts, 'UTC') ts, rate, lat, loss, "
           "lan, lanloss, dns, dnsfail, rssi, down, up, link, vpn, p_mem, p_cpu, p_heat, p_wifi, p_lan, p_net, p_dns, score")
ROLL_BATCH = 10  # days a query: at 20,000 Macs a day's apps are about 0.3 GB of the 10 GB a query may read


def day_add(d, n):
    return (datetime.strptime(d, "%Y-%m-%d") + timedelta(days=n)).strftime("%Y-%m-%d")


def roll(l0, l1):
    """The company's days l0..l1 into roll/, replacing what was there. A company day spans two UTC
    days, so the UTC days either side are read too (they must be compacted)."""
    src = f"""s0 AS (SELECT {PQ_COLS} FROM reports_pq WHERE dt BETWEEN '{day_add(l0, -1)}' AND '{day_add(l1, 1)}'),
s AS (SELECT s0.*, {rollup.local_day()} ld, IF(serial LIKE 'ZZTEST%', 'test', 'fleet') grp FROM s0
      WHERE {rollup.local_day()} BETWEEN '{l0}' AND '{l1}')"""
    run_id = f"{int(time.time() * 1000)}"
    days = [l0]
    while days[-1] < l1:
        days.append(day_add(days[-1], 1))

    def one(which):
        if which == "mac":
            cols = ["serial"] + [c for c, _, _ in rollup.MAC]
            body = rollup.mac_select("s", keys="serial, grp, ld")
        else:
            cols = ["serial"] + [c for c, _ in rollup.APP]
            body = rollup.app_select("s", keys="serial, grp, ld")
        tmp = f"{TMP}{run_id}-{which}/"
        athena_run(f"UNLOAD (WITH {src} SELECT {', '.join(cols)}, ld dt, grp g FROM ({body}) ORDER BY ld, grp, serial) TO 's3://{BUCKET}/{tmp}' "
                   "WITH (format = 'PARQUET', compression = 'SNAPPY', partitioned_by = ARRAY['dt', 'g'])")
        new, moved = keys(tmp), set()
        for k in new:
            dest = f"{ROLL}{which}/{k[len(tmp):]}"
            moved.add(dest)
            s3.copy_object(Bucket=BUCKET, Key=dest, CopySource={"Bucket": BUCKET, "Key": k})
        old = [k for d in days for k in keys(f"{ROLL}{which}/dt={d}/") if k not in moved]
        delete(old + new)
        return len(new)

    with ThreadPoolExecutor(2) as pool:
        return dict(zip(("mac", "app"), pool.map(one, ("mac", "app"))))


def roll_days(context):
    """Roll up each company day whose UTC days are all compacted, oldest first (days to redo first),
    up to ROLL_BATCH a query, while there is time."""
    if not WORKGROUP:
        return {}
    st = load_state()
    if not st.get("through"):
        return {}
    # A company day ends by the end of its own UTC day east of UTC, and the day after west of it.
    try:
        from zoneinfo import ZoneInfo
        east = datetime.now(ZoneInfo(rollup.TZ)).utcoffset() >= timedelta(0)
    except Exception:  # noqa: BLE001 - no time zone data: wait for the day after
        east = False
    last = st["through"] if east else day_add(st["through"], -1)
    first = day_add(st["rolled"], 1) if st.get("rolled") else next((d for d in merged_days() if d >= "2026-01-01"), None)
    done = {}
    redo = sorted(d for d in set(st.get("reroll", [])) if d <= st.get("rolled", ""))
    batches = [(d, d) for d in redo]
    d = first
    while d and d <= last:
        e = min(day_add(d, ROLL_BATCH - 1), last)
        batches.append((d, e))
        d = day_add(e, 1)
    for l0, l1 in batches:
        if context and context.get_remaining_time_in_millis() < 300_000:
            break
        done[l0 if l0 == l1 else f"{l0}..{l1}"] = roll(l0, l1)
        st = load_state()
        st["reroll"] = [x for x in st.get("reroll", []) if not l0 <= x <= l1]
        if l1 > st.get("rolled", ""):
            st["rolled"] = l1
        save_state(st)
    return done


def mark_dirty(days):
    """Days merged again by hand: compacted again (whole, or hour by hour if not compacted yet)."""
    st = load_state()
    through = st.get("through")
    st["dirty"] = st.get("dirty", []) + [d for d in days if through and d <= through]
    later = [d for d in days if not through or d > through]
    if later and st.get("hours") and st["hours"][:10] >= min(later):
        st["hours"] = f"{datetime.strptime(min(later), '%Y-%m-%d') - HOUR:%Y-%m-%dT%H}"
    save_state(st)


def handler(event, context):
    event = event or {}
    _req["id"] = getattr(context, "aws_request_id", None)
    results = {}
    if "compact" in event or event.get("compact_all"):
        if not take_lock():
            return {"busy": "another run is compacting; try again in a few minutes"}
        try:
            return compact(context, only=[d for d in merged_days() if d >= "2026-01-01"] if event.get("compact_all") else event["compact"])
        finally:
            drop_lock()
    if "minute" in event:
        return merge_minute(datetime.fromisoformat(event["minute"].replace("Z", "+00:00")))
    if "from" in event:
        # Whole 10 minute windows, so a 10 minute file from before is never half replaced.
        m = floor(datetime.fromisoformat(event["from"].replace("Z", "+00:00")), 10)
        end = floor(datetime.fromisoformat(event["to"].replace("Z", "+00:00")), 10) + timedelta(minutes=9)
        minutes = []
        while m <= end:
            minutes.append(m)
            m += MINUTE
        # A day at a time, so a long range stops cleanly when time runs out (run again from "stopped").
        for i in range(0, len(minutes), 1440):
            if context and context.get_remaining_time_in_millis() < 300_000:
                results["stopped"] = f"{minutes[i]:%Y-%m-%dT%H:%MZ}"
                break
            results.update(merge_minutes(minutes[i:i + 1440], context, force=True))
        mark_dirty(sorted({k[:10] for k in results if k != "stopped"}))
        return results
    # Scheduled every 5 minutes: the minutes of the last 70 with something new (so the console is
    # at most ~6 minutes behind), from the start of a 10 minute window (see old_keys).
    now = floor(datetime.now(timezone.utc))
    m, minutes = floor(now - (LOOKBACK - 1) * MINUTE, 10), []
    while m <= now:
        minutes.append(m)
        m += MINUTE
    t0 = time.time()
    results.update(merge_minutes(minutes, context))
    results["merge_ms"] = int((time.time() - t0) * 1000)
    try:
        if take_lock():
            try:
                results["compacted"] = compact(context)
                results["rolled"] = roll_days(context)
                results["compacted_hours"] = compact_hours(context)
            finally:
                drop_lock()
        else:
            results["compaction"] = "skipped: another run holds the lock"
    except Exception as e:  # noqa: BLE001 - the merge is done; compaction tries again next run
        results["compact_error"] = str(e)[:300]
    log("scheduled_run", results=results, ms=int((time.time() - t0) * 1000))
    return results
