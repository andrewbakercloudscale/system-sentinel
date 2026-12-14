// Fleet report: one PDF with the main findings from every tab.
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
  c.querySelectorAll(".avatar, button, svg, .dbar, .seg").forEach(x => x.remove());
  c.style.cssText = "position:absolute;left:-99999px;top:0;width:900px";
  document.body.append(c); setTimeout(() => c.remove());
  return c;
}
// What is worth keeping from one drawn tab.
function harvest(root, rowsPer = ROWS_PER_CARD, cardsPer = CARDS_PER_TAB) {
  const out = { sub: clean(root.querySelector(".page-head p")), kpis: [], tiles: [], cards: [] };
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

function reportHtml(parts, title = "System Sentinel fleet report") {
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
  @media print { .toolbar { display: none; } body { padding: 0; } header { -webkit-print-color-adjust: exact; print-color-adjust: exact; } }
</style></head><body>
<div class="toolbar"><button onclick="print()">Save as PDF</button><span>Choose "Save as PDF" as the printer.</span></div>
<header><h1>${esc(title)}</h1><p>${esc(String(state.meta?.macs ?? ""))}${state.meta?.macs ? " Macs · " : ""}${esc(periodText())}, grouped by ${esc(state.by)} · made ${esc(when)} (${esc(tz())})</p></header>
${sec}</body></html>`;
}

async function exportReport(btn) {
  // Open the window inside the click, or the browser blocks it as a pop-up.
  const w = window.open("", "_blank");
  if (!w) { alertBar("Allow pop-ups for this site to export the report."); return; }
  w.document.write(`<p style="font:16px -apple-system,sans-serif;padding:40px">Building the fleet report…</p>`);
  const back = location.hash || "#overview";
  const veil = document.createElement("div");
  veil.className = "report-veil";
  document.body.append(veil);
  if (btn) btn.disabled = true;
  const parts = [];
  try {
    for (const [i, [, name, draw]] of REPORT_TABS.entries()) {
      veil.innerHTML = `<div><div class="mark"></div><b>Building the fleet report</b><span>${esc(name)} · ${i + 1} of ${REPORT_TABS.length}</span><i style="--p:${(i / REPORT_TABS.length * 100).toFixed(0)}%"></i></div>`;
      try { view().innerHTML = ""; await draw(); clearInterval(urgentTimer); parts.push({ name, d: harvest(view()) }); }
      catch (e) { parts.push({ name, err: e.message }); }
    }
    w.document.open(); w.document.write(reportHtml(parts)); w.document.close();
    setTimeout(() => { try { w.focus(); w.print(); } catch { } }, 400);
  } finally {
    veil.remove();
    if (btn) btn.disabled = false;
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

document.addEventListener("click", e => {
  const b = e.target.closest("#exportPdf"); if (b && !b.disabled) return exportReport(b);
  if (e.target.closest("[data-pdf-page]")) exportPage();
});
