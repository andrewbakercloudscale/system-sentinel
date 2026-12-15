"""Daily rollups: each Mac's day in one row (macday), and each app, process starter and crash on
each Mac each day in one row (appday). The day is the company's (TIME_ZONE), not UTC.

At 20,000 Macs a day is about 14 million reports, with some 30 apps each. A page looking back 30
or 90 days, or a year, cannot read that in the 28 seconds a console call has (or under the 10 GB a
query may read); a day's rollups are about 11 MB, against some 500 MB of compacted reports. merge.py writes them once a day is
compacted; api.py reads them for whole days and works out the same rows from the reports for
the days not rolled up yet, so both halves of a period look the same.

Sums and counts add up exactly across days. Medians and percentiles cannot: across days the
console takes the median of the daily medians, weighted by reports. For the 95th percentiles (the
start rate and an app's processor use) a day keeps 20 points of its spread (QS), and the console
takes the 95th percentile of all of them, weighted by reports (pct). Close, not exact (checked
against the reports at 20,000 Macs: see docs/SCALE-TEST-20K.md).

This file is in lambda/merge; lambda/api/rollup.py is a link to it, so both use the same SQL.
"""
import os

TZ = os.environ.get("TIME_ZONE", "UTC")
CAUSES = ("mem", "cpu", "heat", "wifi", "lan", "net", "dns")
# The quantiles a day keeps of a spread: 20 points, each standing for 5% of the day's reports.
QS = "ARRAY[" + ", ".join(f"{(i + 0.5) / 20:.3f}" for i in range(20)) + "]"
BANDS = "CASE WHEN rate < 3 THEN 0 WHEN rate < 10 THEN 1 WHEN rate < 30 THEN 2 WHEN rate < 100 THEN 3 ELSE 4 END"


def local_day(ts="ts"):
    return f"date_format(at_timezone({ts}, '{TZ}'), '%Y-%m-%d')"


