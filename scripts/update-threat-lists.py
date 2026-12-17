#!/usr/bin/env python3
"""Refreshes the threat lists built into the app (Resources/threat-lists), the fallback when a
Mac cannot download fresh ones. Only lists whose terms allow shipping them are built in:

  tor.txt     Tor Project relays (Onionoo, public data)
  botnet.txt  abuse.ch Feodo Tracker botnet C2 (CC0)

Spamhaus DROP and Emerging Threats are only downloaded by each Mac, never shipped.
Run before a release:  python3 scripts/update-threat-lists.py
"""
import datetime, json, os, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DIR = os.path.join(ROOT, "Resources", "threat-lists")


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "SystemSentinel-build"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read().decode("utf-8")


def main():
    os.makedirs(DIR, exist_ok=True)
    today = datetime.date.today().isoformat()
    relays = json.loads(get("https://onionoo.torproject.org/summary?running=true"))["relays"]
    tor = sorted({a.strip("[]") for r in relays for a in r.get("a", [])})
    with open(os.path.join(DIR, "tor.txt"), "w") as f:
        f.write(f"# Tor Project running relays (Onionoo), {today}\n" + "\n".join(tor) + "\n")
    feodo = [l.strip() for l in get("https://feodotracker.abuse.ch/downloads/ipblocklist.txt").splitlines()
             if l.strip() and not l.startswith("#")]
    with open(os.path.join(DIR, "botnet.txt"), "w") as f:
        f.write(f"# abuse.ch Feodo Tracker botnet C2 (CC0), {today}\n" + "\n".join(feodo) + "\n")
    print(f"tor.txt: {len(tor)} addresses; botnet.txt: {len(feodo)} addresses")


if __name__ == "__main__":
    main()
