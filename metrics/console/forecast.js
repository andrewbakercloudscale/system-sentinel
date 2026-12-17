// System Sentinel Fleet: the order forecast on the Inventory and ordering page.
// For every Mac falling due in the next three years: which Mac to buy in its place (model, chip,
// memory, storage), sized from how its person actually uses it, and in which quarter to order it.
// The line-up and prices match the app's Next Mac advice (DeviceAdvisor.swift): Apple US prices
// before tax, November 2026. Loaded before app.js; uses its helpers only when a view runs.

const LINEUP_DATE = "November 2026";
const AIR_MEM = [[16, 0], [24, 200], [32, 400]], AIR_DISK = [[512, 0], [1024, 200], [2048, 600], [4096, 1200]];
const PRO_MEM = [[24, 0], [48, 400], [64, 600]], PRO_DISK = [[1024, 0], [2048, 400], [4096, 1000], [8192, 2200]];
const MAX_MEM = [[36, 0], [64, 600], [128, 1600]], MAX_DISK = [[2048, 0], [4096, 600], [8192, 1800]];
const LINEUP = [
  { name: "MacBook Neo", chip: "A18 Pro", rung: -1, base: 599, mem: [[8, 0]], disk: [[256, 0], [512, 100]], color: "--wifi" },
  { name: "MacBook Air 13-inch", chip: "M5", rung: 0, base: 1099, mem: AIR_MEM, disk: AIR_DISK, color: "--good" },
  { name: "MacBook Pro 14-inch", chip: "M5", rung: 1, base: 1699, mem: AIR_MEM, disk: [[1024, 0], [2048, 400], [4096, 1000]], color: "--cpu" },
  { name: "MacBook Pro 14-inch", chip: "M5 Pro", rung: 2, base: 2199, mem: PRO_MEM, disk: PRO_DISK, color: "--mem" },
  { name: "MacBook Pro 14-inch", chip: "M5 Max", rung: 3, base: 3599, mem: MAX_MEM, disk: MAX_DISK, color: "--net" },
];
const LEAD_MONTHS = 1;            // order a month before the Mac falls due
const HORIZONS = [[6, "6 months"], [12, "12 months"], [24, "2 years"], [36, "3 years"]];
const FC_PAL = ["--accent", "--cpu", "--mem", "--heat", "--wifi", "--net", "--lan", "--good", "--warn", "--dns"];
let fcH = 12, fcQ = 0, fcConf = 95;
const CONFS = [[50, "50%"], [80, "80%"], [90, "90%"], [95, "95%"], [99, "99%"]];
const Z = { 50: 0, 80: 0.8416, 90: 1.2816, 95: 1.6449, 99: 2.3263 };

// ---------------- new joiners: growth, not replacements ----------------
// From the day each Mac first reported: a person's first Mac is a new joiner (a new hire, or someone
// moving to a Mac). A person's second Mac is a replacement and is left out. The first 45 days of data
// are the roll-out (everyone appears at once), so they are left out too. Complete months only.
function joinerHistory(first) {
  if (!first || !first.length) return null;
  const day = s => new Date(s + "T00:00:00");
  const start = new Date(Math.min(...first.map(r => +day(r.first))) + 45 * 864e5);
  const now = new Date(), end = new Date(now.getFullYear(), now.getMonth(), 1);
  const m0 = new Date(start.getFullYear(), start.getMonth() + (start.getDate() > 1 ? 1 : 0), 1);
  const months = [];
  for (let d = new Date(m0); d < end; d = new Date(d.getFullYear(), d.getMonth() + 1, 1)) months.push(d);
  const byPerson = new Map();
  for (const r of first) { const k = r.person || r.serial; if (!byPerson.has(k)) byPerson.set(k, []); byPerson.get(k).push(day(r.first)); }
  const counts = months.map(() => 0);
  let replaced = 0;
  for (const ds of byPerson.values()) {
    ds.sort((a, b) => a - b);
    replaced += ds.filter(d => d >= m0 && d < end).length - (ds[0] >= m0 && ds[0] < end ? 1 : 0);
    const i = months.findIndex((m, k) => ds[0] >= m && (k === months.length - 1 ? ds[0] < end : ds[0] < months[k + 1]));
    if (i >= 0) counts[i]++;
  }
  const n = counts.length, mean = n ? counts.reduce((a, b) => a + b, 0) / n : 0;
  const v = n > 1 ? counts.reduce((a, c) => a + (c - mean) ** 2, 0) / (n - 1) : mean;
  return { months, counts, n, mean, varr: Math.max(mean, v), total: counts.reduce((a, b) => a + b, 0), replaced };
}
// Joiners to stock for `months` months, at the chosen confidence: a Poisson count while the history
// looks like one, otherwise a normal spread from the months' own variation (busy hiring months).
function joinersAt(h, months, conf = fcConf) {
  if (!h || h.n < 2 || months <= 0) return 0;
  const lam = h.mean * months, p = conf / 100;
  if (lam <= 0) return 0;
  if (h.varr <= h.mean * 1.2 && lam < 500) {
    let k = 0, pk = Math.exp(-lam), c = pk;
    while (c < p && k < 100000) { k++; pk *= lam / k; c += pk; }
    return k;
  }
  return Math.max(0, Math.ceil(lam + Z[conf] * Math.sqrt(h.varr * months)));
}
const usd = v => "$" + Math.round(v).toLocaleString();
const gbTxt = g => (g >= 1024 ? `${g / 1024} TB` : `${g} GB`);

