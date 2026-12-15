// System Sentinel Fleet: the order forecast on the Refresh page.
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
let fcH = 12, fcQ = 0;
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
function quarterChart(qs, rows) {
  const models = LINEUP.filter(x => rows.some(r => r.spec.model === x));
  const maxN = Math.max(1, ...qs.map(q => q.rows.length));
  return `<div class="fc-cols" style="--n:${qs.length}">${qs.map(q => {
    const segs = models.map(x => { const n = q.rows.filter(r => r.spec.model === x).length; return n ? `<i style="height:${(n / maxN * 100).toFixed(1)}%;background:var(${x.color})" data-tip="${esc(`<b>${x.name} ${x.chip}</b><div>${n} in ${q.name}</div>`)}"></i>` : ""; }).join("");
    const spend = q.rows.reduce((a, r) => a + r.spec.price, 0);
    return `<button class="fc-col ${q.i === fcQ ? "on" : ""}" data-fcq="${q.i}">
      <span class="fc-n">${q.rows.length}</span><span class="fc-spend">${q.rows.length ? usd(spend) : "–"}</span>
      <span class="fc-bar">${segs}</span>
      <b>${q.i === 0 ? "This quarter" : q.name}</b><span class="sub">${q.rows.length ? (q.i === 0 ? "order now" : `order from ${monthName(q.start)}`) : "nothing to order"}</span></button>`;
  }).join("")}</div>
  <div class="due-legend">${models.map(x => `<span class="cause"><i style="background:var(${x.color})"></i>${x.name} ${x.chip}</span>`).join("")}</div>`;
}

function forecastCard(macs) {
  const all = forecastRows(macs);
  const rows = all.filter(r => r.order < fcH);
  const qs = quarters(fcH).map(q => ({ ...q, rows: [] }));
  // Each Mac goes in the quarter its order month falls in.
  qs.forEach((q, k) => { const nxt = qs[k + 1]; q.rows = rows.filter(r => r.order >= (k ? q.from : 0) && (!nxt || r.order < nxt.from)); });
  if (!qs.some(q => q.i === fcQ)) fcQ = 0;
  const sel = qs.find(q => q.i === fcQ) || qs[0];
  const spend = rows.reduce((a, r) => a + r.spec.price, 0);
  const in12 = all.filter(r => r.order < 12), now = qs[0] ? qs[0].rows : [];
  const neo = rows.filter(r => r.spec.model.rung === -1).length;
  const configs = list => { const g = new Map(); for (const r of list) { if (!g.has(r.spec.config)) g.set(r.spec.config, []); g.get(r.spec.config).push(r); } return [...g.entries()].sort((a, b) => b[1].length - a[1].length); };
  const top = configs(rows)[0];
  const modelParts = tally(rows, r => r.spec.label, l => (LINEUP.find(x => `${x.name} ${x.chip}` === l) || {}).color || "--dns");
  const memParts = tally(rows, r => `${r.spec.mem} GB`).sort((a, b) => parseInt(a.label) - parseInt(b.label)).map((p, i) => ({ ...p, color: FC_PAL[i % FC_PAL.length] }));
  const diskParts = tally(rows, r => gbTxt(r.spec.disk)).sort((a, b) => parseFloat(a.label) * (/TB/.test(a.label) ? 1024 : 1) - parseFloat(b.label) * (/TB/.test(b.label) ? 1024 : 1)).map((p, i) => ({ ...p, color: FC_PAL[(i + 3) % FC_PAL.length] }));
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

  return `<div class="card accent forecast" style="--c:var(--accent)">${cardHead("Order forecast", `Which Macs to order, and when, for the next ${HORIZONS.find(h => h[0] === fcH)[1]}. Each Mac is sized from how its person really uses it today. Apple US prices before tax, ${LINEUP_DATE}.`, segBtns(HORIZONS, fcH, "fch"))}
    <div class="fc-kpis">
      <div><span>Order this quarter</span><b>${now.length}</b><small>${usd(now.reduce((a, r) => a + r.spec.price, 0))}</small></div>
      <div><span>Next 12 months</span><b>${in12.length}</b><small>${usd(in12.reduce((a, r) => a + r.spec.price, 0))} · ${f0(in12.length / Math.max(1, macs.length) * 100)}% of the fleet</small></div>
      <div><span>In the next ${HORIZONS.find(h => h[0] === fcH)[1]}</span><b>${rows.length}</b><small>${usd(spend)} · average ${usd(rows.length ? spend / rows.length : 0)}</small></div>
      <div><span>Most ordered</span><b class="fc-txt">${top ? esc(top[0]) : "–"}</b><small>${top ? `${top[1].length} of ${rows.length}` : ""}</small></div>
      <div><span>MacBook Neo is enough</span><b>${neo}</b><small>light users who fit in 8 GB</small></div>
    </div>
    <h3 class="fc-h">When to order: Macs and spend per quarter</h3>
    <p class="muted">Ordered a month before each Mac falls due. Click a quarter for its shopping list.</p>
    ${quarterChart(qs, rows)}
    <div class="fc-shop">
      <h3 class="fc-h">${sel.i === 0 ? "This quarter" : sel.name}: order ${sel.rows.length} Mac${sel.rows.length === 1 ? "" : "s"}, ${usd(sel.rows.reduce((a, r) => a + r.spec.price, 0))}</h3>
      ${sel.rows.length ? `<table class="fc-table"><thead><tr><th>Qty</th><th>Mac to order</th><th>Each</th><th>Total</th><th>Replacing</th></tr></thead><tbody>
        ${configs(sel.rows).map(([c, rs]) => `<tr><td><b class="fc-qty">${rs.length}×</b></td><td><span class="fc-dot" style="background:var(${rs[0].spec.model.color})"></span><b>${esc(c)}</b></td><td>${usd(rs[0].spec.price)}</td><td><b>${usd(rs[0].spec.price * rs.length)}</b></td>
          <td><details><summary>${rs.length} ${rs.length === 1 ? "person" : "people"}</summary><ul class="fc-who">${rs.map(r => `<li><a href="#mac/${esc(r.m.serial)}"><b>${esc(r.m.person)}</b></a> <span class="muted">${esc(r.m.department || "")}, ${esc(r.m.office || "")} · now ${esc(chipGen(r.m.chip))} ${f0(r.m.memgb)} GB / ${gbTxt(r.m.total_gb || r.m.diskgb || 0)} · ${r.due ? `due in ${r.due} months` : "due now"}</span><div class="sub">Why replace: ${esc(r.reason)}. Why this Mac: ${esc(r.spec.why)}.</div></li>`).join("")}</ul></details></td></tr>`).join("")}
      </tbody></table>` : `<p class="empty">Nothing to order this quarter.</p>`}
    </div>
    <h3 class="fc-h">What to order</h3>
    <div class="fc-donuts order">
      ${donut("Model", modelParts)}
      ${donut("Memory", memParts)}
      ${donut("Storage", diskParts)}
      ${donut("Why they are replaced", whyParts)}
    </div>
    <h3 class="fc-h">Where they go</h3>
    <div class="fc-donuts">
      ${donut("By department", by("department"))}
      ${donut("By office", by("office"))}
      <div class="fc-donut wide"><h3>Spend by department</h3>${deptSpend.map(d => `<div class="fc-hbar"><span>${esc(d.d)}</span><span class="fc-track"><i style="width:${(d.v / maxDept * 100).toFixed(1)}%"></i></span><b>${usd(d.v)}</b><small>${d.n} Mac${d.n === 1 ? "" : "s"}</small></div>`).join("") || `<p class="empty">Nothing.</p>`}</div>
    </div>
    <div class="fc-donuts two">
      <div class="fc-donut wide"><h3>Memory: today's Mac → the one to order</h3><p class="muted">Memory in Apple silicon cannot be added later, so it is sized now.</p>${stepRows.map(([k, n]) => `<div class="fc-hbar"><span>${k}</span><span class="fc-track"><i style="width:${(n / maxStep * 100).toFixed(1)}%;background:var(--mem)"></i></span><b>${n}</b></div>`).join("") || `<p class="empty">Nothing.</p>`}</div>
      <div class="fc-donut wide"><h3>Office by quarter</h3><p class="muted">Macs to deliver to each office: plan the swaps and the data moves.</p>
        <table class="fc-heat"><thead><tr><th></th>${qs.map(q => `<th>${q.i === 0 ? "Now" : q.name}</th>`).join("")}</tr></thead><tbody>${offices.map(o => `<tr><th>${esc(o)}</th>${qs.map(q => cell(o, q)).join("")}</tr>`).join("")}</tbody></table></div>
    </div>
    <div class="fc-foot"><button class="btn" id="fccsv">Export the order plan (CSV)</button><span class="muted">Every Mac in the forecast: who, what they have, what to order, when, and why.</span></div>
  </div>`;
}

