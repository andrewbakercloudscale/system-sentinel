// Export to PDF: this page, or every page behind an executive summary.
// Each tab is drawn in turn (with the same code and data as on screen), the headline
// figures and the top rows of each card are lifted out, and the result opens as a
// print-ready page: the browser's "Save as PDF" turns it into a file.

const REPORT_TABS = [
  ["overview", "Overview", () => overview()],
  ["urgent", "Urgent Attention", () => urgentView()],
  ["calls", "Call list", () => callsView()],
  ["refresh", "Refresh", () => refreshView()],
  ["issues", "Issues", () => issuesView()],
  ["network", "Network", () => networkView()],
  ["apps", "Apps", () => { appsTab = "usage"; return appsView(); }],
  ["processes", "Processes", () => processesView()],
  ["security", "Security", () => securityView()],
  ["power", "Power", () => powerView()],
  ["hardware", "Mac types", () => hardwareView()],
  ["insights", "Insights", () => insightsView()],
];
const ROWS_PER_CARD = 5, CARDS_PER_TAB = 8;

const clean = el => (el ? strip(el).innerText.replace(/\bShow who\b|\bShow \d+ more.*$/gm, "").replace(/[ \t]+/g, " ").replace(/\n{2,}/g, "\n").trim() : "");

// innerText of a copy without avatars, buttons and charts. The copy is put on the page for a moment,
// since innerText needs layout to keep line breaks.
function strip(el) {
  const c = el.cloneNode(true);
  c.querySelectorAll(".avatar, button, svg, .dbar, .seg, details.pdf-menu").forEach(x => x.remove());
  c.querySelectorAll("input").forEach(x => x.replaceWith(x.type === "checkbox" ? "" : x.value));
  c.style.cssText = "position:absolute;left:-99999px;top:0;width:900px";
  document.body.append(c); setTimeout(() => c.remove());
  return c;
}
// What is worth keeping from one drawn tab.
function harvest(root, rowsPer = ROWS_PER_CARD, cardsPer = CARDS_PER_TAB) {
  const out = { sub: clean(root.querySelector(".page-head p")), kpis: [], tiles: [], cards: [] };
  const hero = root.querySelector(".card.hero");
  if (hero) {
    const lines = clean(hero.querySelector(".meters")).split("\n");
    const meters = []; for (let i = 0; i + 1 < lines.length; i += 2) meters.push({ l: lines[i], v: lines[i + 1] });
    out.hero = { score: (hero.querySelector(".ring")?.getAttribute("aria-label") || "").replace(/\D+/g, ""), delta: clean(hero.querySelector(".delta")), meters };
  }
  root.querySelectorAll(".kpi").forEach(k => {
    const l = clean(k.querySelector(".l")), v = clean(k.querySelector(".v")), s = clean(k.querySelector(".s"));
    if (l && v) out.kpis.push({ l, v, s });
  });
  root.querySelectorAll(".tile").forEach(t => out.tiles.push({ big: clean(t.querySelector(".big")), title: clean(t.querySelector("b")), text: clean(t.querySelector("span:last-child")) }));
  for (const c of root.querySelectorAll(".card:not(.kpi)")) {
    if (out.cards.length >= cardsPer) break;
    if (c.querySelector(".tiles") || c.closest(".kpi")) continue;
    const h = c.querySelector("h2, h3");
    const title = clean(h);
    if (!title) continue;
    const sub = clean(c.querySelector(".card-head p")) || clean(c.querySelector(":scope > p"));
    const callout = clean(c.querySelector(".callout, .verdict"));
    let rows = [];
    // People and item lists: one line each.
    const li = c.querySelectorAll("ul.people > li, ul.urg-people > li, ol.starts > li, ul.flagged > li, ul.incs > li, ul.list > li, .sec-row, .issue-card .person");
    if (li.length) rows = [...li].slice(0, rowsPer).map(x => clean(x).replace(/\n/g, " · "));
    else {
      const tr = c.querySelectorAll("table tbody tr");
      const th = [...c.querySelectorAll("table thead th")].map(x => clean(x));
      if (tr.length) rows = [...tr].slice(0, rowsPer).map(r => [...r.children].slice(0, 6).map((td, i) => (i && th[i] ? `${th[i].toLowerCase()} ` : "") + clean(td).replace(/\n/g, " ")).filter(Boolean).join(" · "));
    }
    // A Urgent Attention item says what to do.
    const todo = [...c.querySelectorAll("p")].map(p => clean(p)).find(t => /^Do:/.test(t));
    if (!rows.length && !callout && !todo && !sub) continue;
    out.cards.push({ title, sub, callout, todo, rows, more: Math.max(0, (li.length || c.querySelectorAll("table tbody tr").length) - rowsPer) });
  }
  return out;
}