// The Mac to buy for this person: the least that does their work as well as today, or better
// where today's Mac is short. Same rules as the app's "Budget" pick.
function orderSpec(m) {
  const ram = m.memgb || 8, awake = Math.max(m.awake_min || 0, 1);
  const pressure = ((m.warn_min || 0) + (m.crit_min || 0)) / awake;
  const short = pressure >= 0.05 || (m.res && m.res.mem < 70);
  const need = ram * (m.mem_used || 0) / 100 + (m.swap_max || 0) / 1024 * 0.5;
  const busy = m.cpu_p95 || 0, hot = (m.hot_min || 0) / awake;
  let rung = 0, why;
  if (busy >= 75) { rung = 2; why = `busy hours keep the processor ${f0(busy)}% busy: a Pro chip has the cores to spare`; }
  else if (busy >= 50 || hot >= 0.05) { rung = 1; why = hot >= 0.05 ? `it runs hot ${f0(hot * 100)}% of the time: a MacBook Pro's fans hold full speed` : `busy hours keep the processor ${f0(busy)}% busy: a MacBook Pro's fans hold full speed`; }
  else why = `light to moderate work (processor ${f0(busy)}% at busy times)`;
  const memWant = short ? Math.max(need, ram) * 1.25 : need;
  const used = Math.max(0, (m.total_gb || m.diskgb || 256) - (m.free_gb || 0));
  const diskWant = Math.max((used + Math.max(0, Math.min(m.growth || 0, 3)) * 365) * 1.25, used * 1.1);
  const neo = rung === 0 && busy < 30 && !short && (ram <= 8.5 ? pressure < 0.025 : need <= 6.5) && diskWant <= 512;
  if (neo) { rung = -1; why = `light work that fits in 8 GB (processor ${f0(busy)}% at busy times, memory rarely low)`; }
  // The fewest steps up that give the memory: a Pro chip if 32 GB on the base chip is not enough.
  let mdl = LINEUP.find(x => x.rung === rung);
  while (mdl.rung < 3 && memWant > mdl.mem[mdl.mem.length - 1][0]) mdl = LINEUP.find(x => x.rung === mdl.rung + 1);
  const mem = mdl.mem.find(([g]) => g >= memWant) || mdl.mem[mdl.mem.length - 1];
  const disk = mdl.disk.find(([g]) => g >= diskWant) || mdl.disk[mdl.disk.length - 1];
  const memWhy = short ? `${ram} GB ran low ${f0(pressure * 100)}% of the time` : `busy times use about ${f0(need)} GB`;
  return { model: mdl, label: `${mdl.name} ${mdl.chip}`, mem: mem[0], disk: disk[0], price: mdl.base + mem[1] + disk[1],
    config: `${mdl.name} ${mdl.chip} · ${mem[0]} GB · ${gbTxt(disk[0])}`, why: `${why}; ${memWhy}; ${f0(used)} GB on the disk` };
}

