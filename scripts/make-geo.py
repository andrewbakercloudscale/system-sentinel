#!/usr/bin/env python3
"""Builds Resources/geo.bin from the DB-IP Lite databases (CC BY 4.0, https://db-ip.com):
the country and network owner (ASN) of every address, for the network check's
"Who this Mac talked to". Run before a release to refresh it (DB-IP updates monthly):

    python3 scripts/make-geo.py              # downloads this month's files
    python3 scripts/make-geo.py ASN.csv.gz COUNTRY.csv.gz

The file is raw DEFLATE over:
  "SSGEO1\\n" + month ("2026-12", 7 bytes)
  names:  u32 count, then (u32 asn, u16 len, utf8 name) each
  asn4:   u32 count, u32 starts[count], u32 asns[count]       (0 = no owner)
  asn6:   u32 count, u64 starts[count], u32 asns[count]       (top 64 bits of the address)
  cc4:    u32 count, u32 starts[count], 2-byte country codes  ("--" = none)
  cc6:    u32 count, u64 starts[count], 2-byte country codes
All little-endian; each table sorted by start; a range runs until the next start.
"""
import csv, datetime, gzip, io, ipaddress, os, struct, sys, urllib.request, zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Resources", "geo.bin")


def fetch(kind, month):
    url = f"https://download.db-ip.com/free/dbip-{kind}-lite-{month}.csv.gz"
    with urllib.request.urlopen(url, timeout=120) as r:
        return r.read()


def rows(blob):
    with gzip.open(io.BytesIO(blob), "rt", encoding="utf-8", newline="") as f:
        yield from csv.reader(f)


def table(pairs, v6, none):
    """(start, end, value) ranges -> sorted starts and values, gaps filled with `none`, runs merged."""
    pairs.sort()
    starts, values = [], []
    nxt = 0
    for s, e, v in pairs:
        if v6:
            s, e = s >> 64, e >> 64
        if e < nxt:
            continue  # inside a /64 already covered: the first range wins
        s = max(s, nxt)
        if s > nxt:
            starts.append(nxt); values.append(none)
        starts.append(s); values.append(v)
        nxt = e + 1
    limit = 1 << 64 if v6 else 1 << 32
    if nxt < limit:
        starts.append(nxt); values.append(none)
    # merge runs of the same value
    ms, mv = [], []
    for s, v in zip(starts, values):
        if mv and mv[-1] == v:
            continue
        ms.append(s); mv.append(v)
    return ms, mv


def main():
    if len(sys.argv) == 3:
        asn_blob, cc_blob = open(sys.argv[1], "rb").read(), open(sys.argv[2], "rb").read()
        month = os.path.basename(sys.argv[1]).split("-lite-")[-1][:7]
    else:
        month = datetime.date.today().strftime("%Y-%m")
        asn_blob, cc_blob = fetch("asn", month), fetch("country", month)

    names = {}
    a4, a6 = [], []
    for r in rows(asn_blob):
        if len(r) < 3 or not r[2].isdigit():
            continue
        s, e = ipaddress.ip_address(r[0]), ipaddress.ip_address(r[1])
        asn = int(r[2])
        if len(r) > 3 and r[3]:
            names.setdefault(asn, r[3])
        (a6 if s.version == 6 else a4).append((int(s), int(e), asn))
    c4, c6 = [], []
    for r in rows(cc_blob):
        if len(r) < 3:
            continue
        s, e = ipaddress.ip_address(r[0]), ipaddress.ip_address(r[1])
        cc = r[2] if len(r[2]) == 2 and r[2] != "ZZ" else "--"
        (c6 if s.version == 6 else c4).append((int(s), int(e), cc))

    out = bytearray(b"SSGEO1\n" + month.encode()[:7].ljust(7, b" "))
    out += struct.pack("<I", len(names))
    for asn in sorted(names):
        n = names[asn].encode("utf-8")[:300]
        out += struct.pack("<IH", asn, len(n)) + n
    for pairs, v6, isasn in ((a4, False, True), (a6, True, True), (c4, False, False), (c6, True, False)):
        s, v = table(pairs, v6, 0 if isasn else "--")
        out += struct.pack("<I", len(s))
        out += struct.pack(f"<{len(s)}{'Q' if v6 else 'I'}", *s)
        out += struct.pack(f"<{len(v)}I", *v) if isasn else "".join(v).encode("ascii")
        print(f"{'asn' if isasn else 'cc'}{'6' if v6 else '4'}: {len(s)} ranges")
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    blob = c.compress(bytes(out)) + c.flush()
    with open(OUT, "wb") as f:
        f.write(blob)
    print(f"{OUT}: {len(blob):,} bytes ({len(out):,} unpacked), {len(names)} network names, DB-IP {month}")


if __name__ == "__main__":
    main()