// ---------------- executive summary: the fleet on one or two pages ----------------
const EX_COLORS = ["#0f766e", "#3b5bdb", "#9333ea", "#d97706", "#0891b2", "#db2777", "#65a30d", "#dc2626", "#4b5563"];
const exKpi = (l, v, s, tone = "") => `<div class="kpi ${tone}"><span>${esc(l)}</span><b>${esc(String(v))}</b>${s ? `<small>${esc(s)}</small>` : ""}</div>`;
// One horizontal bar split by share, with a legend: [{ name, n }].
function exBar(items, total) {
  total = total || items.reduce((a, x) => a + x.n, 0) || 1;
  const col = i => EX_COLORS[i % EX_COLORS.length];
  return `<div class="hbar">${items.map((x, i) => x.n ? `<i style="flex:${x.n};background:${col(i)}"></i>` : "").join("")}</div>
    <div class="legend">${items.map((x, i) => `<span><i style="background:${col(i)}"></i>${esc(x.name)} <b>${x.n}</b> (${Math.round(x.n / total * 100)}%)</span>`).join("")}</div>`;
}
// Versions over time as one bar a period, newest period last: rows [{ t, v, macs }].
function exTrend(rows, order, max = 8) {
  const ts = [...new Set(rows.map(r => r.t))].sort().slice(-max);
  if (ts.length < 2) return "";
  const col = v => EX_COLORS[order.indexOf(v) % EX_COLORS.length];
  return `<table class="trend">${ts.map(t => { const rs = rows.filter(r => r.t === t), T = rs.reduce((a, r) => a + r.macs, 0) || 1;
    return `<tr><th>${esc(t)}</th><td><div class="hbar thin">${order.map(v => { const n = rs.filter(r => r.v === v).reduce((a, r) => a + r.macs, 0); return n ? `<i style="flex:${n};background:${col(v)}" title="${esc(v)}"></i>` : ""; }).join("")}</div></td>
      <td class="pct">${Math.round(rs.filter(r => r.v === order[order.length - 1]).reduce((a, r) => a + r.macs, 0) / T * 100)}% on ${esc(order[order.length - 1])}</td></tr>`; }).join("")}</table>
    <div class="legend">${order.map(v => `<span><i style="background:${col(v)}"></i>${esc(v)}</span>`).join("")}</div>`;
}
const vsort = vs => [...vs].sort((a, b) => (vlt(a.replace(/^\D+/, ""), b.replace(/^\D+/, "")) ? -1 : 1));
// Keep the newest `n` versions; older ones become "Older".
function lastN(rows, n) {
  const order = vsort([...new Set(rows.map(r => r.v))]);
  if (order.length <= n) return { rows, order };
  const old = new Set(order.slice(0, order.length - n + 1));
  return { rows: rows.map(r => (old.has(r.v) ? { ...r, v: "Older" } : r)), order: ["Older", ...order.filter(v => !old.has(v))] };
}

