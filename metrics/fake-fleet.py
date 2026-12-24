#!/usr/bin/env python3
"""Made-up fleet metrics for 50 Macs, to see what the console looks like. Not real people.

    python3 metrics/fake-fleet.py                      # writes dist/fake-fleet/ (last 3 days)
    python3 metrics/fake-fleet.py --macs 50 --days 7
    python3 metrics/fake-fleet.py --days 7 --upload --stack STACK --aws-profile P --region R
    python3 metrics/fake-fleet.py --delete --stack STACK --aws-profile P --region R

Every made-up Mac's ID starts with ZZTEST, so test data is never mixed up with a real Mac.
--upload sends raw/*/*/ZZTEST*.json.gz, the made-up people to directory/zztest-people.csv, the
network checks to netdiag/ZZTEST*/, and runs the merge job over those days (it keeps made-up Macs
in merged/*/HHMM-test.json.gz). --delete removes exactly those, plus the made-up Macs'
Parquet and daily rollups (pq/*/g=test/, roll/*/*/g=test/), and nothing else.

Same format as the app (schema 2, one report every 2 minutes, one JSON object a line, Sources/SentinelCore/FleetMetrics.swift). Built in so the
console has something to find:
  - Stellenbosch office network slow, day before yesterday 10:00-11:30 (SAST)
  - Google Chrome 131.0.6778.86 crashes on several Macs
  - 8 GB Macs with heavy use swapping; 64 GB Macs mostly idle (over-specced)
  - a few disks nearly full, a few worn batteries, Docker and Xcode filling developer Macs
  - people on phone hotspots and Zscaler
  - an ageing tail: Intel MacBook Pros and 8 GB M1 Airs, some stuck on older macOS
  - Macs never restarted, weak home Wi-Fi, old Chrome and System Sentinel versions
  - security tooling: CrowdStrike Falcon, Jamf Protect and FortiDLP; Falcon is heavy on developer
    and analyst Macs that also run FortiDLP (both inspect every file a build or data job touches)
  - short-lived processes: developers' build scripts, a few Macs with a runaway helper,
    Microsoft AutoUpdate starting processes on most Macs yesterday 13:00-14:30, and an MDM
    (jamf) policy loop on the Johannesburg office's Macs in the last 45 minutes
  - Telkom SA in trouble for the Macs at home on it in the last 25 minutes (slow, lossy, often
    down), so ISP performance's last-hour status shows a provider in red
  - three light office Macs are MacBook Neos (Mac17,1, A18 Pro, 8 GB, 256 GB)
  - five "Diagnose my network" checks (netdiag/ZZTEST*/STAMP/: summary.json, report.txt, and for
    the Full ones a tiny capture.pcapng): two from Stellenbosch during its slowdown, one run by
    the person's AI assistant on a hotspot, one on Zscaler that found nothing, one an hour ago
  - "it suddenly got slow", one Mac each, healthy before and worse from then on (onsets SAST):
    - a MacBook Neo, 3 days ago 14:00: a FortiDLP policy push. Same FortiDLP version, but it now
      uses ~30% of a core and ~900 MB, reads from disk, runs more processes and starts 20-35
      processes a second; kernel time, memory pressure and swap climb on the 8 GB Mac (score -15 to -25)
    - a 16 GB Mac, 2 days ago 10:00: Microsoft Teams updates to 24335.208.3315 and leaks memory
      (peak about doubles, more page-ins, swapping; score -10 to -15)
    - a designer's or developer's Mac, 4 days ago 09:00: Low Power Mode left on, even on power.
      Heavy work runs longer at full processor (busier, peaks capped lower, cooler; score -8 to -12)
    - another Mac, 5 days ago 10:00: OneDrive appears and syncs for days (~40% of a core, page-ins,
      a lot of data moved, the upload filling the line so the internet is slow; score about -10)
"""
import argparse, csv, gzip, hashlib, json, math, os, random, shutil, subprocess, sys
from datetime import datetime, timedelta, timezone

PREFIX = "ZZTEST"
SAST = timezone(timedelta(hours=2))

PERSONAS = {
    #             mem  cpu  gpu  share
    "office":    (8,   12,  5,   0.40),
    "developer": (32,  35,  8,   0.25),
    "designer":  (36,  25,  45,  0.10),
    "analyst":   (16,  22,  6,   0.15),
    "exec":      (64,  6,   3,   0.10),
}
MODELS = {8: ("Mac14,2", "Apple M2"), 16: ("Mac15,3", "Apple M3"), 32: ("Mac15,8", "Apple M3 Pro"),
          36: ("Mac15,7", "Apple M3 Pro"), 64: ("Mac15,9", "Apple M3 Max")}
# Older hardware: (model, chip, memory GB). Intel and M1 are the refresh candidates.
OLD = [("MacBookPro16,1", "Intel Core i7", 16), ("MacBookPro16,2", "Intel Core i5", 16),
       ("MacBookAir10,1", "Apple M1", 8), ("MacBookPro17,1", "Apple M1", 8), ("MacBookPro17,1", "Apple M1", 16)]
OFFICES = ["Cape Town HQ", "Stellenbosch", "Johannesburg"]
DEPTS = ["Finance", "Engineering", "Design", "Sales", "Operations", "Risk", "HR"]
APPS = {
    "office":    ["Microsoft Teams", "Microsoft Outlook", "Google Chrome", "Microsoft Excel", "Slack", "Zscaler"],
    "developer": ["Docker Desktop", "Xcode", "IntelliJ IDEA", "Google Chrome", "Slack", "Microsoft Teams", "node", "Zscaler"],
    "designer":  ["Figma", "Adobe Photoshop", "Adobe Illustrator", "Google Chrome", "Microsoft Teams", "Zscaler"],
    "analyst":   ["Microsoft Excel", "Tableau", "Google Chrome", "Microsoft Teams", "Python", "Zscaler"],
    "exec":      ["Microsoft Outlook", "Safari", "Microsoft Teams", "Microsoft PowerPoint", "Zscaler"],
}
APP_PROFILE = {
    "Docker Desktop": (70, 3000, 7000, 2, None, 8, 2), "Xcode": (45, 2500, 6000, 2, 3, 2, .3),
    "IntelliJ IDEA": (30, 2000, 4500, 2, None, 1, .2), "node": (35, 300, 1500, 1, None, 3, 1),
    "Figma": (20, 1200, 3500, 1, 25, 4, 1), "Adobe Photoshop": (25, 2000, 6000, 3, 30, 1, .2),
    "Adobe Illustrator": (15, 1200, 3500, 2, 18, 1, .2), "Tableau": (30, 1500, 4000, 2, 4, 3, .3),
    "Python": (40, 500, 3000, 1, None, 1, .2), "Microsoft Teams": (18, 1200, 2600, 3, 8, 25, 12),
    "Google Chrome": (12, 1500, 4500, 4, 6, 20, 2), "Microsoft Outlook": (4, 400, 1100, 1, None, 3, 1),
    "Microsoft Excel": (6, 300, 1500, 1, None, .5, .2), "Microsoft PowerPoint": (4, 300, 1200, 1, 2, .5, .2),
    "Slack": (3, 300, 900, 1, None, 2, .5), "Safari": (6, 400, 1800, 1, 3, 12, 1), "Zscaler": (4, 150, 400, .2, None, .3, .3),
    # Security tooling: endpoint protection, DLP, secure web gateways.
    "CrowdStrike Falcon": (9, 400, 900, 6, None, .3, .3),
    "FortiDLP Agent": (5, 250, 600, 3, None, .1, .4),
    "Jamf Protect": (2, 90, 200, 1, None, .1, .1),
}
# Which Macs run which security tools (share of Macs), on top of Zscaler.
SECURITY = {"CrowdStrike Falcon": .95, "FortiDLP Agent": .6, "Jamf Protect": .9}
VERSIONS = {"Google Chrome": "131.0.6778.86", "Microsoft Teams": "24295.606.3238", "Microsoft Outlook": "16.92",
            "Microsoft Excel": "16.92", "Slack": "4.41.105", "Docker Desktop": "4.36.0", "Xcode": "16.2",
            "Figma": "124.6.5", "Zscaler": "4.4.0.45", "CrowdStrike Falcon": "7.20.18913",
            "FortiDLP Agent": "11.2.1", "Jamf Protect": "6.2.0", "IntelliJ IDEA": "2024.3", "Tableau": "2024.3"}