# (column, type, SQL over one Mac's reports that day). The source has the reports_pq columns, ts
# being a timestamp with time zone.
MAC = [
    ("n", "bigint", "count(*)"),
    ("first", "timestamp", "min(ts)"),
    ("last", "timestamp", "max(ts)"),
    ("aw", "double", "sum(awakeminutes)"),
    ("score_s", "double", "sum(score)"),
    ("slow", "bigint", "count_if(score < 70)"),
    *[(f"p_{c}", "double", f"sum(p_{c})") for c in CAUSES],
    ("mem_s", "double", "sum(memory.usedpercent.avg)"),
    ("mem_c", "bigint", "count(memory.usedpercent.avg)"),
    ("crit", "double", "sum(memory.criticalminutes)"),
    ("warn", "double", "sum(memory.warningminutes)"),
    ("swapin", "double", "sum(memory.swapinmb)"),
    ("swapin_c", "bigint", "count(memory.swapinmb)"),
    ("swapmax", "double", "max(memory.swapusedmb.max)"),
    ("cpu95_m", "double", "approx_percentile(cpu.p95, 0.5)"),
    ("cpu95_s", "double", "sum(cpu.p95)"),
    ("cpu95_c", "bigint", "count(cpu.p95)"),
    ("cpu_s", "double", "sum(cpu.avg)"),
    ("cpu_c", "bigint", "count(cpu.avg)"),
    ("model", "string", "max_by(device.model, ts)"),
    ("chip", "string", "max_by(device.chip, ts)"),
    ("memgb", "double", "max_by(device.memorygb, ts)"),
    ("diskgb", "double", "max_by(device.diskgb, ts)"),
    ("macos", "string", "max_by(device.macos, ts)"),
    ("macoses", "array<string>", "array_agg(DISTINCT device.macos)"),
    ("app", "string", "max_by(device.app, ts)"),
    ("uptime", "double", "max_by(device.uptimehours, ts)"),
    ("free_gb", "double", "max_by(storage.freegb, ts)"),
    ("total_gb", "double", "max_by(storage.totalgb, ts)"),
    ("days_full", "double", "max_by(storage.daysuntilfull, ts)"),
    ("growth", "double", "max_by(storage.growthgbperday, ts)"),
    ("battery", "int", "max_by(power.batteryhealth, ts)"),
    ("cycles", "int", "max_by(power.cycles, ts)"),
    ("hot", "double", "sum(power.hotminutes)"),
    ("bat", "double", "sum(power.onbatteryminutes)"),
    ("crashes", "bigint", "sum(reduce(crashes, 0, (a, c) -> a + c.count, a -> a))"),
    ("lat_m", "double", "approx_percentile(lat, 0.5)"),
    ("loss_s", "double", "sum(loss)"),
    ("loss_c", "bigint", "count(loss)"),
    ("down_m", "double", "approx_percentile(down, 0.5)"),
    ("rssi_s", "double", "sum(rssi)"),
    ("rssi_c", "bigint", "count(rssi)"),
    ("hotspot", "bigint", "count_if(link = 'hotspot')"),
    ("vpn_n", "bigint", "count_if(vpn IS NOT NULL)"),
    ("link_now", "string", "max_by(link, ts)"),
    ("vpn_now", "string", "max_by(vpn, ts)"),
    ("rssi_now", "double", "max_by(rssi, ts)"),
    ("lat_now", "double", "max_by(lat, ts)"),
    ("weak", "bigint", "count_if(rssi < -70)"),
    ("dnsfail", "bigint", "sum(dnsfail)"),
    ("lan_m", "double", "approx_percentile(lan, 0.5)"),
    ("fda", "boolean", "max_by(storage.scan.fulldiskaccess, IF(storage.scan IS NULL, NULL, ts))"),
    ("fda_t", "timestamp", "max(IF(storage.scan IS NULL, NULL, ts))"),
    ("rate_s", "double", "sum(rate)"),
    ("rate_p95", "double", "approx_percentile(rate, 0.95)"),
    ("rate_qs", "array<double>", f"approx_percentile(rate, {QS})"),
    ("storm", "bigint", "count_if(rate >= 30)"),
    ("kern_s", "double", "sum(starts.kernelavg)"),
    ("kern_c", "bigint", "count(starts.kernelavg)"),
    ("storm_ss", "double", "sum(IF(rate >= 30, score))"),
    ("calm_ss", "double", "sum(IF(rate < 30, score))"),
    # Energy: only reports with a watts reading count, as on the Power page.
    ("wh", "double", "sum(power.watts.avg * awakeminutes) / 60"),
    ("w_s", "double", "sum(power.watts.avg)"),
    ("w_c", "bigint", "count(power.watts.avg)"),
    ("w_aw", "double", "sum(IF(power.watts.avg IS NOT NULL, awakeminutes))"),
    ("w_bat", "double", "sum(IF(power.watts.avg IS NOT NULL, power.onbatteryminutes))"),
    # Reports by how many processes a second started (the Apps page's bands).
    *[c for i in range(5) for c in (
        (f"b{i}_n", "bigint", f"count_if(starts IS NOT NULL AND {BANDS} = {i})"),
        (f"b{i}_score", "double", f"sum(IF(starts IS NOT NULL AND {BANDS} = {i}, score))"),
        (f"b{i}_kern_s", "double", f"sum(IF(starts IS NOT NULL AND {BANDS} = {i}, starts.kernelavg))"),
        (f"b{i}_kern_c", "bigint", f"count(IF(starts IS NOT NULL AND {BANDS} = {i}, starts.kernelavg))"),
        (f"b{i}_p95_s", "double", f"sum(IF(starts IS NOT NULL AND {BANDS} = {i}, cpu.p95))"),
        (f"b{i}_p95_c", "bigint", f"count(IF(starts IS NOT NULL AND {BANDS} = {i}, cpu.p95))"),
    )],
]