function execSummary(parts, macs, tr) {
  const P = k => (parts.find(p => p.key === k) || {}).d || { kpis: [], tiles: [], cards: [] };
  const kv = (k, re) => (P(k).kpis.find(x => re.test(x.l)) || {});
  const ov = P("overview"), n = macs.length || 1;
  const pc = x => `${Math.round(x / n * 100)}%`;
  // Age and replacement.
  const ages = macs.map(m => macAge(m)).filter(a => a != null);
  const avgAge = ages.length ? ages.reduce((a, b) => a + b, 0) / ages.length : null;
  const ageB = [["Under 2 years", a => a < 2], ["2 to 3 years", a => a >= 2 && a < 4], ["4 years", a => a === 4], ["5 years and over", a => a >= 5]]
    .map(([name, f]) => ({ name, n: ages.filter(f).length }));
  const gens = new Map(); for (const m of macs) { const g = chipGen(m.chip); gens.set(g, (gens.get(g) || 0) + 1); }
  const genItems = ["Intel", "M1", "M2", "M3", "M4", "M5", "Other"].filter(g => gens.has(g)).map(g => ({ name: g, n: gens.get(g) }));
  const due = macs.map(m => replaceIn(m));
  let cum = 0;
  const forecast = DUE.map(d => { cum += due.filter(r => r.bucket === d.k).length; return { name: d.k === 0 ? "Now" : `By ${d.name}`, n: cum }; });
  const plan = hardwarePlan(macs), spare = macs.filter(m => m.fs.some(x => /Over-specified/.test(x.title)));
  // macOS now and over time.
  const osNow = new Map(); for (const m of macs) { const v = `macOS ${major(m.macos)}`; osNow.set(v, (osNow.get(v) || 0) + 1); }
  const osOrder = vsort([...osNow.keys()]);
  const osRows = (tr.os || []).map(r => ({ t: r.t, v: `macOS ${major(r.macos)}`, macs: num(r.macs) }));
  const osAll = vsort([...new Set([...osOrder, ...osRows.map(r => r.v)])]);
  const behind = macs.filter(m => major(m.macos) && major(m.macos) < major(osOrder[osOrder.length - 1].replace(/^\D+/, ""))).length;
  // Security tools: who is on the newest version, and how that moved.
  // Now: each Mac's latest version this period. Over time: Macs seen on each version each month.
  const secNames = [...new Set(macs.flatMap(m => (m.security || []).map(x => x.name)))];
  const secBlocks = secNames.map(name => {
    const vs = macs.map(m => (m.security || []).find(x => x.name === name)).filter(Boolean).map(x => x.version || "unknown");
    const newest = vsort([...new Set(vs)]).pop();
    const { rows: rs, order } = lastN((tr.sec || []).filter(r => r.name === name).map(r => ({ t: r.t, v: r.version || "unknown", macs: num(r.macs) })), 5);
    return { name: secTool(name).product, T: vs.length, newest, onNew: vs.filter(v => v === newest).length, versions: new Set(vs).size, html: exTrend(rs, order, 6) };
  }).sort((a, b) => b.T - a.T);
  const power = P("power").kpis;
  const urgentHi = kv("urgent", /^High/), urgentMed = kv("urgent", /^Medium/);
  const headline = ["network", "apps", "processes", "issues", "calls", "insights"].map(k => ({ name: (REPORT_TABS.find(t => t[0] === k) || [])[1], ks: P(k).kpis.slice(0, 4) })).filter(x => x.ks.length);
  return `<section class="exec"><h2>Executive summary</h2>
    <div class="kpis">
      ${exKpi("Fleet experience", ov.hero?.score || "–", ov.hero?.delta || "Out of 100")}
      ${exKpi("Macs reporting", n, periodText())}
      ${exKpi("Struggling Macs", kv("overview", /Struggling/).v ?? "–", "Score under 70", +kv("overview", /Struggling/).v ? "bad" : "")}
      ${exKpi("Urgent, high", urgentHi.v ?? 0, `${urgentMed.v ?? 0} medium · ${kv("urgent", /People affected/).v ?? 0} people affected`, +urgentHi.v ? "bad" : "")}
      ${exKpi("Replace now", forecast[0].n, `${pc(forecast[0].n)} of the fleet`, forecast[0].n ? "bad" : "")}
      ${exKpi("Due within 12 months", forecast[4].n, `${pc(forecast[4].n)} of the fleet`)}
      ${exKpi("Average Mac age", avgAge == null ? "–" : `${avgAge.toFixed(1)} years`, `${ageB[3].n} Macs 5 years or older`)}
      ${exKpi("Energy a year", (power.find(k => /year/i.test(k.l)) || {}).v || "–", (power.find(k => /year/i.test(k.l)) || {}).s || "")}
    </div>
    ${ov.hero?.meters?.length ? `<div class="card"><h3>Where experience stands</h3><div class="meters">${ov.hero.meters.map(x => `<span>${esc(x.l)}</span><div class="hbar thin"><i style="flex:${+x.v || 0};background:${+x.v >= 85 ? "#15803d" : +x.v >= 70 ? "#d97706" : "#dc2626"}"></i><i style="flex:${100 - (+x.v || 0)};background:#e5e7eb"></i></div><b>${esc(x.v)}</b>`).join("")}</div></div>` : ""}
    ${ov.tiles.length ? `<div class="card"><h3>What stands out</h3><ul class="stand">${ov.tiles.slice(0, 6).map(t => `<li><b>${esc(t.big)} ${esc(t.title)}</b> ${esc(t.text)}</li>`).join("")}</ul></div>` : ""}
    <div class="two">
      <div class="card"><h3>Mac age</h3><p class="sub">From each Mac's chip. Average ${avgAge == null ? "–" : avgAge.toFixed(1)} years.</p>${exBar(ageB, ages.length)}<p class="sub" style="margin-top:8px">By chip generation</p>${exBar(genItems, n)}</div>
      <div class="card"><h3>Replacement forecast</h3><p class="sub">Running total of Macs to replace: five years from the chip's release, sooner if it already holds its person back.</p>
        <table class="trend">${forecast.map(f => `<tr><th>${esc(f.name)}</th><td><div class="hbar thin"><i style="flex:${f.n};background:#dc2626"></i><i style="flex:${n - f.n};background:#e5e7eb"></i></div></td><td class="pct">${f.n} (${pc(f.n)})</td></tr>`).join("")}</table>
        <p class="sub" style="margin-top:8px">Hardware actions now: <b>${plan.replace.length}</b> replace · <b>${plan.memory.length}</b> new Mac with more memory · <b>${plan.battery.length}</b> battery service · <b>${spare.length}</b> over-specified, could be handed on.</p></div>
    </div>
    <div class="two">
      <div class="card"><h3>macOS versions</h3><p class="sub">${behind ? `${behind} Macs (${pc(behind)}) are behind ${esc(osOrder[osOrder.length - 1])}.` : `Every Mac is on ${esc(osOrder[osOrder.length - 1] || "the same version")}.`}</p>
        ${exBar(osOrder.map(v => ({ name: v, n: osNow.get(v) })), n)}
        ${(t => t ? `<p class="sub" style="margin-top:8px">Over the last 12 months</p>${t}` : "")(exTrend(osRows, osAll))}</div>
      <div class="card"><h3>Power</h3>${power.length ? `<div class="kpis two-col">${power.slice(0, 4).map(k => exKpi(k.l, k.v, k.s)).join("")}</div>` : `<p class="sub">No power figures in this period.</p>`}</div>
    </div>
    ${secBlocks.length ? `<div class="card"><h3>Security tools: versions</h3><p class="sub">Share of Macs on each version, by month. Macs left on old versions of a security tool are a gap.</p>
      <div class="two">${secBlocks.map(b => `<div><h4>${esc(b.name)}</h4><p class="sub">${b.T} Macs · ${b.versions} version${b.versions === 1 ? "" : "s"} now · <b>${Math.round(b.onNew / b.T * 100)}%</b> on the newest, ${esc(b.newest)}</p>${b.html}</div>`).join("")}</div></div>` : ""}
    ${headline.length ? `<div class="card"><h3>Headlines from each page</h3><table class="heads">${headline.map(h => `<tr><th>${esc(h.name)}</th><td>${h.ks.map(k => `${esc(k.l)} <b>${esc(k.v)}</b>`).join(" · ")}</td></tr>`).join("")}</table></div>` : ""}
  </section>`;
}