function wireForecast(macs, redraw) {
  const v = view();
  v.querySelectorAll("[data-fch]").forEach(b => b.onclick = () => { fcH = +b.dataset.fch; fcQ = 0; redraw(); });
  v.querySelectorAll("[data-fcq]").forEach(b => b.onclick = () => { fcQ = +b.dataset.fcq; redraw(); });
  v.querySelectorAll(".forecast [data-tip]").forEach(el => { el.onmousemove = e => showTip(e, el.dataset.tip); el.onmouseleave = hideTip; });
  const c = $("#fccsv");
  if (c) c.onclick = () => {
    const rows = forecastRows(macs).filter(r => r.order < fcH), qs = quarters(fcH);
    const qOf = r => { let q = qs[0]; for (const x of qs) if (r.order >= x.from) q = x; return q.i === 0 ? "This quarter" : q.name; };
    csvDownload(`order-forecast-${new Date().toISOString().slice(0, 10)}.csv`, [
      ["Order in", "Order by month", "Due in (months)", "Person", "Serial", "Department", "Office", "Mac now", "Chip now", "Memory now GB", "Disk now GB", "Score",
        "Order model", "Order chip", "Order memory GB", "Order storage GB", "Price USD", "Why replace", "Why this Mac"],
      ...rows.map(r => { const d = new Date(); d.setMonth(d.getMonth() + r.order);
        return [qOf(r), monthName(d), r.due, r.m.person, r.m.serial, r.m.department, r.m.office, macName(r.m.model, r.m.chip), r.m.chip, r.m.memgb, r.m.total_gb || r.m.diskgb, f0(r.m.score),
          r.spec.model.name, r.spec.model.chip, r.spec.mem, r.spec.disk, r.spec.price, r.reason, r.spec.why]; })]);
  };
}
