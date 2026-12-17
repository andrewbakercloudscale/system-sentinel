// System Sentinel Fleet: "When did it get slow, and what changed?" on a person's page.
// People call a week after their Mac got slow, often an 8 GB MacBook Neo or Air that had no
// headroom. This looks at the last 14 days day by day, finds the day (and hour) the experience
// score stepped down, and lines up everything that changed then:
//   - an app or agent that works harder: more processor, memory, page-ins (swap read back for
//     it), processes or process starts. Same version but more work is the sign of a policy or
//     configuration pushed to it (DLP, endpoint protection, MDM), the most common cause.
//   - an update (new version from that day), or a new app first seen then
//   - the Mac's own state: memory pressure and swap, process-start storms and kernel time,
//     heat, Low Power Mode, a nearly full disk, weeks without a restart, a macOS update, the network
// Loaded before app.js; uses its helpers only when a view runs.

const SD_MIN_AWAKE = 30;            // a day counts with half an hour of use or more (minutes awake)
const SD_DROP = 8;                  // points the score must fall to call it a slowdown
const sdIsSec = n => SEC_TOOLS.some(([re]) => re.test(n || "")) || SEC_CUSTOM.some(t => (n || "").toLowerCase().includes(t.match.toLowerCase())) || AGENTS.test(n || "");
const SD_KIND = { edr: "endpoint protection", dlp: "data loss prevention", sse: "web gateway / VPN", mgmt: "management agent" };
const sdDay = d => new Date(d + "T12:00:00").toLocaleDateString(undefined, { weekday: "short", day: "numeric", month: "short" });
const sdHour = t => t.toLocaleString(undefined, { timeZone: tz(), weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
const sdSum = (xs, f) => xs.reduce((a, x) => a + (f(x) || 0), 0);

function slowdownAnalysis(j, me, tl) {
  const days = (j.days || []).map(r => { const o = { d: r.d, macos: r.macos, vpn: r.vpn }; for (const k of Object.keys(r)) if (!["d", "macos", "vpn"].includes(k)) o[k] = num(r[k]) || 0; return o; })
    .filter(r => r.awake >= SD_MIN_AWAKE).sort((a, b) => (a.d < b.d ? -1 : 1));
  if (days.length < 3) return { days, short: true };
  const wmean = (ds, k) => { const w = sdSum(ds, d => d.awake); return w ? sdSum(ds, d => d[k] * d.awake) / w : 0; };
  // The step: the split with the biggest fall from the days before (up to a week) to the days after.
  let best = null;
  for (let k = 2; k < days.length; k++) {
    const before = days.slice(Math.max(0, k - 7), k), after = days.slice(k);
    const drop = wmean(before, "score") - wmean(after, "score");
    if (!best || drop > best.drop + 0.5) best = { k, drop, before, after };
  }
  // A change that lands mid-afternoon leaves a half-bad day just before the worst split: start there.
  while (best && best.k > 2) {
    const k = best.k - 1, before = days.slice(Math.max(0, k - 7), k), mb0 = wmean(before, "score");
    const drop = mb0 - wmean(days.slice(k), "score");
    if (days[k].score > mb0 - SD_DROP / 2 || drop < SD_DROP) break;
    best = { k, drop, before, after: days.slice(k) };
  }
  const steady = !best || best.drop < SD_DROP;
  // Even without a step, a single bad recent day is worth showing.
  const base = steady ? days : best.before, after = steady ? [] : best.after;
  const mb = wmean(base, "score"), ma = after.length ? wmean(after, "score") : null;
  const onsetDay = steady ? null : days[best.k].d;
  // The hour it started: the first hour from the day before, from which three hours in a row sit
  // well under the old normal.
  let onsetAt = null;
  if (!steady && tl?.length) {
    const from = new Date(onsetDay + "T00:00:00").getTime() - 86400000, cut = mb - best.drop * 0.5;
    const pts = tl.filter(r => +r.t >= from && num(r.score) != null);
    for (let i = 0; i + 2 < pts.length; i++) if ([0, 1, 2].every(o => num(pts[i + o].score) < cut)) { onsetAt = pts[i].t; break; }
  }
  // Device-level, before against after.
  const awakeH = ds => Math.max(sdSum(ds, d => d.awake) / 60, 0.1);
  const dev = ds => ds.length ? {
    pressure: sdSum(ds, d => d.pressure_min) / Math.max(sdSum(ds, d => d.awake), 1) * 100,
    swap: sdSum(ds, d => d.swapin) / awakeH(ds), starts: wmean(ds, "starts"), kernel: wmean(ds, "kernel"), cpu: wmean(ds, "cpu"),
    mem: wmean(ds, "mem"), hot: sdSum(ds, d => d.hot_min) / Math.max(sdSum(ds, d => d.awake), 1) * 100, lowpower: wmean(ds, "lowpower_pct"),
    free: Math.min(...ds.map(d => d.free_gb || 1e9)), total: Math.max(...ds.map(d => d.total_gb || 0)), uptime: Math.max(...ds.map(d => d.uptime || 0)),
    lat: wmean(ds, "lat"), compressed: wmean(ds, "compressed"), ...Object.fromEntries(CK.map(k => [k, wmean(ds, "p_" + k)])),
  } : null;
  const B = dev(base), A = after.length ? dev(after) : null;
  const lost = A ? CK.map(k => [k, A[k] - B[k]]).sort((a, b) => b[1] - a[1]) : CK.map(k => [k, B[k]]).sort((a, b) => b[1] - a[1]);
  const driver = lost[0][1] > 1 ? lost[0][0] : null;

  // Apps and agents: per report across all reports, so an app that was absent counts as 0.
  const inDays = (rows, ds) => { const set = new Set(ds.map(d => d.d)); return rows.filter(r => set.has(r.d)); };
  const appRows = (j.appdays || []).map(r => ({ ...r, n: num(r.n), cpu_sum: num(r.cpu_sum) || 0, mem: num(r.mem) || 0, mem_max: num(r.mem_max) || 0, pagein: num(r.pagein) || 0, procs: num(r.procs) || 0, net: num(r.net) || 0 }));
  const appStat = (rows, ds) => {
    const reps = Math.max(sdSum(ds, d => d.reports), 1), present = sdSum(rows, r => r.n);
    return { cpu: sdSum(rows, r => r.cpu_sum) / reps, share: present / reps, mem: present ? sdSum(rows, r => r.mem * r.n) / present : 0,
      pagein: sdSum(rows, r => r.pagein) / awakeH(ds), procs: present ? sdSum(rows, r => r.procs * r.n) / present : 0, net: sdSum(rows, r => r.net) / awakeH(ds) };
  };
  const stRows = (j.starterdays || []).map(r => ({ ...r, rate_sum: num(r.rate_sum) || 0 }));
  const stRate = (name, ds) => sdSum(inDays(stRows.filter(r => r.name === name), ds), r => r.rate_sum) / Math.max(sdSum(ds, d => d.reports), 1);
  const names = [...new Set([...appRows.map(r => r.name), ...stRows.map(r => r.name)])];
  const cmpDays = A ? [base, after] : [days.slice(0, -2), days.slice(-2)];
  const memHeavy = driver === "mem" || (me && me.memgb <= 8);
  const raw = names.map(name => {
    const mine = appRows.filter(r => r.name === name);
    const b = appStat(inDays(mine, cmpDays[0]), cmpDays[0]), a = appStat(inDays(mine, cmpDays[1]), cmpDays[1]);
    const sb = stRate(name, cmpDays[0]), sa = stRate(name, cmpDays[1]);
    // Version changes: the first day a new version shows.
    const byDay = [...mine].sort((x, y) => (x.d < y.d ? -1 : 1));
    let upd = null;
    for (let i = 1; i < byDay.length; i++) {
      const prev = byDay[i - 1].version, cur = byDay[i].version;
      if (prev && cur && cur !== prev) upd = { d: byDay[i].d, from: prev, to: cur };
    }
    const first = byDay.length ? byDay[0].d : null;
    const isNew = b.share < 0.02 && a.share >= 0.1 && first && (!A || first >= days[Math.max(0, best.k - 1)].d);
    const near = d => d && onsetDay && Math.abs((new Date(d) - new Date(onsetDay)) / 86400000) <= 1;
    const dCpu = a.cpu - b.cpu, dMem = a.mem * a.share - b.mem * b.share, dPage = a.pagein - b.pagein, dProcs = a.procs - b.procs, dStart = sa - sb;
    const sec = sdIsSec(name), kind = sec ? (SD_KIND[secTool(name).kind] || "security or management agent") : null;
    return { name, b, a, sb, sa, dCpu, dMem, dPage, dProcs, dStart, upd: upd && (!A || near(upd.d) || upd.d >= days[Math.max(0, best.k - 1)].d) ? upd : null, isNew, first, sec, kind, nearUpd: near(upd?.d),
      series: days.map(d => { const r = mine.find(x => x.d === d.d); return { d: d.d, cpu: r ? r.cpu_sum / d.reports : 0, mem: r ? r.mem : 0, pagein: r ? r.pagein / Math.max(d.awake / 60, 0.1) : 0 }; }) };
  });
  // Attribution. When memory runs short every app pages in more and the whole Mac looks busier:
  // that is the effect, not the cause. So each app's change is measured against the typical
  // change across all apps (the median ratio), and only an app that moved well beyond the rest,
  // by a real amount, is a suspect.
  const median = xs => { const v = xs.filter(x => isFinite(x)).sort((a, b) => a - b); return v.length ? v[Math.floor(v.length / 2)] : 1; };
  const ratio = (a, b, floor) => (a + floor) / (b + floor);
  const common = {
    cpu: median(raw.filter(x => x.b.share > 0.2 && x.a.share > 0.2).map(x => ratio(x.a.cpu, x.b.cpu, 1))),
    mem: median(raw.filter(x => x.b.share > 0.2 && x.a.share > 0.2).map(x => ratio(x.a.mem, x.b.mem, 50))),
    page: median(raw.filter(x => x.b.share > 0.2 && x.a.share > 0.2).map(x => ratio(x.a.pagein, x.b.pagein, 5))),
  };
  const appBlame = !driver || ["mem", "cpu", "heat"].includes(driver);
  const suspects = raw.map(x => {
    const rc = ratio(x.a.cpu, x.b.cpu, 1) / Math.max(common.cpu, 1), rm = ratio(x.a.mem * x.a.share, x.b.mem * x.b.share, 50) / Math.max(common.mem, 1),
      rp = ratio(x.a.pagein, x.b.pagein, 5) / Math.max(common.page, 1);
    const sig = [];
    if (x.dCpu >= 5 && rc >= 1.5) sig.push(["cpu", x.dCpu / 8 * (driver === "cpu" || driver === "heat" ? 1.5 : 1) * Math.min(rc, 4) / 1.5]);
    if (x.dMem >= 200 && rm >= 1.4) sig.push(["mem", x.dMem / 300 * (memHeavy ? 1.6 : 0.8) * Math.min(rm, 4) / 1.4]);
    if (x.dPage >= 20 && rp >= 1.8) sig.push(["page", Math.min(x.dPage / 100, 3) * (memHeavy ? 1.2 : 0.6)]);
    if (x.dProcs >= 3 && ratio(x.a.procs, x.b.procs, 1) >= 1.5) sig.push(["procs", x.dProcs / 6]);
    if (x.dStart >= 2 && ratio(x.sa, x.sb, 0.5) >= 2) sig.push(["starts", x.dStart / 2]);
    if (x.isNew && (x.a.cpu >= 5 || x.a.mem * x.a.share >= 300)) sig.push(["new", 1.5]);
    // An app that suddenly moves a lot of data fills the line, and then the internet is slow for
    // everything else: on a network-driven slowdown that app is the cause, not a bystander.
    const dNet = x.a.net - x.b.net, lineHog = dNet >= 40 && ratio(x.a.net, x.b.net, 5) >= 3;
    if (lineHog) sig.push(["net", Math.min(dNet / 40, 3) * (appBlame ? 0.6 : 1.5)]);
    let impact = sig.reduce((a, [, v]) => a + v, 0);
    if (impact && (x.nearUpd || x.isNew)) impact += 1.5;
    if (!appBlame && !lineHog) impact *= 0.3;
    return { ...x, dNet, lineHog, impact, sig: sig.map(z => z[0]) };
  }).filter(x => x.impact >= 0.8).sort((a, b) => b.impact - a.impact).slice(0, 6);

  // The Mac's own state.
  const osB = base.length ? base[base.length - 1].macos : null, osA = after.length ? after[after.length - 1].macos : null;
  const vpnB = base.length ? base[base.length - 1].vpn : null, vpnA = after.length ? after[after.length - 1].vpn : null;
  const checks = [];
  const chk = (label, b, a, fmt, bad, why) => checks.push({ label, b, a, fmt, bad, why });
  const X = A || B;
  chk("Memory under pressure", B.pressure, A?.pressure, v => `${f0(v)}% of the time`, X.pressure >= 10 || (A && A.pressure > B.pressure * 2 && A.pressure >= 5),
    "macOS is squeezing memory and swapping to disk: everything waits for the disk.");
  chk("Swap read back from disk", B.swap, A?.swap, v => `${f0(v)} MB an hour`, X.swap >= 300 || (A && A.swap > B.swap * 2 && A.swap >= 100),
    "Memory that had been pushed out to disk and is needed again: the stall people feel as beach balls.");
  chk("Processes started", B.starts, A?.starts, v => `${f1(v)} a second`, X.starts >= 10 || (A && A.starts > B.starts * 2 && A.starts >= 6),
    "Agents and scripts starting programs over and over. Each start costs the kernel; a storm makes the whole Mac stutter.");
  chk("Kernel time", B.kernel, A?.kernel, v => `${f1(v)}% of the processor`, X.kernel >= 8 || (A && A.kernel > B.kernel * 1.8 && A.kernel >= 5),
    "Processor time spent inside macOS itself: file scanning by security tools, process starts, swapping. No app shows it.");
  chk("Processor busy", B.cpu, A?.cpu, v => `${f0(v)}%`, X.cpu >= 60 || (A && A.cpu > B.cpu + 15), "The whole processor, on average while awake.");
  chk("Running hot", B.hot, A?.hot, v => `${f0(v)}% of the time`, X.hot >= 5, "Hot Macs slow themselves down. The fanless MacBook Air and Neo do it soonest.");
  chk("Low Power Mode", B.lowpower, A?.lowpower, v => (v >= 50 ? "on" : v >= 5 ? `on ${f0(v)}% of the time` : "off"), X.lowpower >= 20,
    "Low Power Mode caps the processor even on the charger. Often switched on and forgotten, or set by a profile.");
  const freePct = X.total ? X.free / X.total * 100 : null;
  chk("Free disk", B.free, A?.free, v => (v >= 1e8 ? "–" : `${f0(v)} GB`), X.free < 1e8 && (X.free < 15 || (freePct != null && freePct < 10)),
    "Under about 10% free, macOS has no room to swap or update and slows down sharply.");
  chk("Since last restart", B.uptime, A?.uptime, v => `${f0(v / 24)} days`, X.uptime >= 24 * 14, "Weeks without a restart leave leaks and stuck helpers running. A restart is the cheapest fix.");
  chk("Internet delay", B.lat, A?.lat, v => `${f0(v)} ms`, X.lat >= 120 || (A && A.lat > B.lat * 2 && A.lat >= 60), "Slow web apps and Teams can feel like a slow Mac.");
  if (osA && osB && osA !== osB) chk("macOS", 0, 1, v => esc(v ? osA : osB), true, "A macOS update re-indexes Spotlight and rebuilds caches for a day or two, and can change how security tools hook in.");
  if (A && vpnA !== vpnB && (vpnA || vpnB)) chk("VPN / zero trust", 0, 1, v => esc(v ? vpnA || "none" : vpnB || "none"), true, "A change of VPN or Zscaler path changes every connection's route.");

  return { days, steady, drop: steady ? 0 : best.drop, mb, ma, onsetDay, onsetAt, driver, lost, B, A, suspects, checks, base, after, best };
}

function slowdownCard(j, me, tl) {
  const s = slowdownAnalysis(j, me, tl);
  const neo = me && /A\d+/.test(me.chip || "");
  const mac = me ? (neo ? "MacBook Neo" : macName(me.model, me.chip)) : "this Mac";
  if (s.short) return `<div class="card slow">${cardHead("When did it get slow, and what changed?", "Needs three days with half an hour of use or more in the last 14 days.")}<p class="empty">Not enough days of use yet.</p></div>`;
  const top = s.suspects[0];
  const tipAttr = h => `data-tip="${esc(h)}"`;
  // Headline.
  const when = s.onsetAt ? sdHour(s.onsetAt) : s.onsetDay ? sdDay(s.onsetDay) : "";
  const dayTxt = s.onsetAt ? s.onsetAt.toLocaleDateString(undefined, { timeZone: tz(), weekday: "short", day: "numeric", month: "short" }) : s.onsetDay ? sdDay(s.onsetDay) : "these days";
  const driverTxt = s.driver ? `It lost most to <b>${CAUSES[s.driver].name.toLowerCase()}</b>.` : "";
  const small = me && me.memgb <= 8 ? ` On an 8 GB ${esc(mac)} there is no headroom: a few hundred MB more is enough to push it into swapping.` : "";
  const blame = x => {
    if (!x) return "";
    const parts = [];
    if (x.dCpu >= 2) parts.push(`processor ${f0(x.b.cpu)}% → <b>${f0(x.a.cpu)}%</b> of a core`);
    if (x.dMem >= 100) parts.push(`memory ${f0(x.b.mem * x.b.share)} → <b>${f0(x.a.mem * x.a.share)} MB</b>`);
    if (x.dPage >= 10) parts.push(`page-ins ${f0(x.b.pagein)} → <b>${f0(x.a.pagein)} MB an hour</b>`);
    if (x.dProcs >= 2) parts.push(`${f0(x.b.procs)} → <b>${f0(x.a.procs)} processes</b>`);
    if (x.dStart >= 1) parts.push(`starts ${f1(x.sb)} → <b>${f1(x.sa)} programs a second</b>`);
    if (x.lineHog) parts.push(`network traffic ${f0(x.b.net)} → <b>${f0(x.a.net)} MB an hour</b>`);
    return parts.join(", ");
  };
  const story = x => {
    if (!x) return "";
    const what = `<b>${esc(x.name)}</b>${x.kind ? ` (${x.kind})` : ""}`;
    if (x.isNew) return `${what} first appeared on ${sdDay(x.first)}. Since then: ${blame(x)}.`;
    if (x.upd) return `${what} updated from ${esc(x.upd.from)} to <b>${esc(x.upd.to)}</b> on ${sdDay(x.upd.d)}. Since then: ${blame(x)}.`;
    if (x.sec) return `${what} kept the same version but works much harder: ${blame(x)}. Same version, more work almost always means <b>a new policy or configuration was pushed to it</b>. Ask the team that runs it what changed on ${dayTxt}.`;
    return `${what} works harder: ${blame(x)}.`;
  };
  const cfg = s.checks.filter(c => c.bad);
  let verdict;
  if (s.steady) {
    verdict = `<div class="slow-verdict ok"><b>No slowdown in the last ${s.days.length} days of use.</b> The score held around ${f0(s.mb)}.${top ? ` Biggest change lately: ${story(top)}` : ""}${cfg.length ? ` Worth a look anyway: ${cfg.map(c => c.label.toLowerCase()).join(", ")}.` : ""}</div>`;
  } else {
    const netDriver = s.driver && !["mem", "cpu", "heat"].includes(s.driver);
    const hog = netDriver && top && top.lineHog ? top : null;
    const likely = hog ? `<p class="slow-likely"><span class="pill">Most likely cause</span> The internet got slow (<b>${CAUSES[s.driver].name}</b>), and the Mac is the one filling the line: ${story(hog)} While it uploads or syncs, everything else waits behind it. Pause it or let it finish on a fast network.</p>`
      : netDriver ? `<p class="slow-likely"><span class="pill">Most likely cause</span> The network, not the Mac: <b>${CAUSES[s.driver].name}</b>. ${CAUSES[s.driver].what}</p>`
      : top ? `<p class="slow-likely"><span class="pill">Most likely cause</span> ${story(top)}</p>`
      : cfg.length ? `<p class="slow-likely"><span class="pill">Most likely cause</span> No app changed much. The Mac itself did: ${cfg.map(c => `<b>${c.label.toLowerCase()}</b>`).join(", ")}.</p>` : "";
    verdict = `<div class="slow-verdict"><div class="slow-big"><span>${f0(s.mb)}</span><i>→</i><span class="bad">${f0(s.ma)}</span><small>score, ${f0(s.drop)} points down</small></div>
      <div><h3>Got slow from ${when}</h3><p>${driverTxt}${small}</p>${likely}</div></div>`;
  }
  // Daily score columns, with the top suspect underneath.
  const maxV = x => Math.max(1, ...x.series.map(p => p.cpu));
  const cols = s.days.map(d => {
    const after = s.onsetDay && d.d >= s.onsetDay;
    const cls = d.score >= 85 ? "good" : d.score >= 70 ? "warn" : "bad";
    const sp = top ? top.series.find(p => p.d === d.d) : null;
    const metric = top && (top.dCpu >= 2 || !(top.dMem >= 100 || top.dPage >= 10)) ? "cpu" : top && top.dMem >= 100 ? "mem" : "pagein";
    const mx = top ? Math.max(1, ...top.series.map(p => p[metric])) : 1;
    const unit = { cpu: "% of a core", mem: " MB", pagein: " MB/h page-ins" }[metric];
    return `<div class="sd-col ${after ? "after" : ""} ${d.d === s.onsetDay ? "onset" : ""}" ${tipAttr(`<b>${sdDay(d.d)}</b><div>Score ${f0(d.score)} · ${f0(d.awake / 60)} h in use</div><div>Memory pressure ${f0(d.pressure_min / Math.max(d.awake, 1) * 100)}% · swap ${f0(d.swapin / Math.max(d.awake / 60, .1))} MB/h</div><div>Processor ${f0(d.cpu)}% · kernel ${f1(d.kernel)}% · ${f1(d.starts)} starts/s</div>${sp ? `<div>${esc(top.name)}: ${f0(sp[metric])}${unit}</div>` : ""}`)}>
      <span class="sd-v">${f0(d.score)}</span><span class="sd-bar"><i class="${cls}" style="height:${Math.max(4, d.score)}%"></i></span>
      ${top ? `<span class="sd-sus"><i style="height:${(sp ? sp[metric] / mx * 100 : 0).toFixed(0)}%"></i></span>` : ""}
      <b>${new Date(d.d + "T12:00:00").toLocaleDateString(undefined, { weekday: "short" })}</b><small>${new Date(d.d + "T12:00:00").getDate()}</small></div>`;
  }).join("");
  const metricName = top ? (top.dCpu >= 2 || !(top.dMem >= 100 || top.dPage >= 10) ? "processor" : top.dMem >= 100 ? "memory" : "page-ins") : "";
  // Before → after bars for each suspect.
  const pair = (label, b, a, f, u) => { const mx = Math.max(b, a, 1e-9); return `<div class="sd-pair"><span>${label}</span><span class="sd-tr"><i class="b" style="width:${(b / mx * 100).toFixed(0)}%"></i></span><span class="sd-tr"><i class="a" style="width:${(a / mx * 100).toFixed(0)}%"></i></span><b>${f(b)} → ${f(a)}${u}</b></div>`; };
  const susCard = x => `<div class="sd-sus-card ${x.sec ? "sec" : ""}"><div class="ft"><b>${esc(x.name)}</b>${x.kind ? `<span class="pill">${esc(x.kind)}</span>` : ""}${x.upd ? `<span class="pill upd">updated ${esc(sdDay(x.upd.d))}</span>` : x.isNew ? `<span class="pill upd">new ${esc(sdDay(x.first))}</span>` : x.sec ? `<span class="pill pol">same version: policy?</span>` : ""}</div>
    ${pair("Processor", x.b.cpu, x.a.cpu, f0, "% of a core")}${pair("Memory", x.b.mem * x.b.share, x.a.mem * x.a.share, f0, " MB")}${pair("Page-ins", x.b.pagein, x.a.pagein, f0, " MB/h")}${x.sa + x.sb > 0.2 ? pair("Starts", x.sb, x.sa, f1, "/s") : ""}${x.a.procs + x.b.procs >= 2 ? pair("Processes", x.b.procs, x.a.procs, f0, "") : ""}</div>`;
  const checkRow = c => `<div class="sd-check ${c.bad ? "bad" : "ok"}"><span class="dot"></span><div><b>${c.label}</b><span>${s.A && c.a != null ? `${c.fmt(c.b)} → <b>${c.fmt(c.a)}</b>` : c.fmt(c.b)}</span><p>${c.why}</p></div></div>`;
  const asks = [
    s.onsetDay && `"Did it start around ${when}? What were you doing then?"`,
    top?.sec && `Ask the ${top.kind} team: "What changed in ${esc(top.name)}'s policy or configuration on ${dayTxt}, and was this Mac in scope?"`,
    top?.upd && `Check ${esc(top.name)} ${esc(top.upd.to)} for known issues; roll back or update if one is out.`,
    s.checks.find(c => c.label === "Low Power Mode" && c.bad) && "Ask them to switch off Low Power Mode (Battery settings), or check whether a profile forces it.",
    s.checks.find(c => c.label === "Since last restart" && c.bad) && "Ask for a restart before anything else.",
  ].filter(Boolean);
  return `<div class="card slow">${cardHead("When did it get slow, and what changed?", `The last ${s.days.length} days of use, day by day. A slowdown is a step down in the score that stays; everything that changed around it is lined up below. Hover a day for its numbers.`)}
    ${verdict}
    <div class="sd-days">${cols}</div>
    <div class="due-legend"><span class="cause"><i style="background:var(--good)"></i>Score by day</span>${s.onsetDay ? `<span class="cause"><i style="background:var(--bad)"></i>From the slowdown</span>` : ""}${top ? `<span class="cause"><i style="background:var(--heat)"></i>${esc(top.name)}: ${metricName}</span>` : ""}</div>
    ${s.suspects.length ? `<h3 class="fc-h">What changed ${s.onsetDay ? `around ${dayTxt}` : "in the last two days"}: before → after</h3><div class="sd-sus-grid">${s.suspects.map(susCard).join("")}</div>`
      : `<p class="muted" style="margin-top:14px">No app or agent changed much${s.onsetDay ? " around then" : ""}.</p>`}
    <h3 class="fc-h">The Mac itself: the usual causes of a slow Mac</h3>
    <div class="sd-checks">${s.checks.sort((a, b) => b.bad - a.bad).map(checkRow).join("")}</div>
    ${asks.length ? `<div class="callout"><b>Next:</b><ul class="asks">${asks.map(a => `<li>${a}</li>`).join("")}</ul></div>` : ""}
  </div>`;
}
function wireSlowdown() { view().querySelectorAll(".slow [data-tip]").forEach(el => { el.onmousemove = e => showTip(e, el.dataset.tip); el.onmouseleave = hideTip; }); }