function reportHtml(parts, title = "System Sentinel fleet report", summary = "") {
  const when = new Date().toLocaleString(undefined, { timeZone: tz(), dateStyle: "long", timeStyle: "short" });
  const sec = parts.map(({ name, d, err }) => `<section><h2>${esc(name)}</h2>${err ? `<p class="err">Could not load: ${esc(err)}</p>` : `
    ${d.sub ? `<p class="lead">${esc(d.sub)}</p>` : ""}
    ${d.kpis.length ? `<div class="kpis">${d.kpis.slice(0, 8).map(k => `<div class="kpi"><span>${esc(k.l)}</span><b>${esc(k.v)}</b>${k.s ? `<small>${esc(k.s)}</small>` : ""}</div>`).join("")}</div>` : ""}
    ${d.tiles.length ? `<div class="tiles">${d.tiles.map(t => `<div class="tile"><b>${esc(t.big)}</b><h4>${esc(t.title)}</h4><p>${esc(t.text)}</p></div>`).join("")}</div>` : ""}
    ${d.cards.map(c => `<div class="card"><h3>${esc(c.title)}</h3>${c.sub ? `<p class="sub">${esc(c.sub)}</p>` : ""}${c.callout ? `<p class="callout">${esc(c.callout)}</p>` : ""}${c.todo ? `<p class="todo">${esc(c.todo)}</p>` : ""}
      ${c.rows.length ? `<ol>${c.rows.map(r => `<li>${esc(r)}</li>`).join("")}</ol>${c.more ? `<p class="more">and ${c.more} more in the console</p>` : ""}` : ""}</div>`).join("")}`}</section>`).join("");
  return `<!doctype html><html><head><meta charset="utf-8"><title>${esc(title)} ${esc(new Date().toISOString().slice(0, 10))}</title>
<style>
  @page { size: A4; margin: 14mm 12mm; }
  * { box-sizing: border-box; }
  body { font: 13px/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", Inter, sans-serif; color: #111827; margin: 0; padding: 24px; background: #fff; }
  header { background: linear-gradient(120deg, #0f766e, #3b5bdb); color: #fff; border-radius: 12px; padding: 20px 24px; margin-bottom: 18px; }
  header h1 { margin: 0 0 4px; font-size: 24px; } header p { margin: 0; opacity: .92; }
  .toolbar { position: sticky; top: 0; background: #fff; padding: 8px 0 12px; display: flex; gap: 10px; align-items: center; }
  .toolbar button { font: inherit; font-weight: 600; background: #0f766e; color: #fff; border: 0; border-radius: 8px; padding: 9px 16px; cursor: pointer; }
  .toolbar span { color: #4b5563; }
  section { break-before: page; } section:first-of-type { break-before: auto; }
  h2 { font-size: 19px; color: #0f766e; border-bottom: 2px solid #0f766e; padding-bottom: 4px; margin: 8px 0 8px; }
  .lead { color: #374151; margin: 0 0 10px; }
  .kpis { display: grid; grid-template-columns: repeat(4, 1fr); gap: 8px; margin-bottom: 12px; }
  .kpi { border: 1px solid #d1d5db; border-radius: 10px; padding: 8px 10px; break-inside: avoid; }
  .kpi span { display: block; font-size: 11px; font-weight: 700; letter-spacing: .04em; text-transform: uppercase; color: #374151; }
  .kpi b { display: block; font-size: 22px; } .kpi small { display: block; color: #374151; font-size: 12px; }
  .tiles { display: grid; grid-template-columns: repeat(2, 1fr); gap: 8px; margin-bottom: 12px; }
  .tile { border: 1px solid #d1d5db; border-left: 4px solid #3b5bdb; border-radius: 10px; padding: 8px 12px; break-inside: avoid; }
  .tile b { font-size: 20px; color: #3b5bdb; } .tile h4 { margin: 2px 0; font-size: 14px; } .tile p { margin: 0; color: #374151; }
  .card { border: 1px solid #e5e7eb; border-radius: 10px; padding: 10px 14px; margin-bottom: 10px; break-inside: avoid; }
  .card h3 { margin: 0 0 2px; font-size: 15px; } .sub { margin: 0 0 6px; color: #374151; }
  .callout { background: #f0fdfa; border-left: 3px solid #0f766e; padding: 6px 10px; margin: 6px 0; }
  .todo { font-weight: 600; margin: 6px 0; }
  ol { margin: 4px 0 0; padding-left: 20px; } li { margin: 2px 0; }
  .more { color: #4b5563; margin: 4px 0 0; } .err { color: #b91c1c; }
  .exec .kpis { grid-template-columns: repeat(4, 1fr); } .kpi.bad b { color: #b91c1c; }
  .kpis.two-col { grid-template-columns: repeat(2, 1fr); }
  .two { display: grid; grid-template-columns: 1fr 1fr; gap: 10px; } .two > .card { margin-bottom: 10px; }
  h4 { margin: 8px 0 2px; font-size: 14px; }
  .hbar { display: flex; height: 14px; border-radius: 4px; overflow: hidden; background: #e5e7eb; margin: 4px 0; } .hbar.thin { height: 10px; margin: 0; }
  .hbar i, .legend i { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  .legend { display: flex; flex-wrap: wrap; gap: 4px 12px; font-size: 12px; color: #374151; margin-top: 4px; }
  .legend i { display: inline-block; width: 10px; height: 10px; border-radius: 2px; margin-right: 4px; vertical-align: -1px; }
  table.trend, table.heads { width: 100%; border-collapse: collapse; font-size: 12px; }
  table.trend th, table.heads th { text-align: left; font-weight: 600; white-space: nowrap; padding: 2px 8px 2px 0; width: 1%; vertical-align: top; }
  table.trend td { padding: 2px 0; } table.trend td.pct { white-space: nowrap; padding-left: 8px; width: 1%; color: #374151; }
  table.heads td { padding: 3px 0; border-bottom: 1px solid #f3f4f6; }
  .meters { display: grid; grid-template-columns: auto 1fr auto; gap: 6px 10px; align-items: center; }
  ul.stand { margin: 4px 0 0; padding-left: 18px; } ul.stand li { margin: 3px 0; }
  @media print { .toolbar { display: none; } body { padding: 0; } header { -webkit-print-color-adjust: exact; print-color-adjust: exact; } }
</style></head><body>
<div class="toolbar"><button onclick="print()">Save as PDF</button><span>Choose "Save as PDF" as the printer.</span></div>
<header><h1>${esc(title)}</h1><p>${esc(String(state.meta?.macs ?? ""))}${state.meta?.macs ? " Macs · " : ""}${esc(periodText())}, grouped by ${esc(state.by)} · made ${esc(when)} (${esc(tz())})</p></header>
${summary}${sec}</body></html>`;
}