// When to order: the month the Mac falls due (its replacement reason, or five years from its chip),
// less the lead time. Months from now.
function dueMonths(m) {
  const r = replaceIn(m), y = chipYear(m.chip);
  const life = y == null ? 99 : LIFE_MONTHS - ((new Date().getFullYear() - y) * 12 + new Date().getMonth() - 5);
  const due = Math.max(0, Math.min(r.due, life));
  const reason = r.due <= life && r.why ? r.why : chipGen(m.chip) === "Intel" ? "Intel: replace with Apple silicon" : `${chipGen(m.chip)}, five years old`;
  const kind = /Intel/.test(reason) ? "Intel" : /struggling/.test(reason) ? "Struggling now" : /memory|strain/.test(reason) ? "Short of memory or straining" : /disk/.test(reason) ? "Disk too small" : "Age (5 years)";
  return { due, order: Math.max(0, due - LEAD_MONTHS), reason, kind };
}

function quarters(n) {
  // Calendar quarters from this one, n months ahead.
  const now = new Date(), out = [];
  const q0 = Math.floor(now.getMonth() / 3);
  for (let i = 0; i * 3 < n + 3; i++) {
    const q = q0 + i, y = now.getFullYear() + Math.floor(q / 4), qi = q % 4;
    const start = new Date(y, qi * 3, 1), end = new Date(y, qi * 3 + 3, 0);
    out.push({ i, name: `Q${qi + 1} ${y}`, start, end, from: i ? (start.getFullYear() - now.getFullYear()) * 12 + start.getMonth() - now.getMonth() : 0 });
  }
  return out.filter(q => q.from < n);
}
const monthName = d => d.toLocaleDateString(undefined, { month: "short", year: "numeric" });

function forecastRows(macs) {
  return macs.map(m => ({ m, ...dueMonths(m), spec: orderSpec(m) })).sort((a, b) => a.order - b.order || a.m.score - b.m.score);
}

// ---------------- charts ----------------
function donut(title, parts, opts = {}) {
  // parts: [{label, n, color, tip}]
  const total = parts.reduce((a, p) => a + p.n, 0);
  if (!total) return `<div class="fc-donut"><h3>${title}</h3><p class="empty">Nothing in this period.</p></div>`;
  const R = 52, r = 32, C = 60;
  let a0 = -Math.PI / 2, arcs = "";
  for (const p of parts.filter(p => p.n)) {
    const a1 = a0 + p.n / total * Math.PI * 2, big = a1 - a0 > Math.PI ? 1 : 0;
    const pt = (rad, a) => `${(C + rad * Math.cos(a)).toFixed(2)} ${(C + rad * Math.sin(a)).toFixed(2)}`;
    const d = p.n === total ? `M ${pt(R, 0)} A ${R} ${R} 0 1 1 ${pt(R, Math.PI)} A ${R} ${R} 0 1 1 ${pt(R, 0)} M ${pt(r, 0)} A ${r} ${r} 0 1 0 ${pt(r, Math.PI)} A ${r} ${r} 0 1 0 ${pt(r, 0)} Z`
      : `M ${pt(R, a0)} A ${R} ${R} 0 ${big} 1 ${pt(R, a1)} L ${pt(r, a1)} A ${r} ${r} 0 ${big} 0 ${pt(r, a0)} Z`;
    arcs += `<path d="${d}" fill="var(${p.color})" fill-rule="evenodd" data-tip="${esc(`<b>${esc(p.label)}</b><div>${p.n} Mac${p.n === 1 ? "" : "s"}, ${f0(p.n / total * 100)}%${p.tip ? ` · ${p.tip}` : ""}</div>`)}"/>`;
    a0 = a1;
  }
  return `<div class="fc-donut"><h3>${title}</h3><div class="fc-donut-body"><svg viewBox="0 0 120 120" width="132" height="132">${arcs}
    <text x="60" y="58" text-anchor="middle" class="fc-dn">${opts.centre ?? total}</text><text x="60" y="75" text-anchor="middle" class="fc-dl">${opts.centreSub ?? "Macs"}</text></svg>
    <ul>${parts.filter(p => p.n).map(p => `<li><i style="background:var(${p.color})"></i><span>${esc(p.label)}</span><b>${p.n}</b><small>${f0(p.n / total * 100)}%</small></li>`).join("")}</ul></div></div>`;
}
function tally(rows, key, colorOf) {
  const g = new Map();
  for (const r of rows) { const k = key(r); g.set(k, (g.get(k) || 0) + 1); }
  return [...g.entries()].sort((a, b) => b[1] - a[1]).map(([label, n], i) => ({ label, n, color: colorOf ? colorOf(label, i) : FC_PAL[i % FC_PAL.length] }));
}