def r(x, n=1):
    return round(x, n)


def stat(xs):
    s = sorted(xs)
    return {"avg": r(sum(s) / len(s)), "p95": r(s[max(0, math.ceil(len(s) * .95) - 1)]), "max": r(s[-1])}


def make_macs(n, rnd):
    macs = []
    names = list(PERSONAS)
    weights = [PERSONAS[p][3] for p in names]
    for i in range(1, n + 1):
        p = rnd.choices(names, weights)[0]
        mem = PERSONAS[p][0]
        if p in ("office", "analyst") and rnd.random() < .35:
            mem = 8                                     # under-specced
        if p == "developer" and rnd.random() < .2:
            mem = 16
        model, chip = MODELS[mem]
        old = rnd.random() < .3
        if old:
            model, chip, mem = rnd.choice(OLD)
        disk = rnd.choice([256, 512, 512, 1024]) if mem >= 16 else rnd.choice([256, 256, 512])
        macs.append({
            "id": f"{PREFIX}{i:04d}", "person": f"Test User {i:02d}", "dept": rnd.choice(DEPTS), "persona": p,
            "office": rnd.choice(OFFICES), "home_days": rnd.sample(range(5), rnd.choice([1, 2, 2, 3])),
            "mem": mem, "model": model, "chip": chip, "disk": disk,
            "used": disk * rnd.uniform(.35, .7) if rnd.random() > .08 else disk * rnd.uniform(.93, .97),
            "growth": rnd.uniform(.05, .6) if p != "developer" else rnd.uniform(.5, 3),
            "health": rnd.choice([100, 98, 95, 91, 88]) if rnd.random() > .1 else rnd.choice([72, 76, 79]),
            "cycles": rnd.randint(600, 1300) if old else rnd.randint(40, 600),
            "macos": rnd.choice(["13.7.2", "14.7.2"]) if "Intel" in chip and rnd.random() < .6 else rnd.choice(["15.2", "15.2", "15.2", "15.1.1", "14.7.2"]),
            "never_restart": rnd.random() < .15, "weak_home_wifi": rnd.random() < .15,
            "old_chrome": rnd.random() < .12, "app": "1.0.12" if rnd.random() < .1 else "1.0.14",
            "zscaler": rnd.random() < .8, "hotspot": rnd.random() < .15, "chrome_crashy": rnd.random() < .18, "runaway": rnd.random() < .06,
            "security": [t for t, share in SECURITY.items() if rnd.random() < share], "start": rnd.uniform(7, 9), "end": rnd.uniform(16.5, 18.5), "evening": rnd.random() < .25,
        })
    return macs


# The past: macOS and security tools were older then. Each Mac upgrades on its own day.
SEC_PAST = {"FortiDLP Agent": (6, ["11.2.1", "11.1.0", "11.0.3", "10.4.2", "10.3.0"]),
            "Jamf Protect": (5, ["6.2.0", "6.1.0", "6.0.1", "5.6.0", "5.5.0"])}


