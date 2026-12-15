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
"""
import gzip
import json
import os
import re
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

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


def handler(event, context):
    event = event or {}
    results = {}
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
        return results
    # Scheduled every 5 minutes: the window now filling (so the console is at most ~7 minutes
    # behind) and the hour before it, rebuilt only where something new arrived.
    last = floor(datetime.now(timezone.utc))
    for i in range(7):
        w = last - i * WINDOW
        r = run(w)
        if r:
            results[f"{w:%Y-%m-%dT%H:%MZ}"] = r
    print(json.dumps(results))
    return results