# appday: kind 'app' (per app and version), 'start' (per process starter), 'crash' (per app and version).
APP = [
    ("kind", "string"), ("name", "string"), ("version", "string"),
    ("n", "bigint"), ("first", "timestamp"), ("last", "timestamp"),
    ("cpu_s", "double"), ("cpu_c", "bigint"), ("cpu_m", "double"), ("cpu_p95", "double"), ("cpumax", "double"),
    ("mem_m", "double"), ("memmax", "double"), ("pagein_s", "double"), ("pagein_c", "bigint"),
    ("net_s", "double"), ("netmax", "double"), ("gpu_s", "double"), ("gpu_c", "bigint"),
    ("score_s", "double"), ("swapin_s", "double"), ("swapin_c", "bigint"), ("maccpu_s", "double"), ("maccpu_c", "bigint"),
    ("macmem_s", "double"), ("macmem_c", "bigint"), *[(f"p_{c}", "double") for c in CAUSES],
    # By hour of the day (company time): reports, and the app's processor use summed and counted.
    ("hn", "map<int,bigint>"), ("hcpu", "map<int,double>"), ("hcnt", "map<int,bigint>"),
    ("est_s", "double"), ("est_max", "double"), ("est_storm", "bigint"), ("kern_s", "double"), ("kern_c", "bigint"),
    ("crash_n", "bigint"), ("cpu_qs", "array<double>"),
]
SQLTYPE = {"string": "varchar", "map<int,bigint>": "map(integer, bigint)", "map<int,double>": "map(integer, double)",
           "array<string>": "array(varchar)", "array<double>": "array(double)", "int": "integer"}


def sqltype(t):
    return SQLTYPE.get(t, t)


def mac_select(src="s", keys="serial"):
    """One row per Mac (and whatever else `keys` names) over `src`."""
    cols = ",\n  ".join(f"CAST({e} AS {sqltype(t)}) {c}" for c, t, e in MAC)
    return f"SELECT {keys},\n  {cols}\nFROM {src} GROUP BY {keys}"


def _app_row(kind, given, key_cols):
    out = []
    for c, t in APP:
        e = given.get(c, "NULL") if c not in ("kind",) else f"'{kind}'"
        out.append(f"CAST({e} AS {sqltype(t)}) {c}")
    return f"SELECT {key_cols}, " + ", ".join(out)