// Quarterly columns, stacked by model, with the budget on top.
function quarterChart(qs, rows, jSpec) {
  const models = LINEUP.filter(x => rows.some(r => r.spec.model === x));
  const maxN = Math.max(1, ...qs.map(q => q.rows.length + (q.joiners || 0)));
  return `<div class="fc-cols" style="--n:${qs.length}">${qs.map(q => {
    const segs = models.map(x => { const n = q.rows.filter(r => r.spec.model === x).length; return n ? `<i style="height:${(n / maxN * 100).toFixed(1)}%;background:var(${x.color})" data-tip="${esc(`<b>Replacing: ${x.name} ${x.chip}</b><div>${n} in ${q.name}</div>`)}"></i>` : ""; }).join("");
    const j = q.joiners || 0, total = q.rows.length + j;
    const jseg = j ? `<i class="fc-new" style="height:${(j / maxN * 100).toFixed(1)}%" data-tip="${esc(`<b>New joiners: ${j}</b><div>Growth, not replacements: new hires or people moving to a Mac. Enough stock ${fcConf}% of the time.</div>`)}"></i>` : "";
    const spend = q.rows.reduce((a, r) => a + r.spec.price, 0) + j * (jSpec ? jSpec.price : 0);
    return `<button class="fc-col ${q.i === fcQ ? "on" : ""}" data-fcq="${q.i}">
      <span class="fc-n">${total}</span><span class="fc-spend">${total ? usd(spend) : "–"}</span>
      <span class="fc-split">${q.rows.length} replace · ${j} new</span>
      <span class="fc-bar">${segs}${jseg}</span>
      <b>${q.i === 0 ? "This quarter" : q.name}</b><span class="sub">${total ? (q.i === 0 ? "order now" : `order from ${monthName(q.start)}`) : "nothing to order"}</span></button>`;
  }).join("")}</div>
  <div class="due-legend">${models.map(x => `<span class="cause"><i style="background:var(${x.color})"></i>Replacing: ${x.name} ${x.chip}</span>`).join("")}${qs.some(q => q.joiners) ? `<span class="cause"><i class="fc-new"></i>New joiners (growth)</span>` : ""}</div>`;
}

// The Mac a new joiner gets: what recent joiners needed most often, else the standard MacBook Air.
function joinerSpec(macs, first) {
  const recent = new Set((first || []).slice().sort((a, b) => (a.first < b.first ? 1 : -1)).slice(0, 50).map(r => r.serial));
  const g = new Map();
  for (const m of macs.filter(m => recent.has(m.serial))) { const sp = orderSpec(m); if (!g.has(sp.config)) g.set(sp.config, []); g.get(sp.config).push(sp); }
  const top = [...g.values()].sort((a, b) => b.length - a.length)[0];
  if (top) return top[0];
  const mdl = LINEUP[1];
  return { model: mdl, label: `${mdl.name} ${mdl.chip}`, mem: mdl.mem[0][0], disk: mdl.disk[0][0], price: mdl.base, config: `${mdl.name} ${mdl.chip} · ${mdl.mem[0][0]} GB · ${gbTxt(mdl.disk[0][0])}` };
}

