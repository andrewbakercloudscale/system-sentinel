#!/usr/bin/env python3
"""Builds Resources/world.json, the world map behind the network maps: land outlines from
Natural Earth 1:110m land and a point per country from Natural Earth 1:50m admin-0 label
points (both public domain, https://www.naturalearthdata.com). Antarctica is left out.

    python3 scripts/make-world.py [ne_110m_land.geojson ne_50m_admin_0_countries.geojson]
"""
import json, os, sys, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Resources", "world.json")
BASE = "https://raw.githubusercontent.com/nvkelso/natural-earth-vector/master/geojson/"


def load(arg, name):
    if arg:
        return json.load(open(arg))
    with urllib.request.urlopen(BASE + name, timeout=120) as r:
        return json.load(r)


def main():
    a = sys.argv[1:] + [None, None]
    land, countries = load(a[0], "ne_110m_land.geojson"), load(a[1], "ne_50m_admin_0_countries.geojson")
    rings = []
    for f in land["features"]:
        g = f["geometry"]
        polys = [g["coordinates"]] if g["type"] == "Polygon" else g["coordinates"]
        for p in polys:
            ring = p[0]
            if max(pt[1] for pt in ring) < -60:
                continue
            out, last = [], None
            for lon, lat in ring:
                pt = [round(lon, 1), round(lat, 1)]
                if pt != last:
                    out.append(pt)
                last = pt
            if len(out) >= 4:
                rings.append(out)
    places = {}
    for f in countries["features"]:
        p = f["properties"]
        code = p.get("ISO_A2_EH") if p.get("ISO_A2_EH") not in (None, "-99") else p.get("ISO_A2")
        if not code or code == "-99" or p.get("LABEL_X") is None:
            continue
        places.setdefault(code, [round(p["LABEL_X"], 2), round(p["LABEL_Y"], 2)])
    # Places DB-IP uses that Natural Earth folds into others.
    extra = {"GF": [-53.2, 3.9], "GP": [-61.55, 16.25], "MQ": [-61.0, 14.65], "RE": [55.53, -21.13], "YT": [45.15, -12.82],
             "BQ": [-68.26, 12.18], "GI": [-5.35, 36.14], "TK": [-171.85, -9.2], "SJ": [16.0, 78.5]}
    for k, v in extra.items():
        places.setdefault(k, v)
    with open(OUT, "w") as f:
        json.dump({"source": "Natural Earth (public domain)", "land": rings, "places": places}, f, separators=(",", ":"))
    print(f"{OUT}: {os.path.getsize(OUT):,} bytes, {len(rings)} land shapes, {len(places)} places")


if __name__ == "__main__":
    main()