def app_select(src="s", keys="serial", app_filter=None):
    """The rows for each app, process starter and crash, per Mac (and `keys`), over `src`.
    `app_filter` (SQL on x.name) keeps only some apps (and starters and crashes)."""
    k = [x.strip() for x in keys.split(",")]
    kk = ", ".join(k)
    where = f"WHERE {app_filter}" if app_filter else ""
    # Apps: first by hour of the day, then the hours together (medians kept exact-ish through qdigest).
    apps_h = f"""SELECT {kk}, x.name, x.version, CAST(hour(at_timezone(ts, '{TZ}')) AS integer) h, count(*) n, min(ts) first, max(ts) last,
    sum(x.cpuavg) cpu_s, count(x.cpuavg) cpu_c, qdigest_agg(x.cpuavg) cpu_q, max(x.cpumax) cpumax,
    qdigest_agg(x.memorymaxmb) mem_q, max(x.memorymaxmb) memmax, sum(x.pageinmb) pagein_s, count(x.pageinmb) pagein_c,
    sum(coalesce(x.netdownmb, 0) + coalesce(x.netupmb, 0)) net_s, max(coalesce(x.netdownmb, 0) + coalesce(x.netupmb, 0)) netmax,
    sum(x.gpuavg) gpu_s, count(x.gpuavg) gpu_c, sum(score) score_s, sum(memory.swapinmb) swapin_s, count(memory.swapinmb) swapin_c,
    sum(cpu.p95) maccpu_s, count(cpu.p95) maccpu_c, sum(memory.usedpercent.avg) macmem_s, count(memory.usedpercent.avg) macmem_c,
    {", ".join(f"sum(p_{c}) p_{c}" for c in CAUSES)}
  FROM {src} CROSS JOIN UNNEST({src}.apps) AS t(x) {where} GROUP BY {kk}, x.name, x.version, hour(at_timezone(ts, '{TZ}'))"""
    app = {c: f"sum({c})" for c, _ in APP if c in (
        "n", "cpu_s", "cpu_c", "pagein_s", "pagein_c", "net_s", "gpu_s", "gpu_c", "score_s", "swapin_s", "swapin_c",
        "maccpu_s", "maccpu_c", "macmem_s", "macmem_c", *[f"p_{c}" for c in CAUSES])}
    app.update(name="name", version="version", first="min(first)", last="max(last)", cpumax="max(cpumax)", memmax="max(memmax)",
               netmax="max(netmax)", cpu_m="value_at_quantile(merge(cpu_q), 0.5)", cpu_p95="value_at_quantile(merge(cpu_q), 0.95)",
               mem_m="value_at_quantile(merge(mem_q), 0.5)", cpu_qs=f"values_at_quantiles(merge(cpu_q), {QS})", hn="map_agg(h, n)", hcpu="map_agg(h, cpu_s)", hcnt="map_agg(h, cpu_c)")
    start = dict(name="x.name", n="count(*)", first="min(ts)", last="max(ts)", est_s="sum(x.share * rate)",
                 est_max="max(x.share * rate)", est_storm="count_if(x.share * rate >= 10)", kern_s="sum(starts.kernelavg)",
                 kern_c="count(starts.kernelavg)", maccpu_s="sum(cpu.p95)", maccpu_c="count(cpu.p95)", score_s="sum(score)")
    crash = dict(name="x.name", version="x.version", n="count(*)", first="min(ts)", last="max(ts)", crash_n="sum(x.count)")
    pre = ", ".join(f"{src}.{c}" for c in k)
    return f"""{_app_row('app', app, kk)}
FROM ({apps_h}) GROUP BY {kk}, name, version
UNION ALL
{_app_row('start', start, pre)}
FROM {src} CROSS JOIN UNNEST({src}.starts.top) AS t(x) {where} GROUP BY {pre}, x.name
UNION ALL
{_app_row('crash', crash, pre)}
FROM {src} CROSS JOIN UNNEST({src}.crashes) AS t(x) {where} GROUP BY {pre}, x.name, x.version"""


def pct(col, p, n="n"):
    """The p-th quantile (0..1) of the spreads in `col` (QS points per row, each row weighing `n`
    reports): an aggregate. The lambda takes the points and the total as its argument, as Athena
    lets no lambda hold an aggregate."""
    pts = f"flatten(array_agg(transform({col}, q_v -> CAST(ROW(q_v, {n}) AS ROW(v double, w double)))) FILTER (WHERE {col} IS NOT NULL))"
    row = "ROW(c double, a double)"
    return (f"element_at(transform(ARRAY[CAST(ROW({pts}, 20.0 * sum(IF({col} IS NOT NULL, {n}))) AS ROW(a array(ROW(v double, w double)), t double))], "
            f"q_r -> reduce(array_sort(q_r.a, (q_x, q_y) -> IF(q_x.v < q_y.v, -1, IF(q_x.v > q_y.v, 1, 0))), CAST(ROW(0, NULL) AS {row}), "
            f"(q_s, q_x) -> CAST(IF(q_s.a IS NULL AND q_s.c + q_x.w >= {p} * q_r.t, ROW(q_s.c + q_x.w, q_x.v), ROW(q_s.c + q_x.w, q_s.a)) AS {row}), "
            f"q_s -> q_s.a)), 1)")


def glue_columns(which):
    """The Glue table's columns (without the partitions), for template.yaml and tests."""
    cols = [("serial", "string")] + ([(c, t) for c, t, _ in MAC] if which == "mac" else list(APP))
    return [{"Name": c, "Type": t} for c, t in cols]