function forecastCard(macs, first) {
  const all = forecastRows(macs);
  const hist = joinerHistory(first), jSpec = joinerSpec(macs, first);
  const rows = all.filter(r => r.order < fcH);
  const qs = quarters(fcH).map(q => ({ ...q, rows: [] }));
  // Each Mac goes in the quarter its order month falls in.
  qs.forEach((q, k) => { const nxt = qs[k + 1]; q.rows = rows.filter(r => r.order >= (k ? q.from : 0) && (!nxt || r.order < nxt.from));
    // Months of this quarter inside the horizon (the first is only what is left of this quarter).
    q.months = Math.max(0, Math.min(nxt ? nxt.from : fcH, fcH) - (k ? q.from : 0)) || (k ? 0 : Math.max(1, 3 - new Date().getMonth() % 3));
    q.joiners = joinersAt(hist, q.months); });
  const jH = joinersAt(hist, fcH), jMean = hist ? hist.mean * fcH : 0;
  if (!qs.some(q => q.i === fcQ)) fcQ = 0;
  const sel = qs.find(q => q.i === fcQ) || qs[0];
  const spend = rows.reduce((a, r) => a + r.spec.price, 0), jSpend = jH * jSpec.price;
  const in12 = all.filter(r => r.order < 12), now = qs[0] ? qs[0].rows : [];
  const neo = rows.filter(r => r.spec.model.rung === -1).length;
  const configs = list => { const g = new Map(); for (const r of list) { if (!g.has(r.spec.config)) g.set(r.spec.config, []); g.get(r.spec.config).push(r); } return [...g.entries()].sort((a, b) => b[1].length - a[1].length); };
  const top = configs(rows)[0];
  const modelParts = tally(rows, r => r.spec.label, l => (LINEUP.find(x => `${x.name} ${x.chip}` === l) || {}).color || "--dns");
  const memParts = tally(rows, r => `${r.spec.mem} GB memory`).sort((a, b) => parseInt(a.label) - parseInt(b.label)).map((p, i) => ({ ...p, color: FC_PAL[i % FC_PAL.length] }));
  const diskParts = tally(rows, r => `${gbTxt(r.spec.disk)} disk`).sort((a, b) => parseFloat(a.label) * (/TB/.test(a.label) ? 1024 : 1) - parseFloat(b.label) * (/TB/.test(b.label) ? 1024 : 1)).map((p, i) => ({ ...p, color: FC_PAL[(i + 3) % FC_PAL.length] }));
  const whyParts = tally(rows, r => r.kind, l => ({ "Intel": "--bad", "Struggling now": "--due1", "Short of memory or straining": "--mem", "Disk too small": "--lan", "Age (5 years)": "--dns" }[l]));
  const by = k => tally(rows, r => r.m[k] || "Unknown");
  // Memory now → memory ordered.
  const steps = new Map();
  for (const r of rows) { const k = `${f0(r.m.memgb)} GB → ${r.spec.mem} GB`; steps.set(k, (steps.get(k) || 0) + 1); }
  const stepRows = [...steps.entries()].sort((a, b) => b[1] - a[1]);
  const maxStep = Math.max(1, ...stepRows.map(s => s[1]));
  // Spend by department, stacked over the horizon.
  const deptSpend = [...new Set(rows.map(r => r.m.department || "Unknown"))].map(d => ({ d, v: rows.filter(r => (r.m.department || "Unknown") === d).reduce((a, r) => a + r.spec.price, 0), n: rows.filter(r => (r.m.department || "Unknown") === d).length })).sort((a, b) => b.v - a.v);
  const maxDept = Math.max(1, ...deptSpend.map(d => d.v));
  const offices = [...new Set(rows.map(r => r.m.office || "Unknown"))].sort();
  const cell = (o, q) => { const n = q.rows.filter(r => (r.m.office || "Unknown") === o).length; return `<td class="${n ? "on" : ""}" style="--a:${n ? 0.15 + 0.85 * n / Math.max(1, ...qs.map(x => x.rows.length)) : 0}">${n || ""}</td>`; };

  const hName = HORIZONS.find(h => h[0] === fcH)[1], j0 = qs[0] ? qs[0].joiners : 0;
  const jNote = !hist || hist.n < 2 ? `Not enough history yet to forecast new joiners: it needs two complete months after the roll-out.`
    : `<b>New joiners</b> are growth: a person's first Mac, so new hires or people moving from Windows (the reports can't tell those two apart). Replacements are left out. From ${hist.total} joiners in the last ${hist.n} complete months, about ${hist.mean.toFixed(1)} a month. Stocking <b>${jH}</b> over ${hName} has enough on the shelf ${fcConf}% of the time; the average would be ${f0(jMean)}. Each quarter is stocked to ${fcConf}% on its own, so the quarters add up to a little more than that.`;
  return `<div class="card accent forecast" style="--c:var(--accent)">${cardHead("Order forecast", `Which Macs to order, and when, for the next ${hName}: replacements for today's Macs, plus stock for new joiners. Each replacement is sized from how its person really uses their Mac today. Apple US prices before tax, ${LINEUP_DATE}.`, segBtns(HORIZONS, fcH, "fch"))}
    <div class="fc-conf"><span>Stock for new joiners with confidence</span>${segBtns(CONFS, fcConf, "fcc")}<small>Higher means more spare stock and less chance of running out. 95% is the default.</small></div>
    <div class="callout">${jNote}</div>
    <div class="fc-kpis">
      <div><span>Order this quarter</span><b>${now.length + j0}</b><small>${now.length} replace + ${j0} new joiners · ${usd(now.reduce((a, r) => a + r.spec.price, 0) + j0 * jSpec.price)}</small></div>
      <div><span>Replacements, ${hName}</span><b>${rows.length}</b><small>${usd(spend)} · ${f0(rows.length / Math.max(1, macs.length) * 100)}% of the fleet</small></div>
      <div><span>New joiners (growth), ${hName}</span><b>${jH}</b><small>${fcConf}% confidence · ${usd(jSpend)} · each a ${esc(jSpec.config)}</small></div>
      <div><span>Total, ${hName}</span><b>${rows.length + jH}</b><small>${usd(spend + jSpend)}</small></div>
      <div><span>Most ordered</span><b class="fc-txt">${top ? esc(top[0]) : "–"}</b><small>${top ? `${top[1].length} of ${rows.length}` : ""}</small></div>
      <div><span>MacBook Neo is enough</span><b>${neo}</b><small>light users who fit in 8 GB</small></div>
    </div>
    <h3 class="fc-h">When to order: Macs and spend per quarter</h3>
    <p class="muted">Replacements are ordered a month before each Mac falls due; new joiners are stock for that quarter. Click a quarter for its shopping list.</p>
    ${quarterChart(qs, rows, jSpec)}
    <div class="fc-shop">
      <h3 class="fc-h">${sel.i === 0 ? "This quarter" : sel.name}: order ${sel.rows.length + sel.joiners} Mac${sel.rows.length + sel.joiners === 1 ? "" : "s"}, ${usd(sel.rows.reduce((a, r) => a + r.spec.price, 0) + sel.joiners * jSpec.price)}</h3>
      ${sel.rows.length || sel.joiners ? `<table class="fc-table"><thead><tr><th>Qty</th><th>Mac to order</th><th>Each</th><th>Total</th><th>For</th></tr></thead><tbody>
        ${sel.joiners ? `<tr class="fc-newrow"><td><b class="fc-qty">${sel.joiners}×</b></td><td><span class="fc-dot fc-new"></span><b>${esc(jSpec.config)}</b></td><td>${usd(jSpec.price)}</td><td><b>${usd(jSpec.price * sel.joiners)}</b></td><td><b>New joiners (growth)</b><div class="sub">Stock for new hires or people moving to a Mac, ${fcConf}% confidence. Not named yet.</div></td></tr>` : ""}
        ${configs(sel.rows).map(([c, rs]) => `<tr><td><b class="fc-qty">${rs.length}×</b></td><td><span class="fc-dot" style="background:var(${rs[0].spec.model.color})"></span><b>${esc(c)}</b></td><td>${usd(rs[0].spec.price)}</td><td><b>${usd(rs[0].spec.price * rs.length)}</b></td>
          <td><details><summary>${rs.length} ${rs.length === 1 ? "person" : "people"}</summary><ul class="fc-who">${rs.map(r => `<li><a href="#mac/${esc(r.m.serial)}"><b>${esc(r.m.person)}</b></a> <span class="muted">${esc(r.m.department || "")}, ${esc(r.m.office || "")} · now ${esc(chipGen(r.m.chip))} ${f0(r.m.memgb)} GB / ${gbTxt(r.m.total_gb || r.m.diskgb || 0)} · ${r.due ? `due in ${r.due} months` : "due now"}</span><div class="sub">Why replace: ${esc(r.reason)}. Why this Mac: ${esc(r.spec.why)}.</div></li>`).join("")}</ul></details></td></tr>`).join("")}
      </tbody></table>` : `<p class="empty">Nothing to order this quarter.</p>`}
    </div>
    <h3 class="fc-h">What to order: the replacement Macs by model, memory and disk size (new-joiner stock is in the table above)</h3>
    <div class="fc-donuts order">
      ${donut("Model of each replacement Mac", modelParts, { centreSub: "to replace" })}
      ${donut("Memory in each replacement Mac", memParts, { centreSub: "to replace" })}
      ${donut("Disk size (capacity) of each replacement Mac", diskParts, { centreSub: "to replace" })}
      ${donut("Why each Mac is replaced", whyParts, { centreSub: "to replace" })}
    </div>
    <h3 class="fc-h">Where the replacement Macs go: the departments and offices of the people getting them</h3>
    <div class="fc-donuts">
      ${donut("Replacement Macs by department", by("department"), { centreSub: "to replace" })}
      ${donut("Replacement Macs by office", by("office"), { centreSub: "to replace" })}
      <div class="fc-donut wide"><h3>Spend on replacement Macs by department</h3>${deptSpend.map(d => `<div class="fc-hbar"><span>${esc(d.d)}</span><span class="fc-track"><i style="width:${(d.v / maxDept * 100).toFixed(1)}%"></i></span><b>${usd(d.v)}</b><small>${d.n} Mac${d.n === 1 ? "" : "s"}</small></div>`).join("") || `<p class="empty">Nothing.</p>`}</div>
    </div>
    <div class="fc-donuts two">
      <div class="fc-donut wide"><h3>Memory: today's Mac → the one to order</h3><p class="muted">Memory in Apple silicon cannot be added later, so it is sized now.</p>${stepRows.map(([k, n]) => `<div class="fc-hbar"><span>${k}</span><span class="fc-track"><i style="width:${(n / maxStep * 100).toFixed(1)}%;background:var(--mem)"></i></span><b>${n}</b></div>`).join("") || `<p class="empty">Nothing.</p>`}</div>
      <div class="fc-donut wide"><h3>Office by quarter</h3><p class="muted">Macs to deliver to each office: plan the swaps and the data moves.</p>
        <table class="fc-heat"><thead><tr><th></th>${qs.map(q => `<th>${q.i === 0 ? "Now" : q.name}</th>`).join("")}</tr></thead><tbody>${offices.map(o => `<tr><th>${esc(o)}</th>${qs.map(q => cell(o, q)).join("")}</tr>`).join("")}</tbody></table></div>
    </div>
    <div class="fc-foot"><button class="btn" id="fccsv">Export the order plan (CSV)</button><span class="muted">Every Mac in the forecast: who, what they have, what to order, when, and why.</span></div>
  </div>`;
}

function wireForecast(macs, redraw, first) {
  const v = view();
  v.querySelectorAll("[data-fcc]").forEach(b => b.onclick = () => { fcConf = +b.dataset.fcc; redraw(); });
  v.querySelectorAll("[data-fch]").forEach(b => b.onclick = () => { fcH = +b.dataset.fch; fcQ = 0; redraw(); });
  v.querySelectorAll("[data-fcq]").forEach(b => b.onclick = () => { fcQ = +b.dataset.fcq; redraw(); });
  v.querySelectorAll(".forecast [data-tip]").forEach(el => { el.onmousemove = e => showTip(e, el.dataset.tip); el.onmouseleave = hideTip; });
  const c = $("#fccsv");
  if (c) c.onclick = () => {
    const rows = forecastRows(macs).filter(r => r.order < fcH), qs = quarters(fcH);
    const hist = joinerHistory(first), js = joinerSpec(macs, first);
    const qOf = r => { let q = qs[0]; for (const x of qs) if (r.order >= x.from) q = x; return q.i === 0 ? "This quarter" : q.name; };
    csvDownload(`order-forecast-${new Date().toISOString().slice(0, 10)}.csv`, [
      ["Order in", "Order by month", "Due in (months)", "Person", "Serial", "Department", "Office", "Mac now", "Chip now", "Memory now GB", "Disk now GB", "Score",
        "Order model", "Order chip", "Order memory GB", "Order storage GB", "Price USD", "Why replace", "Why this Mac"],
      ...rows.map(r => { const d = new Date(); d.setMonth(d.getMonth() + r.order);
        return [qOf(r), monthName(d), r.due, r.m.person, r.m.serial, r.m.department, r.m.office, macName(r.m.model, r.m.chip), r.m.chip, r.m.memgb, r.m.total_gb || r.m.diskgb, f0(r.m.score),
          r.spec.model.name, r.spec.model.chip, r.spec.mem, r.spec.disk, r.spec.price, r.reason, r.spec.why]; }),
      // New joiners: one line per quarter, unnamed stock at the chosen confidence.
      ...qs.map((q, k) => { const nxt = qs[k + 1]; const mo = Math.max(0, Math.min(nxt ? nxt.from : fcH, fcH) - (k ? q.from : 0)) || (k ? 0 : Math.max(1, 3 - new Date().getMonth() % 3));
        const n = joinersAt(hist, mo); return n ? [k === 0 ? "This quarter" : q.name, monthName(q.start), "", `New joiners ×${n}`, "", "", "", "", "", "", "", "", "",
          js.model.name, js.model.chip, js.mem, js.disk, js.price * n, `Growth: new hires or people moving to a Mac, ${fcConf}% confidence`, "What recent joiners needed most often"] : null; }).filter(Boolean)]);
  };
}