let exporting = false;
async function exportReport() {
  exporting = true;
  // Open the window inside the click, or the browser blocks it as a pop-up.
  const w = window.open("", "_blank");
  if (!w) { exporting = false; alertBar("Allow pop-ups for this site to export the report."); return; }
  w.document.write(`<p style="font:16px -apple-system,sans-serif;padding:40px">Building the fleet report…</p>`);
  const back = location.hash || "#overview";
  const veil = document.createElement("div");
  veil.className = "report-veil";
  document.body.append(veil);
  const parts = [];
  try {
    for (const [i, [key, name, draw]] of REPORT_TABS.entries()) {
      veil.innerHTML = `<div><div class="mark"></div><b>Building the fleet report</b><span>${esc(name)} · ${i + 1} of ${REPORT_TABS.length}</span><i style="--p:${(i / REPORT_TABS.length * 100).toFixed(0)}%"></i></div>`;
      try { view().innerHTML = ""; await draw(); clearInterval(urgentTimer); parts.push({ key, name, d: harvest(view()) }); }
      catch (e) { parts.push({ key, name, err: e.message }); }
    }
    veil.innerHTML = `<div><div class="mark"></div><b>Building the fleet report</b><span>Executive summary</span><i style="--p:100%"></i></div>`;
    let summary = "";
    try {
      const [{ macs }, tr] = await Promise.all([careData(), api("trends", { months: 12 }).catch(() => ({}))]);
      summary = execSummary(parts, macs, tr);
    } catch (e) { summary = `<section><h2>Executive summary</h2><p class="err">Could not build: ${esc(e.message)}</p></section>`; }
    w.document.open(); w.document.write(reportHtml(parts, "System Sentinel fleet report", summary)); w.document.close();
    setTimeout(() => { try { w.focus(); w.print(); } catch { } }, 400);
  } finally {
    veil.remove();
    exporting = false;
    if (location.hash !== back) location.hash = back; else route();
  }
}

// One page: what is on screen now, with more rows per card than the fleet report.
function exportPage() {
  const root = view();
  const name = clean(root.querySelector(".page-head h1")) || "Page";
  const w = window.open("", "_blank");
  if (!w) { alertBar("Allow pop-ups for this site to export the page."); return; }
  const d = harvest(root, 15, 40);
  w.document.open(); w.document.write(reportHtml([{ name, d }], `System Sentinel · ${name}`)); w.document.close();
  setTimeout(() => { try { w.focus(); w.print(); } catch { } }, 400);
}

// The Export to PDF menu: close it on a choice or a click elsewhere.
document.addEventListener("click", e => {
  const b = e.target.closest("[data-pdf]");
  document.querySelectorAll("details.pdf-menu[open]").forEach(d => { if (b || !d.contains(e.target)) d.open = false; });
  if (!b) return;
  if (b.dataset.pdf === "all") { if (!exporting) exportReport(); } else exportPage();
});
document.addEventListener("keydown", e => { if (e.key === "Escape") document.querySelectorAll("details.pdf-menu[open]").forEach(d => { d.open = false; }); });