def as_of(m, ago):
    """A copy of Mac m as it was `ago` months before the end."""
    h = int(hashlib.md5(m["id"].encode()).hexdigest(), 16)
    lag = (h % 100) / 100 * 1.5               # how far behind this Mac's person is with updates, months
    up15 = 1 + (h // 100 % 1000) / 1000 * 13  # when it went to macOS 15, months ago
    a = ago + lag
    major = m["macos"].split(".")[0]
    if major == "15" and ago < up15:
        os_v = "15.2" if a < 1 else "15.1.1" if a < 2 else "15.1" if a < 3.5 else "15.0.1" if a < 5 else "15.0"
    else:
        base = 14 if major == "15" else int(major)
        os_v = f"{base}.{max(0, 7 - int(max(0, a - (0 if major != '15' else up15)) / 2))}"
        if os_v == f"{base}.7" and major != "15":
            os_v = m["macos"]
    ver = {"CrowdStrike Falcon": f"7.{max(1, 20 - int(a / 1.2))}.{max(10000, 18913 - int(a * 310))}"}
    for name, (step, vs) in SEC_PAST.items():
        ver[name] = vs[min(len(vs) - 1, int(a / step))]
    return {**m, "macos": os_v, "ver": ver}


def awake(m, t):
    """Is this Mac in use at this SAST time?"""
    if t.weekday() >= 5:
        return m["evening"] and 10 <= t.hour < 12
    h = t.hour + t.minute / 60
    if 12.75 <= h < 13.25:
        return False                                    # locked over lunch
    return m["start"] <= h < m["end"] or (m["evening"] and 20 <= h < 22)


def uptime(m, t0, rnd, state):
    """Hours since restart: most Macs restart over the weekend, some never do."""
    if "boot" not in state:
        state["boot"] = t0 - timedelta(hours=rnd.uniform(300, 900) if m["never_restart"] else rnd.uniform(2, 60))
    if not m["never_restart"] and t0.astimezone(SAST).weekday() == 0 and (t0 - state["boot"]).days >= 2:
        state["boot"] = t0 - timedelta(minutes=rnd.uniform(5, 60))
    return (t0 - state["boot"]).total_seconds() / 3600


AU = (datetime.max.replace(tzinfo=timezone.utc),) * 2   # Microsoft AutoUpdate storm, set in main
LOOP = datetime.max.replace(tzinfo=timezone.utc)          # jamf policy loop from here
ISP_DOWN = datetime.max.replace(tzinfo=timezone.utc)      # Telkom SA trouble at home from here


def folders(m, t0, dev):
    """The folder scan's sizes (GB): the same folders on each scan, changing the way real ones do.
    Each Mac's own random start, then by the day: Docker, Xcode's build files and Downloads grow,
    Trash fills and is emptied, caches build up and are cleared, the rest creep up slowly."""
    fr = random.Random(m["id"] + "folders")
    start = {"downloads": fr.uniform(1, 30), "desktop": fr.uniform(.1, 8), "documents": fr.uniform(2, 55),
             "trash": fr.uniform(0, 6), "caches": fr.uniform(2, 15), "mail": fr.uniform(0, 14),
             "movies": fr.uniform(0, 28), "pictures": fr.uniform(0, 38),
             **({"docker": fr.uniform(20, 70), "derivedData": fr.uniform(5, 40), "simulators": fr.uniform(5, 35),
                 "homebrew": fr.uniform(1, 8), "npm": fr.uniform(1, 10)} if dev else {})}
    grow = {"downloads": fr.uniform(.1, 1.2), "docker": fr.uniform(.5, 4), "derivedData": fr.uniform(.4, 3),
            "documents": fr.uniform(0, .4), "pictures": fr.uniform(0, .3), "mail": fr.uniform(0, .08),
            "npm": fr.uniform(0, .3), "simulators": fr.uniform(0, .5)}
    d = (t0 - datetime(2026, 1, 1, tzinfo=timezone.utc)).total_seconds() / 86400
    out = {}
    for k, v in start.items():
        if k == "trash":       # fills over about 5 days, then emptied
            v += 2.4 * ((d + fr.uniform(0, 5)) % 5)
        elif k == "caches":    # builds up over about 9 days, then cleared back
            v += 1.5 * ((d + fr.uniform(0, 9)) % 9)
        elif k == "derivedData":  # grows until Xcode's build files are deleted, every 3 weeks or so
            v += grow[k] * ((d + fr.uniform(0, 21)) % 21)
        else:
            v += grow.get(k, .01) * (d % 60)
        out[k] = r(v + 0.15 * math.sin(d * 3 + len(k)))
    return out


def window(m, t0, rnd, state, outage):
    local = t0.astimezone(SAST)
    p = PERSONAS[m["persona"]]
    busy = 1 + .6 * math.sin((local.hour - 8) / 10 * math.pi)  # busier late morning
    at_home = local.weekday() in m["home_days"] or local.hour >= 19 or local.weekday() >= 5
    site = None if at_home else m["office"]
    slow = outage and site == "Stellenbosch"
    zs_new = "zs_up" in m and t0 >= m["zs_up"]   # on the new Zscaler, which costs processor, power and a little latency

    cpu = [max(1, min(100, rnd.gauss(p[1] * busy, p[1] * .4))) for _ in range(40)]
    # Processes started a second, by whom. Every Mac starts a few (launchd jobs, XPC helpers).
    who = {"launchd jobs": rnd.uniform(.5, 2.5)}
    if rnd.random() < .05:
        who["Spotlight, Photos and Siri indexing"] = rnd.uniform(5, 25)
    if m["persona"] == "developer" and rnd.random() < .15:
        who.update({"Program in home folder": rnd.uniform(10, 60), "node": rnd.uniform(3, 20), "git": rnd.uniform(1, 8)})
    if m["runaway"]:
        who["Shell command"] = rnd.uniform(30, 110)
    if AU[0] <= t0 < AU[1] and int(m["id"][-4:]) % 10 < 7:
        who["Microsoft AutoUpdate"] = rnd.uniform(25, 60)
    if t0 >= LOOP and site == "Johannesburg":
        who["jamf"] = rnd.uniform(60, 150)
    rate = sum(who.values())
    total = sum(who.values())
    starts = {"count": int(rate * 120), "kernelAvg": r(min(60, 2 + rate * .25 * rnd.uniform(.8, 1.2))),
              "top": [{"name": k, "share": r(v / total)} for k, v in sorted(who.items(), key=lambda x: -x[1])[:5]]}
    # Security tools cost the whole Mac a little: every file opened and process started is checked.
    sec_cost = {"CrowdStrike Falcon": 6 if "FortiDLP Agent" in m["security"] else 3, "FortiDLP Agent": 2}
    extra = sum(v for k, v in sec_cost.items() if k in m["security"])
    if extra:
        cpu = [min(100, c + extra * rnd.uniform(.5, 1.5)) for c in cpu]
    if rate > 10:   # starting processes costs the kernel: the Mac is busier and stalls
        cpu = [min(100, c + rate * .5) for c in cpu]
    if m["persona"] == "developer" and rnd.random() < .1:
        cpu = [min(100, c + 50) for c in cpu]          # a build
    if "Intel" in m["chip"]:
        cpu = [min(100, c * 1.7) for c in cpu]          # the same work costs an Intel Mac far more
    if zs_new:
        cpu = [min(100, c + rnd.uniform(5, 10)) for c in cpu]
    gpu = [max(0, min(100, rnd.gauss(p[2], p[2] * .5))) for _ in range(40)]
    demand = {"office": 9, "developer": 22, "designer": 20, "analyst": 13, "exec": 9}[m["persona"]] * rnd.uniform(.8, 1.2)
    used_pct = min(98, demand / m["mem"] * 100)
    short = demand > m["mem"]
    swap_used = max(0, (demand - m["mem"]) * 1024 * rnd.uniform(.8, 1.4)) if short else rnd.uniform(0, 200)
    memory = {"usedPercent": stat([min(99, rnd.gauss(used_pct, 4)) for _ in range(40)]),
              "warningMinutes": r(rnd.uniform(.3, 2)) if short else 0.0,
              "criticalMinutes": r(rnd.uniform(0, .5)) if short and rnd.random() < .3 else 0.0,
              "swapUsedMB": stat([swap_used * rnd.uniform(.9, 1.1) for _ in range(8)]),
              "swapInMB": r(rnd.uniform(10, 180)) if short else r(rnd.uniform(0, 1)),
              "swapOutMB": r(rnd.uniform(10, 140)) if short else r(rnd.uniform(0, 1)),
              "compressedMB": r(m["mem"] * 1024 * rnd.uniform(.05, .25 if short else .1))}

    bat = state.setdefault("battery", rnd.randint(60, 100))
    on_battery = at_home and rnd.random() < .5 or rnd.random() < .15
    start = bat
    bat = max(5, bat - rnd.uniform(.2, .6) * (1.4 if zs_new else 1)) if on_battery else min(100, bat + rnd.uniform(.4, 1.2))
    state["battery"] = bat
    hot = ("Intel" in m["chip"] and rnd.random() < .3) or (m["persona"] in ("developer", "designer") and rnd.random() < .08)
    power = {"onBatteryMinutes": 2.0 if on_battery else 0.0, "batteryStart": int(start), "batteryEnd": int(bat),
             "watts": stat([max(2, rnd.gauss(4 + sum(cpu) / len(cpu) * .4, 2)) for _ in range(12)]),
             "batteryHealth": m["health"], "cycles": m["cycles"], "lowPowerMode": on_battery and bat < 20,
             "hotMinutes": r(rnd.uniform(.3, 2)) if hot else 0.0, "chipMaxC": r(rnd.uniform(55, 75) + (25 if hot else 0))}

    net = []
    isp = fake_isp(m, site, None)
    link = "hotspot" if at_home and m["hotspot"] and rnd.random() < .5 else ("wifi" if at_home or rnd.random() < .85 else "ethernet")
    if link == "hotspot":
        isp = fake_isp(m, site, "hotspot")
    for minute in range(2):
        n = {"m": minute, "link": link, "vpn": "Zscaler" if m["zscaler"] else None, "site": site,
             "isp": isp[0], "asn": isp[1], "ip": isp[2]}
        if link == "wifi":
            rssi = int(rnd.gauss(-58 if site else (-76 if m["weak_home_wifi"] else -64), 6))
            n.update(rssi=rssi, noise=-92, band=rnd.choice([5.0, 5.0, 6.0, 2.4]), linkMbps=float(rnd.choice([433, 866, 1200, 144])))
        router = rnd.gauss(4 if link != "hotspot" else 25, 2)
        inet = rnd.gauss(18 if site else 28, 5) + (60 if link == "hotspot" else 0) + (rnd.uniform(8, 20) if zs_new else 0) + isp[3]
        loss = 0.0 if rnd.random() > .05 + isp[4] else rnd.uniform(1, 5)
        if not site and rnd.random() < isp[4] / 4:
            loss = 100.0   # the line dropped for this test
        if t0 >= ISP_DOWN and isp[0] == "Telkom SA":
            inet += rnd.uniform(60, 180)   # Telkom SA in trouble: slow, lossy, often down
            loss = 100.0 if rnd.random() < .3 else rnd.uniform(5, 25)
        if slow:
            router, inet, loss = router + rnd.uniform(40, 120), inet + rnd.uniform(150, 400), rnd.uniform(5, 20)
        n.update(downMbps=r(max(0, rnd.expovariate(1 / (3 if not slow else .5)))), upMbps=r(max(0, rnd.expovariate(1 / .8))),
                 routerMs=r(max(1, router)), routerLoss=r(loss if loss < 100 else 0), internetMs=r(max(5, inet)), internetLoss=r(loss),
                 dnsMs=r(max(2, rnd.gauss(25, 8) + (300 if slow else 0))), dnsFailed=slow and rnd.random() < .2,
                 resentPercent=r(rnd.uniform(0, .5) + (rnd.uniform(3, 9) if slow else 0), 2))
        net.append({k: v for k, v in n.items() if v is not None})

    m["used"] = min(m["disk"] * .995, m["used"] + m["growth"] / 330)  # ~330 windows a working day
    free = m["disk"] - m["used"]
    days = free / m["growth"] if m["growth"] > 0 else None
    storage = {"totalGB": float(m["disk"]), "freeGB": r(free), "growthGBPerDay": r(m["growth"], 2),
               "daysUntilFull": r(days, 0) if days is not None else None}
    if "scanAt" not in state or (t0 - state["scanAt"]).total_seconds() >= 6 * 3600:
        dev = m["persona"] == "developer"
        state["scanAt"] = t0
        storage["scan"] = {"at": t0.strftime("%Y-%m-%dT%H:%M:%SZ"), "fullDiskAccess": rnd.random() < .7,
                         "folders": folders(m, t0, dev),
                         "recoverable": {k: {"count": rnd.randint(0, 40), "gb": r(rnd.uniform(0, g))} for k, g in {
                             "downloads": 20, "installers": 6, "movies": 15, "unusedApps": 10,
                             "nodeModules": 25 if dev else 0, "photoFolders": 8}.items()},
                         "localSnapshots": rnd.randint(0, 3)}
    # The folder scan goes once, in the first report after it ran.
    storage = {k: v for k, v in storage.items() if v is not None}

    apps = []
    for name in APPS[m["persona"]][:8] + m["security"]:
        # name: (CPU % of a core, memory MB low-high, disk reads when short of memory, graphics %, MB down, MB up)
        cpu_m, mem_lo, mem_hi, reads, gpu_m, down, up = APP_PROFILE.get(name, (5, 150, 900, 1, None, 0.5, 0.1))
        cpu_avg = max(.5, rnd.gauss(cpu_m, cpu_m / 4)) + (rnd.uniform(6, 12) if zs_new and name == "Zscaler" else 0)
        if name == "CrowdStrike Falcon" and "FortiDLP Agent" in m["security"] and m["persona"] in ("developer", "analyst"):
            cpu_avg += rnd.uniform(8, 20)      # Falcon and FortiDLP both inspect every file a build or data job touches
        if name == "FortiDLP Agent" and short:
            cpu_avg += rnd.uniform(3, 8)
        a = {"name": name, "version": m["ver"][name] if name in m.get("ver", {}) else "4.5.0.12" if zs_new and name == "Zscaler" else "129.0.6668.101" if name == "Google Chrome" and m["old_chrome"] else VERSIONS.get(name), "cpuAvg": r(cpu_avg), "cpuMax": r(cpu_avg * rnd.uniform(1.5, 4)),
             "memoryMaxMB": r(rnd.uniform(mem_lo, mem_hi), 0),
             "pageInMB": r(rnd.uniform(10, 120) * reads if short else rnd.uniform(0, 4) * reads), "processes": rnd.randint(1, 30 if name == "Google Chrome" else 6)}
        if gpu_m:
            a["gpuAvg"] = r(max(0, rnd.gauss(gpu_m, gpu_m / 3)))
        # Data moved in the 2 minutes, MB: calls and sync move the most.
        if down * rnd.random() >= .05:
            a["netDownMB"] = r(rnd.uniform(0, 2) * down)
        if up * rnd.random() >= .05:
            a["netUpMB"] = r(rnd.uniform(0, 2) * up)
        apps.append({k: v for k, v in a.items() if v is not None})
    apps.sort(key=lambda a: -a["cpuAvg"])

    crashes = []
    if m["chrome_crashy"] and rnd.random() < .012:
        crashes.append({"name": "Google Chrome", "version": VERSIONS["Google Chrome"], "count": rnd.randint(1, 2)})
    if rnd.random() < .004:
        crashes.append({"name": rnd.choice(APPS[m["persona"]]), "count": 1})
    if short and rnd.random() < .02:
        crashes.append({"name": "Out of memory (JetsamEvent)", "count": 1})

    return {"schema": 2, "device": {"id": m["id"], "model": m["model"], "chip": m["chip"], "memoryGB": float(m["mem"]),
                                    "diskGB": float(m["disk"]), "macOS": m["macos"], "app": m["app"],
                                    "uptimeHours": r(uptime(m, t0, rnd, state))},
            "from": t0.strftime("%Y-%m-%dT%H:%M:%SZ"), "to": (t0 + timedelta(minutes=2)).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "awakeMinutes": 2.0, "cpu": stat(cpu), "memory": memory, "gpu": stat(gpu), "power": power,
            "network": net, "storage": storage, "apps": apps, "crashes": crashes, "starts": starts}


# Something changed on one Mac and it has been slow since. Each case Mac carries m["case"] = (kind, onset),
# set in main; changed() rewrites that Mac's reports from the onset on. It draws on its own random
# numbers (xr), so the rest of the fleet comes out exactly as it would without these cases.
NEO = ("Mac17,1", "Apple A18 Pro")
TEAMS_NEW = "24335.208.3315"
# Internet providers: (name, AS number, first octets, extra latency ms, extra chance of loss).
# Each Mac's home line is fixed by its id (a separate random stream, so the rest stays the same).
HOME_ISPS = [("Vodacom", 29975, "41.13", 6, .02), ("Telkom SA", 37457, "105.224", 14, .05), ("Cool Ideas", 37680, "102.132", 0, .01),
             ("Afrihost", 37611, "169.0", 4, .02), ("MTN SA", 16637, "197.184", 10, .04), ("Rsaweb", 37053, "154.73", 3, .015)]
OFFICE_ISPS = [("Liquid Telecommunications", 30844, "41.204", 0, .005), ("Dimension Data", 3741, "196.26", 2, .005)]
MOBILE_ISPS = [("Vodacom", 29975, "41.115", 25, .06), ("MTN SA", 16637, "197.229", 30, .08)]


def fake_isp(m, site, kind):
    h = random.Random(f"isp-{m['id']}")
    if kind == "hotspot":
        name, asn, pre, lat, loss = h.choice(MOBILE_ISPS)
    elif site:
        name, asn, pre, lat, loss = OFFICE_ISPS[sum(map(ord, site)) % len(OFFICE_ISPS)]
        h = random.Random(f"isp-{site}")
    else:
        name, asn, pre, lat, loss = h.choice(HOME_ISPS)
    return name, asn, f"{pre}.{h.randint(1, 254)}.{h.randint(1, 254)}", lat, loss


BAD = ("never_restart", "weak_home_wifi", "hotspot", "runaway", "chrome_crashy")


def pick(macs, ok, taken):
    """The plainest Mac that fits: no trouble of its own, and away from the Stellenbosch outage."""
    fits = [m for m in macs if m["id"] not in taken and ok(m)]
    return min(fits, key=lambda m: (sum(m[k] for k in BAD), m["office"] == "Stellenbosch", m["id"]), default=None)


def shifted(s, add, cap=100.0, lo=0.0):
    """A stat ({avg, p95, max}) moved up by add, kept within lo..cap."""
    return {k: r(max(lo, min(cap, v + add))) for k, v in s.items()}


def pressure(rep, xr, swap_in, crit_share, crit, used_add):
    """Short of memory: warnings, some critical minutes, swapping in and out, more compressed."""
    mem = rep["memory"]
    mem["usedPercent"] = shifted(mem["usedPercent"], used_add, 99)
    mem["warningMinutes"] = r(max(mem["warningMinutes"], xr.uniform(.6, 2)))
    if xr.random() < crit_share:
        mem["criticalMinutes"] = r(max(mem["criticalMinutes"], xr.uniform(*crit)))
    mem["swapInMB"] = r(max(mem["swapInMB"], xr.uniform(*swap_in)))
    mem["swapOutMB"] = r(max(mem["swapOutMB"], mem["swapInMB"] * xr.uniform(.6, 1.1)))
    mem["swapUsedMB"] = shifted(mem["swapUsedMB"], xr.uniform(700, 1500), 1e9)
    mem["compressedMB"] = r(mem["compressedMB"] * xr.uniform(1.3, 1.8))


def changed(m, t0, rep, xr):
    """This Mac's report as its change made it, from the onset on."""
    kind, onset = m.get("case", (None, None))
    if kind is None or t0 < onset:
        return
    apps = {a["name"]: a for a in rep["apps"]}
    cpu, power = rep["cpu"], rep["power"]
    if kind == "dlp":
        # A FortiDLP policy push: same agent version, far more work. It now inspects every file
        # opened and starts a helper process for each, so the kernel is busy and the 8 GB fill up.
        a = apps["FortiDLP Agent"]
        a["cpuAvg"] = r(max(18, xr.gauss(30, 5)))
        a["cpuMax"] = r(a["cpuAvg"] * xr.uniform(1.6, 3))
        a["memoryMaxMB"] = r(xr.uniform(800, 1000), 0)
        a["pageInMB"] = r(xr.uniform(250, 700))
        a["processes"] = xr.randint(9, 18)
        st = rep["starts"]
        old = st["count"] / 120
        who = {e["name"]: e["share"] * old for e in st["top"]}
        who["FortiDLP Agent"] = xr.uniform(18, 32)
        rate = sum(who.values())
        st["count"] = int(rate * 120)
        st["kernelAvg"] = r(min(60, 2 + rate * .25 * xr.uniform(.8, 1.2)))
        st["top"] = [{"name": k, "share": r(v / rate)} for k, v in sorted(who.items(), key=lambda x: -x[1])[:5]]
        rep["cpu"] = shifted(cpu, rate * .5 + xr.uniform(2, 5), lo=1)   # starting processes costs the kernel
        pressure(rep, xr, (150, 330), .6, (.2, .9), 12)
        power["watts"] = shifted(power["watts"], rate * .2, 1e9)
    elif kind == "teams":
        # A Teams update that leaks: the new version holds on to twice the memory and the Mac swaps.
        a = apps.get("Microsoft Teams")
        if a:
            a["version"] = TEAMS_NEW
            a["memoryMaxMB"] = r(a["memoryMaxMB"] * xr.uniform(1.9, 2.3), 0)
            a["pageInMB"] = r(a["pageInMB"] + xr.uniform(60, 250))
        if xr.random() < .85:
            pressure(rep, xr, (80, 260), .25, (.1, .6), 15)
    elif kind == "lowpower":
        # Low Power Mode on all the time, even on power: the processor runs slower, so heavy work
        # keeps it at full for longer, peaks are lower, and it uses less power and runs cooler.
        power["lowPowerMode"] = True
        top = xr.uniform(91, 94)
        p95 = min(top, max(cpu["p95"] * 1.3, xr.uniform(89, 94)))
        rep["cpu"] = {"avg": r(min(p95, cpu["avg"] * xr.uniform(1.15, 1.3))), "p95": r(p95), "max": r(min(95, p95 + xr.uniform(.5, 3)))}
        for a in rep["apps"]:
            a["cpuAvg"] = r(a["cpuAvg"] * xr.uniform(1.1, 1.25))
            a["cpuMax"] = r(a["cpuAvg"] * xr.uniform(1.2, 1.6))
        power["watts"] = {k: r(v * .7) for k, v in power["watts"].items()}
        power["hotMinutes"] = 0.0
        power["chipMaxC"] = r(min(power["chipMaxC"], 70) - xr.uniform(4, 10))
    elif kind == "onedrive":
        # OneDrive arrives and syncs for days: busy, reading the disk, and its upload fills the line,
        # so everything else waits behind it on the way out (the internet gets slow).
        a = {"name": "OneDrive", "version": "24.226.1110.0004", "cpuAvg": r(max(20, xr.gauss(40, 8))),
             "memoryMaxMB": r(xr.uniform(600, 1400), 0), "pageInMB": r(xr.uniform(80, 400)), "processes": xr.randint(2, 5),
             "netDownMB": r(xr.uniform(5, 40)), "netUpMB": r(xr.uniform(20, 120))}
        a["cpuMax"] = r(a["cpuAvg"] * xr.uniform(1.5, 2.5))
        rep["apps"].append(a)
        rep["apps"].sort(key=lambda a: -a["cpuAvg"])
        rep["cpu"] = shifted(cpu, xr.uniform(3, 7), lo=1)
        if xr.random() < .75:
            for n in rep["network"]:
                n["internetMs"] = r(n["internetMs"] + xr.uniform(110, 180))
                n["upMbps"] = r(xr.uniform(6, 12))


# An empty but valid pcapng file: a section header and one Ethernet interface, no packets.
PCAPNG = bytes.fromhex("0a0d0d0a1c0000004d3c2b1a01000000ffffffffffffffff1c000000"
                       "01000000140000000100000000000000" "14000000")
KIND_TEXT = {"noAnswer": "Connection attempts got no answer", "reset": "Connections were reset",
             "slow": "Slow to answer", "retransmits": "Data had to be sent again", "dns": "Name lookups failed"}


def fake_contacts(rnd, flags):
    """Who the Mac talked to (the app's "contacts", 1.0.30 or later). flags: "tor", "watched", "botnet".
    Flagged addresses are documentation ranges (198.51.100.0/24), never real hosts."""
    nets = [("ZA", "South Africa", 62044, "Zscaler Switzerland GmbH"), ("US", "United States", 8075, "Microsoft Corporation"),
            ("US", "United States", 16509, "Amazon.com, Inc."), ("IE", "Ireland", 8075, "Microsoft Corporation"),
            ("US", "United States", 13335, "Cloudflare, Inc."), ("GB", "United Kingdom", 32934, "Facebook, Inc."),
            ("DE", "Germany", 24940, "Hetzner Online GmbH"), ("NL", "Netherlands", 15169, "Google LLC")]
    networks, concerns = [], []
    for cc, _, asn, name in nets:
        networks.append({"asn": asn, "name": name, "country": cc, "bytes": rnd.randint(20_000, 900_000_000), "addresses": rnd.randint(1, 9),
                         "processes": ["Microsoft Teams" if asn == 8075 else "Google Chrome"], "flagged": 0})
    extra = {"tor": ("DE", "Germany", 24940, "Hetzner Online GmbH", ["tor"], ["Tor relay"], False, 9001, "tor"),
             "watched": ("RU", "Russia", 12389, "Rostelecom", [], ["Country on the watch list (Russia)"], False, 443, "Google Chrome"),
             "botnet": ("NL", "Netherlands", 60781, "LeaseWeb Netherlands B.V.", ["botnet"], ["Known botnet server (abuse.ch Feodo Tracker)"], True, 8080, "python3")}
    for i, f in enumerate(flags):
        cc, cname, asn, name, lists, reasons, serious, port, proc = extra[f]
        b = rnd.randint(40_000, 6_000_000)
        concerns.append({"ip": f"198.51.100.{20 + i}", "reasons": reasons, "lists": lists, "country": cc, "asn": asn, "network": name,
                         "processes": [proc], "ports": [port], "connections": rnd.randint(1, 12), "bytes": b, "serious": serious})
        networks.append({"asn": asn, "name": name, "country": cc, "bytes": b, "addresses": 1, "processes": [proc], "flagged": 1})
    countries = {}
    for n_ in networks:
        name = next((x[1] for x in nets if x[0] == n_["country"]), None) or {"RU": "Russia"}.get(n_["country"], n_["country"])
        c = countries.setdefault(n_["country"], {"code": n_["country"], "name": name, "bytes": 0, "addresses": 0, "watched": n_["country"] == "RU"})
        c["bytes"] += n_["bytes"]; c["addresses"] += n_["addresses"]
    countries = sorted(countries.values(), key=lambda c: -c["bytes"])
    networks.sort(key=lambda n_: -n_["bytes"])
    return {"addresses": sum(c["addresses"] for c in countries), "countries_count": len(countries), "networks_count": len(networks),
            "countries": countries, "networks": networks, "concerns": concerns}


def netdiag_checks(macs, end, outage_day, rnd, out):
    """A few made-up "Diagnose my network" checks, in the folders the app uploads:
    netdiag/SERIAL/STAMP/ with report.txt, capture.pcapng (Full only) and summary.json."""
    sten = [m for m in macs if m["office"] == "Stellenbosch"] or macs
    zs = [m for m in macs if m["zscaler"] and m not in sten[:2]] or macs
    hot = [m for m in macs if m["hotspot"] and m not in sten[:2]] or macs
    outage = datetime.combine(outage_day, datetime.min.time(), SAST).replace(hour=10, minute=25).astimezone(timezone.utc)
    cases = [
        (sten[0], outage, "full", "app", [("Microsoft Teams", "52.112.0.5", 443, "teams.microsoft.com", "AS8075 Microsoft", ["noAnswer", "slow"], 4),
                                          ("Google Chrome", "142.250.74.36", 443, "www.google.com", "AS15169 Google", ["slow", "retransmits"], 7)]),
        (sten[min(1, len(sten) - 1)], outage + timedelta(minutes=20), "light", "app",
         [("Microsoft Outlook", "52.97.146.2", 443, "outlook.office365.com", "AS8075 Microsoft", ["reset"], 3)]),
        (hot[0], end - timedelta(days=1, hours=3), "full", "assistant",
         [("Zoom", "170.114.52.2", 8801, "zoom.us", "AS30103 Zoom", ["retransmits", "slow"], 2)]),
        (zs[0], end - timedelta(days=2, hours=5), "light", "app", []),
        (zs[min(1, len(zs) - 1)], end - timedelta(hours=1), "full", "assistant",
         [("Safari", "203.0.113.9", 443, "intranet.example.com", "AS64500 Example", ["dns", "noAnswer"], 1)]),
    ]
    n = 0
    for m, t0, flavour, source, troubles in cases:
        t0 = t0.replace(microsecond=0)
        secs = 120 if flavour == "light" else 180
        t1 = t0 + timedelta(seconds=secs)
        iso = lambda t: t.strftime("%Y-%m-%dT%H:%M:%SZ")
        vpn = "Zscaler" if m["zscaler"] and not m["hotspot"] else None
        net = f"Wi-Fi \u201c{'iPhone' if m in hot[:1] else m['office']}\u201d" + (f" via {vpn}" if vpn else "")
        tr = []
        for proc, host, port, name, owner, kinds, conns in troubles:
            a = t0 + timedelta(seconds=rnd.randint(10, 40))
            tr.append({"process": proc, "pid": rnd.randint(400, 9000), "host": host, "port": port, "name": name, "owner": owner,
                       "worst": kinds[0], "kinds": kinds, "connections": conns, "from": iso(a), "to": iso(a + timedelta(seconds=rnd.randint(30, 90))),
                       "lines": [f"{KIND_TEXT[k]}: {rnd.randint(1, conns)} of {conns} connection{'s' if conns > 1 else ''}" for k in kinds]})
        if tr:
            first = tr[0]
            headline = (f"{len(tr)} connection{'s' if len(tr) > 1 else ''} in trouble: {first['process']} to "
                        f"{first['host']}:{first['port']} {KIND_TEXT[first['worst']].lower()}")
        else:
            headline = "No connection in trouble: every app's connections answered normally"
        capture = None
        if flavour == "full":
            capture = {"packets": rnd.randint(20, 900), "seconds": round(secs - rnd.uniform(1, 3), 1),
                       "flows": [{"process": x["process"], "host": x["host"], "port": x["port"],
                                  "lines": [f"{rnd.randint(1, 4)} resets received" if "reset" in x["kinds"] else
                                            f"{rnd.randint(2, 9)} SYNs sent, no SYN-ACK" if "noAnswer" in x["kinds"] else
                                            f"{rnd.randint(3, 30)} retransmissions"]} for x in tr],
                       "dns_failures": [{"name": "intranet.example.com", "rcode": "NXDomain", "process": "Safari"}] if any("dns" in x["kinds"] for x in tr) else []}
        summary = {"version": 1, "device": m["id"], "mac_name": f"{m['person']}'s MacBook", "os": f"Version {m['macos']}",
                   "app_version": "3.4.0", "source": source, "flavour": flavour, "started": iso(t0), "ended": iso(t1), "seconds": secs,
                   "headline": headline,
                   "link": {"interface": "en0", "gateway": "172.20.10.1" if m in hot[:1] else "192.168.1.1", "address": "192.168.1.23",
                            "dns": ["192.168.1.1"], "vpn": vpn, "network": net},
                   "troubles": tr, "capture": capture,
                   "capture_note": None if capture else "Light check: no packet capture, so resets and silent drops are inferred from the connection counters.",
                   "has_capture": capture is not None,
                   "contacts": fake_contacts(rnd, {0: [], 1: ["watched"], 2: ["tor"], 3: [], 4: ["botnet", "tor"]}[n])}
        report = [f"Network check, {flavour.title()}, {iso(t0)} to {iso(t1)} ({secs} s)", f"Mac: {summary['mac_name']} ({m['id']}), {summary['os']}",
                  f"Run from: {'the AI assistant' if source == 'assistant' else 'System Sentinel'}", "", headline, "",
                  f"Network: {net}", f"Interface en0, gateway {summary['link']['gateway']}, DNS 192.168.1.1", ""]
        for x in tr:
            report += [f"{x['process']} (pid {x['pid']}) to {x['host']}:{x['port']} {x['name']}, {x['owner']}"] + [f"  - {l}" for l in x["lines"]] + [""]
        if capture:
            report += [f"Packet capture: {capture['packets']} packets over {capture['seconds']} s (headers only)"]
            for f_ in capture["flows"]:
                report += [f"  {f_['process']} {f_['host']}:{f_['port']}: {'; '.join(f_['lines'])}"]
        else:
            report += [summary["capture_note"]]
        d = os.path.join(out, "netdiag", m["id"], t0.strftime("%Y%m%dT%H%M%SZ"))
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "report.txt"), "w", encoding="utf-8") as f:
            f.write("\n".join(report) + "\n")
        if capture:
            with open(os.path.join(d, "capture.pcapng"), "wb") as f:
                f.write(PCAPNG)
        with open(os.path.join(d, "summary.json"), "w", encoding="utf-8") as f:
            json.dump(summary, f, indent=1, ensure_ascii=False)
        n += 1
    return n


def aws(args, a):
    base = ["aws", "--region", args.region] + (["--profile", args.aws_profile] if args.aws_profile else [])
    subprocess.run(base + a, check=True)


def aws_out(args, a):
    base = ["aws", "--region", args.region] + (["--profile", args.aws_profile] if args.aws_profile else [])
    return subprocess.run(base + a, check=True, capture_output=True, text=True).stdout


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--macs", type=int, default=50)
    ap.add_argument("--days", type=int, default=3)
    ap.add_argument("--out", default="dist/fake-fleet")
    ap.add_argument("--seed", type=int, default=7)
    ap.add_argument("--upload", action="store_true")
    ap.add_argument("--history", type=int, default=0, metavar="MONTHS",
                    help="also one report a working day per Mac for this many months before --days, standing for that day "
                         "(for the Power and Mac types views): Macs arrive by chip generation and old Intel Macs retire")
    ap.add_argument("--history-only", action="store_true", help="write (and upload) only the --history reports")
    ap.add_argument("--delete", action="store_true")
    ap.add_argument("--stack"); ap.add_argument("--aws-profile"); ap.add_argument("--region")
    args = ap.parse_args()
    os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))

    if args.delete or args.upload:
        if not (args.stack and args.region):
            sys.exit("--stack and --region are required")
        outs = json.loads(aws_out(args, ["cloudformation", "describe-stacks", "--stack-name", args.stack,
                                         "--query", "Stacks[0].Outputs", "--output", "json"]))
        outs = {o["OutputKey"]: o["OutputValue"] for o in outs}
        args.bucket, args.merge = outs["BucketName"], outs.get("MergeFunctionName")
    if args.delete:
        aws(args, ["s3", "rm", f"s3://{args.bucket}/raw/", "--recursive", "--only-show-errors", "--exclude", "*", "--include", f"*/{PREFIX}*.json.gz"])
        aws(args, ["s3", "rm", f"s3://{args.bucket}/merged/", "--recursive", "--only-show-errors", "--exclude", "*", "--include", "*-test.json.gz"])
        # Finished hours and days were compacted (pq/) and rolled up (roll/) into their own g=test folders.
        for top in ("pq/", "roll/"):
            aws(args, ["s3", "rm", f"s3://{args.bucket}/{top}", "--recursive", "--only-show-errors", "--exclude", "*", "--include", "*/g=test/*"])
        aws(args, ["s3", "rm", f"s3://{args.bucket}/directory/zztest-people.csv", "--only-show-errors"])
        aws(args, ["s3", "rm", f"s3://{args.bucket}/netdiag/", "--recursive", "--only-show-errors", "--exclude", "*", "--include", f"{PREFIX}*"])
        if os.path.isdir(args.out):
            shutil.rmtree(args.out)
        print(f"== deleted the made-up Macs from s3://{args.bucket} (raw/ {PREFIX}*, merged/ *-test, pq/ and roll/ g=test, directory/zztest-people.csv, netdiag/{PREFIX}*) and {args.out}")
        return

    rnd = random.Random(args.seed)
    macs = make_macs(args.macs, rnd)
    if os.path.isdir(args.out):
        shutil.rmtree(args.out)
    os.makedirs(args.out)
    end = datetime.now(timezone.utc).replace(second=0, microsecond=0)
    end -= timedelta(minutes=end.minute % 2)
    t = end - timedelta(days=args.days)
    outage_day = (end.astimezone(SAST) - timedelta(days=2)).date()
    global AU, LOOP, ISP_DOWN
    y = (end.astimezone(SAST) - timedelta(days=1)).replace(hour=13, minute=0, second=0)
    AU = (y, y + timedelta(minutes=90))
    LOOP = end - timedelta(minutes=45)
    ISP_DOWN = end - timedelta(minutes=25)
    # A Zscaler update rolls out over a working day, 1.5 days before the end; a few Macs never take it.
    rollout = (end.astimezone(SAST) - timedelta(days=1, hours=12)).replace(hour=9, minute=0)
    for m in macs:
        if rnd.random() < .9:
            m["zs_up"] = rollout + timedelta(minutes=rnd.randint(0, 8 * 60))
    # Three light office Macs are MacBook Neos; the plainest 8 GB ones with FortiDLP, so little else changes.
    office = sorted((m for m in macs if m["persona"] == "office"),
                    key=lambda m: (sum(m[k] for k in BAD), "FortiDLP Agent" not in m["security"], m["disk"] != 256, m["mem"] != 8, m["id"]))
    neos = office[:3]
    for m in neos:
        m["model"], m["chip"], m["mem"] = NEO[0], NEO[1], 8
        m["used"] = m["used"] / m["disk"] * 256
        m["disk"] = 256
        m["security"] = [s for s in SECURITY if s in m["security"] or s == "FortiDLP Agent"]
    # The "it suddenly got slow" cases, one Mac each, onsets relative to now (SAST).
    ago = lambda days, h, mi=0: (end.astimezone(SAST) - timedelta(days=days)).replace(hour=h, minute=mi)
    taken = set()
    for kind, onset, chosen in [
            ("dlp", ago(3, 14), next((m for m in neos if m["office"] == "Cape Town HQ"), neos[0] if neos else None)),
            ("teams", ago(2, 10), lambda m: m["mem"] == 16 and "Apple" in m["chip"] and "Microsoft Teams" in APPS[m["persona"]]),
            ("lowpower", ago(4, 9), lambda m: m["persona"] in ("developer", "designer") and m["mem"] >= 32),
            ("onedrive", ago(5, 10), lambda m: "Apple" in m["chip"] and m["mem"] >= 16)]:
        m = pick(macs, chosen, taken | {n["id"] for n in neos}) if callable(chosen) else chosen
        if m:
            m["case"] = (kind, onset)
            taken.add(m["id"])
    xr = random.Random(args.seed + 2)
    states = {m["id"]: {} for m in macs}
    files = size = 0
    everyone = list(macs)
    if args.history:
        # The fleet's past: newer chips arrive over time, and Intel Macs since retired were still here.
        hist_start = t - timedelta(days=int(args.history * 30.5))
        retired = make_macs(max(4, args.macs // 6), random.Random(args.seed + 1))
        for i, m in enumerate(retired):
            m["id"] = f"{PREFIX}9{i:03d}"; m["person"] = f"Test Leaver {i:02d}"
            m["model"], m["chip"], m["mem"] = OLD[i % 2]
            m["until"] = t - timedelta(days=rnd.randint(20, int(args.history * 30.5 * .7)))
        for m in macs:
            back = {"Intel": 30, "M1": 30, "M2": rnd.randint(12, 26), "M3": rnd.randint(1, 13)}
            gen = "Intel" if "Intel" in m["chip"] else next((g for g in ("M1", "M2", "M3") if g in m["chip"]), "M3")
            m["since"] = t - timedelta(days=int(back[gen] * 30.5))
        everyone = macs + retired
        hs = {m["id"]: {} for m in everyone}
        d = hist_start.astimezone(SAST).replace(hour=12, minute=0, second=0, microsecond=0)
        while d.astimezone(timezone.utc) < t:
            if d.weekday() < 5:
                tu = d.astimezone(timezone.utc)
                for m in everyone:
                    if m.get("since", hist_start) > tu or m.get("until", end) < tu or rnd.random() < .08:
                        continue
                    rep = window(as_of(m, (t - tu).days / 30.5), tu, rnd, hs[m["id"]], False)
                    aw = round(rnd.uniform(240, 480), 1)        # this report stands for the day in use
                    rep["awakeMinutes"] = aw
                    rep["starts"]["count"] = int(rep["starts"]["count"] * aw / 2)
                    rep["power"]["onBatteryMinutes"] = round(rep["power"]["onBatteryMinutes"] * aw / 2, 1)
                    rep["crashes"] = [c for c in rep["crashes"] if rnd.random() < .5]
                    key = f"raw/{tu:%Y-%m-%d}/{tu:%H%M}/{m['id']}.json.gz"
                    path = os.path.join(args.out, key)
                    os.makedirs(os.path.dirname(path), exist_ok=True)
                    data = gzip.compress((json.dumps(rep, sort_keys=True, separators=(",", ":")) + "\n").encode(), mtime=0)
                    with open(path, "wb") as f:
                        f.write(data)
                    files += 1; size += len(data)
            d += timedelta(days=1)
    if args.history_only:
        t = end
    while t < end:
        local = t.astimezone(SAST)
        outage = local.date() == outage_day and (10 <= local.hour + local.minute / 60 < 11.5)
        for m in macs:
            if not awake(m, local):
                continue
            st = states[m["id"]]
            rep = window(m, t, rnd, st, outage)
            changed(m, t, rep, xr)
            # Back after a gap: say since when and why (lunch lock, overnight, weekend).
            if "lastEnd" in st and st["lastEnd"] < t:
                gap = (t - st["lastEnd"]).total_seconds()
                rep["away"] = {"since": st["lastEnd"].strftime("%Y-%m-%dT%H:%M:%SZ"),
                               "reason": "locked" if gap < 3 * 3600 else rnd.choice(["asleep", "notRunning"])}
            st["lastEnd"] = t + timedelta(minutes=2)
            key = f"raw/{t:%Y-%m-%d}/{t:%H%M}/{m['id']}.json.gz"
            path = os.path.join(args.out, key)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            data = gzip.compress((json.dumps(rep, sort_keys=True, separators=(",", ":")) + "\n").encode(), mtime=0)
            with open(path, "wb") as f:
                f.write(data)
            files += 1; size += len(data)
        t += timedelta(minutes=2)

    checks = netdiag_checks(macs, end, outage_day, random.Random(args.seed + 3), args.out)
    with open(os.path.join(args.out, "devices.csv"), "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["serial", "person", "department", "office", "persona"])
        for m in everyone:
            w.writerow([m["id"], m["person"], m["dept"], m["office"], m["persona"]])
    print(f"== {files} reports from {len(macs)} made-up Macs over {args.days} days, {size / 1e6:.1f} MB gzipped, in {args.out}")
    print(f"   Stellenbosch slowdown: {outage_day} 10:00-11:30 SAST; Zscaler 4.5.0.12 rollout from {rollout:%Y-%m-%d %H:%M} SAST")
    print(f"   MacBook Neos: {', '.join(m['id'] for m in neos)}")
    print(f"   {checks} network checks in {os.path.join(args.out, 'netdiag')}")
    for m in macs:
        if "case" in m:
            print(f"   {m['case'][0]}: {m['id']} from {m['case'][1]:%Y-%m-%d %H:%M} SAST")
    if args.upload:
        aws(args, ["s3", "sync", os.path.join(args.out, "raw"), f"s3://{args.bucket}/raw/", "--only-show-errors",
                   "--exclude", "*", "--include", f"*/{PREFIX}*.json.gz"])
        aws(args, ["s3", "cp", os.path.join(args.out, "devices.csv"), f"s3://{args.bucket}/directory/zztest-people.csv", "--only-show-errors"])
        # The network checks, summary.json last as the app does (its presence means the set is complete).
        nd = os.path.join(args.out, "netdiag")
        aws(args, ["s3", "sync", nd, f"s3://{args.bucket}/netdiag/", "--only-show-errors", "--exclude", "*",
                   "--include", f"{PREFIX}*/*/report.txt", "--include", f"{PREFIX}*/*/capture.pcapng"])
        aws(args, ["s3", "sync", nd, f"s3://{args.bucket}/netdiag/", "--only-show-errors", "--exclude", "*",
                   "--include", f"{PREFIX}*/*/summary.json"])
        print(f"== uploaded to s3://{args.bucket}/raw/ (delete with --delete); merging")
        first = end - timedelta(days=args.days) - timedelta(days=int(args.history * 30.5) + 1 if args.history else 0)
        frm = first.strftime("%Y-%m-%dT%H:%M:%SZ")
        to = (end - timedelta(days=args.days) if args.history_only else end).strftime("%Y-%m-%dT%H:%M:%SZ")
        while frm:
            pay = os.path.join(args.out, "merge-event.json")
            with open(pay, "w") as f:
                json.dump({"from": frm, "to": to}, f)
            res = os.path.join(args.out, "merge-result.json")
            aws_out(args, ["lambda", "invoke", "--function-name", args.merge, "--cli-read-timeout", "320",
                           "--payload", f"fileb://{pay}", res])
            with open(res) as f:
                r = json.load(f)
            if "errorMessage" in r:
                sys.exit(f"merge failed: {r['errorMessage']}")
            frm = r.get("stopped")
            print(f"   merged up to {frm or to}")
        print("== merged; the console has the made-up fleet")


if __name__ == "__main__":
    main()
