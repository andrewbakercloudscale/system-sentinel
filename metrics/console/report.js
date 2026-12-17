// Export to PDF: this page, or every page behind an executive summary.
// Each tab is drawn in turn (with the same code and data as on screen), the headline
// figures and the top rows of each card are lifted out, and the result opens as a
// print-ready page: the browser's "Save as PDF" turns it into a file.

const REPORT_TABS = [
  ["overview", "Overview", () => overview()],
  ["urgent", "Urgent Attention", () => urgentView()],
  ["calls", "Call list", () => callsView()],
  ["refresh", "Inventory and ordering", () => refreshView()],
  ["issues", "Issues", () => issuesView()],
  ["network", "Network", () => networkView()],
  ["isp", "Internet providers", () => ispView()],
  ["apps", "Apps", () => { appsTab = "usage"; return appsView(); }],
  ["processes", "Processes", () => processesView()],
  ["security", "Security", () => securityView()],
  ["power", "Power", () => powerView()],
  ["hardware", "Mac types", () => hardwareView()],
  ["insights", "Insights", () => insightsView()],
];
// What each page is for, written for someone reading the report without the console in front of them.
const PAGE_INTRO = {
  overview: "The overall picture. Every Mac scores its own experience out of 100 every two minutes: it starts at 100 and loses points for each thing that gets in the person's way, such as running out of memory, a busy processor, a weak Wi-Fi signal or a slow internet connection. This page shows the fleet's average score, how many Macs are struggling, and the few things that stand out this period.",
  urgent: "Problems happening now, compared with the week before: whole offices or many people slowed down at the same time, Macs that suddenly got worse, and apps crashing on many Macs. High means act now; medium means look at it today.",
  calls: "A prioritised work list for the service desk. People are split into three groups: those worth a call because something a conversation can fix is slowing them down, problems IT can fix remotely through device management (MDM) without disturbing anyone, and hardware that needs planning, such as a replacement, more memory or a battery service.",
  refresh: "The hardware plan. Each Mac is judged on how well it copes with its person's actual work, not only on its age. It shows which Macs to replace, which need a model with more memory, which need a battery service, and which have more than their person needs and could be handed to someone else before anything new is bought.",
  issues: "Each kind of problem (network, memory, processor, storage, battery) and how widespread it is. If most Macs are affected, the cause is shared by everyone, for example a security tool or the internet connection. If one office or department is affected, look at what that group shares. If only a few people are affected, it is their own setup or Mac.",
  network: "How good the network is for people: the round trip to the internet, packet loss, DNS lookups, Wi-Fi signal and download speed, by office and by connection type. It separates the office network (the path to the local router) from the internet beyond it, so the right team gets the problem.",
  isp: "Each internet provider (ISP) the Macs used, compared with the others over time: the round trip to the internet, packet loss, how often the line went down, failed name lookups and the data moved in the busiest minutes. Each Mac looks up the provider of the line it is on, so home, office and phone hotspot lines are all included. Use it to see which providers serve people well and which to steer people away from.",
  apps: "The apps people use most, how much processor and memory each one takes, and which apps crash. A heavy or crashing app that is on many Macs can usually be fixed once, centrally, by updating it or changing its settings.",
  processes: "How often new processes are started on each Mac. A Mac starting dozens of processes a second (a 'process storm') is usually a script, a management agent or a security tool caught in a loop. It wastes processor time and battery, and the person feels it as general slowness.",
  security: "The security software on the Macs (endpoint protection, data loss prevention, web gateways and compliance agents), what each tool costs the Macs in processor and memory, when during the day it works hardest, which versions are installed, and Macs that run two virus scanners at once.",
  power: "The electricity the fleet uses while the Macs are in use, worked out from each Mac's measured power draw. It is converted to a yearly figure, a cost at the stated price per kilowatt-hour, and the carbon dioxide that electricity produces at the stated grid factor.",
  hardware: "Every kind of Mac in the fleet: how each model, chip and memory size copes with the work, how old they are, how many are due for replacement, and how the make-up of the fleet and its macOS versions have changed over time. Use it to decide which models to keep buying and which to retire.",
  insights: "The fleet cut by Mac model, macOS version and app version, to find where recurring problems cluster. A problem that shows up mostly on one model or one version points to that model or version as the cause.",
};
let REPORT_N = 0;   // Macs in the fleet this period, for the affected pies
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
// Short on-screen labels need a full title on paper, and on-screen hints (hover, click) mean nothing there.
const PROPER = { "Call": "People to call", "Fix remotely": "Fixes to push remotely (MDM)", "Plan hardware": "Hardware to plan",
  "Replace": "Macs to replace", "Versions": "Versions in use", "Every tool": "Every security tool", "Every app": "Every app",
  "Every starter": "Every process starter", "Experience": "Experience over time", "Causes": "What costs points" };
const proper = t => PROPER[t] || t;
const noUi = t => (t || "").split(/(?<=[.!?])\s+/).filter(x => !/\b(Hover|Click|Tap|Choose|Pick|fold|to sort|Show who)\b/i.test(x)).join(" ");
// One cell: a score pill if it is only a badge, otherwise its text (badges inside become pills after it).
function cellPart(el) {
  const b = el.querySelectorAll(".badge"), only = b.length === 1 && clean(el) === clean(b[0]);
  if (only) return { pill: clean(b[0]), tone: [...b[0].classList].find(x => /good|warn|bad/.test(x)) || "" };
  const tone = /\bbad\b|down/.test(el.innerHTML) && el.querySelector(".bad, .down") ? "bad" : "";
  return { t: clean(el).replace(/\n/g, " · "), tone, num: el.classList.contains("num") };
}
function pdfRow(li) {
  const list = li.closest("ul, ol"), h4 = list && list.previousElementSibling && list.previousElementSibling.matches("h4") ? list.previousElementSibling.cloneNode(true) : null;
  if (h4) h4.querySelectorAll(".count").forEach(x => x.remove());
  return { section: h4 ? clean(h4) : "", ...rowBody(li) };
}
function rowBody(li) {
  const who = li.querySelector(".who");
  const pills = [...li.querySelectorAll(".badge")].map(b => ({ pill: clean(b), tone: [...b.classList].find(x => /good|warn|bad/.test(x)) || "" }));
  if (who) {
    const val = li.querySelector(".val"), v = val ? val.cloneNode(true) : null;
    if (v) v.querySelectorAll(".badge").forEach(x => x.remove());
    return { name: clean(who.querySelector("b")), group: clean(who.querySelector("span")), val: v ? clean(v).replace(/\n/g, " · ") : "", pills };
  }
  const c = li.cloneNode(true); c.querySelectorAll(".badge").forEach(x => x.remove());
  const lines = clean(c).split("\n").filter(Boolean);
  return { title: lines[0] || "", val: lines.slice(1).join(" · ").replace(/^(\d+) of (\d+)$/, "$1 of $2 Macs"), pills };
}
// A chart, heat map or bar list copied with its computed look written inline, so it prints the same
// in the report window, which has none of the console's styles.
const SNAP_PROPS = ["display", "position", "top", "right", "bottom", "left", "width", "height", "min-width", "min-height", "max-width",
  "flex-direction", "flex-wrap", "flex-grow", "flex-shrink", "flex-basis", "justify-content", "align-items", "align-self", "gap",
  "grid-template-columns", "grid-template-rows", "grid-column", "grid-row", "background-color", "background-image", "color",
  "font-family", "font-size", "font-weight", "line-height", "letter-spacing", "text-align", "text-transform", "white-space",
  "border-top", "border-right", "border-bottom", "border-left", "border-radius", "margin", "padding", "box-sizing", "overflow",
  "opacity", "text-decoration", "transform", "transform-origin", "vertical-align", "list-style", "text-overflow", "visibility",
  "fill", "stroke", "stroke-width", "stroke-dasharray", "stroke-dashoffset", "stroke-linecap", "stroke-opacity", "fill-opacity",
  "text-anchor", "dominant-baseline"];
const CONTROLS = ".card-head, .explain, .callout, .pickbar, .seg, button:not(.due-col), input, label, details, .hint, h4.due-h, .due-h, .more-btn, .pager";
function snapshot(card) {
  const c = card.cloneNode(true);
  const o = [card, ...card.querySelectorAll("*")], k = [c, ...c.querySelectorAll("*")];
  o.forEach((x, i) => { const cs = getComputedStyle(x); k[i].setAttribute("style", SNAP_PROPS.map(p => `${p}:${cs.getPropertyValue(p)}`).join(";")); k[i].removeAttribute("class"); k[i].removeAttribute("id"); });
  // Drop the controls and the parts the report writes itself (title, explanation, callout).
  const drop = new Set(card.querySelectorAll(CONTROLS));
  o.forEach((x, i) => { if (drop.has(x)) k[i].remove(); });
  c.querySelectorAll("[onclick], [data-drill]").forEach(x => { x.removeAttribute("onclick"); });
  // Long lists of people inside a chart card: the first eight are enough on paper.
  c.querySelectorAll("ul, ol").forEach(l => [...l.children].slice(8).forEach(x => x.remove()));
  c.style.border = "0"; c.style.boxShadow = "none"; c.style.margin = "0"; c.style.padding = "0"; c.style.backgroundImage = "none"; c.style.height = "auto";
  const w = card.getBoundingClientRect().width || 700;
  return { html: c.outerHTML, w };
}
// A card is a picture when it draws something: a chart, a heat map, or bars sized inline.
const isVisual = c => !c.classList.contains("issue-card") && !!c.querySelector("h3:not(.card-head h3), svg:not(.ring), .sc-wrap, .sec-heat, [style*='width:'], [style*='height:'], .stack i");

// What is worth keeping from one drawn tab.
function harvest(root, rowsPer = ROWS_PER_CARD, cardsPer = CARDS_PER_TAB) {
  const out = { sub: noUi(clean(root.querySelector(".page-head p"))), kpis: [], tiles: [], cards: [] };
  const hero = root.querySelector(".card.hero");
  if (hero) {
    const lines = clean(hero.querySelector(".meters")).split("\n");
    const meters = []; for (let i = 0; i + 1 < lines.length; i += 2) meters.push({ l: lines[i], v: lines[i + 1] });
    out.hero = { score: (hero.querySelector(".ring")?.getAttribute("aria-label") || "").replace(/\D+/g, ""), delta: clean(hero.querySelector(".delta")), meters };
  }
  root.querySelectorAll(".kpi").forEach(k => {
    const l = clean(k.querySelector(".l")), v = clean(k.querySelector(".v")), s = clean(k.querySelector(".s"));
    const tone = k.classList.contains("tone-bad") || k.querySelector(".v.bad") ? "bad" : k.classList.contains("tone-warn") ? "warn" : k.querySelector(".v.good") ? "good" : "";
    if (l && v) out.kpis.push({ l: proper(l), v, s: noUi(s), tone });
  });
  root.querySelectorAll(".tile").forEach(t => out.tiles.push({ big: clean(t.querySelector(".big")), title: clean(t.querySelector("b")), text: clean(t.querySelector("span:last-child")) }));
  for (const c of root.querySelectorAll(".card:not(.kpi)")) {
    if (out.cards.length >= cardsPer) break;
    if (c.querySelector(".tiles") || c.closest(".kpi")) continue;
    const h = c.querySelector("h2, h3");
    const hc = h && h.cloneNode(true), n = hc && hc.querySelector(".count");
    if (n) n.remove();
    const title = proper(hc ? clean(hc) : ""), count = n ? clean(n) : "";
    if (!title) continue;
    const sub = noUi(clean(c.querySelector(".card-head p")) || clean(c.querySelector(":scope > p")));
    const ex = c.querySelector(".explain");
    const what = ex ? clean(ex.querySelector("p:first-child")).replace(/^What this shows:\s*/, "") : "", why = ex && ex.querySelectorAll("p")[1] ? clean(ex.querySelectorAll("p")[1]).replace(/^Why it matters:\s*/, "") : "";
    const callout = clean(c.querySelector(".callout"));
    const tag = clean(c.querySelector(".verdict"));
    const stat = clean(c.querySelector(".issue-n")).replace(/\n/g, " ").replace(/(\d+) of (\d+) Macs (\d+%)/, "$1 of $2 Macs ($3)");
    // Rows keep their parts: a person (name, group), plain values and score pills.
    let rows = [], head = null;
    const li = c.querySelectorAll("ul.people > li, ul.urg-people > li, ol.starts > li, ul.flagged > li, ul.incs > li, ul.list > li, .sec-row");
    const tr = c.querySelectorAll("table tbody tr");
    if (li.length) rows = [...li].slice(0, rowsPer).map(pdfRow);
    else if (tr.length) {
      head = [...c.querySelectorAll("table thead th")].slice(0, 7).map(x => clean(x));
      rows = [...tr].slice(0, rowsPer).map(r => ({ cells: [...r.children].slice(0, 7).map(td => cellPart(td)) }));
    }
    const pic = isVisual(c) ? snapshot(c) : null;
    if (pic) rows = [];
    // A Urgent Attention item says what to do.
    const todo = [...c.querySelectorAll("p")].map(p => clean(p)).find(t => /^Do:/.test(t));
    if (!rows.length && !pic && !callout && !todo && !sub) continue;
    out.cards.push({ title, count, tag, stat, pic, what: noUi(what), why: noUi(why), sub, callout, todo, rows, head, more: Math.max(0, (li.length || tr.length) - rowsPer) });
  }
  return out;
}

// ---------------- executive summary: the fleet on one or two pages ----------------
const EX_COLORS = ["#0f766e", "#3b5bdb", "#9333ea", "#d97706", "#0891b2", "#db2777", "#65a30d", "#dc2626", "#4b5563"];
const exKpi = (l, v, s, tone = "") => `<div class="kpi ${tone}"><span>${esc(l)}</span><b>${esc(String(v))}</b>${s ? `<small>${esc(s)}</small>` : ""}</div>`;
// A pie (donut) of shares, with its legend beside it: [{ name, n }].
function exBar(items, total, colors = EX_COLORS, size = 120) {
  total = total || items.reduce((a, x) => a + x.n, 0) || 1;
  const col = i => colors[i % colors.length], r = 15.915, sum = items.reduce((a, x) => a + x.n, 0) || 1;
  let at = 0;
  const segs = items.map((x, i) => { const p = x.n / sum * 100, seg = x.n ? `<circle r="${r}" cx="21" cy="21" fill="none" stroke="${col(i)}" stroke-width="7" stroke-dasharray="${p.toFixed(2)} ${(100 - p).toFixed(2)}" stroke-dashoffset="${(25 - at).toFixed(2)}"/>` : ""; at += p; return seg; }).join("");
  return `<div class="pie"><svg viewBox="0 0 42 42" width="${size}" height="${size}" role="img" aria-label="${esc(items.map(x => `${x.name} ${x.n}`).join(", "))}">${segs}</svg>
    <div class="legend col">${items.map((x, i) => `<span><i style="background:${col(i)}"></i>${esc(x.name)} <b>${x.n}</b> (${Math.round(x.n / total * 100)}%)</span>`).join("")}</div></div>`;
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
    ${ov.hero?.meters?.length ? `<div class="card"><h3>Where experience stands</h3><p class="sub">The fleet's average score for each part of the experience, out of 100. 85 and over is good, 70 to 84 needs watching, under 70 is a problem people feel.</p><div class="meters">${ov.hero.meters.map(x => `<span>${esc(x.l)}</span><div class="hbar thin"><i style="flex:${+x.v || 0};background:${+x.v >= 85 ? "#15803d" : +x.v >= 70 ? "#d97706" : "#dc2626"}"></i><i style="flex:${100 - (+x.v || 0)};background:#e5e7eb"></i></div><b>${esc(x.v)}</b>`).join("")}</div></div>` : ""}
    ${ov.tiles.length ? `<div class="card"><h3>What stands out</h3><p class="sub">The most important findings this period, worked out from every Mac's reports.</p><ul class="stand">${ov.tiles.slice(0, 6).map(t => `<li><b>${esc(t.big)} ${esc(t.title)}</b> ${esc(t.text)}</li>`).join("")}</ul></div>` : ""}
    <div class="two">
      <div class="card"><h3>Mac age</h3><p class="sub">Worked out from the release year of each Mac's chip. The average Mac is ${avgAge == null ? "of unknown age" : `${avgAge.toFixed(1)} years old`}. Apple supports a Mac with macOS updates for about seven years, and most companies replace them after five.</p>${exBar(ageB, ages.length)}<p class="sub" style="margin-top:8px">By chip generation</p>${exBar(genItems, n)}</div>
      <div class="card"><h3>Replacement forecast</h3><p class="sub">How many Macs will be due for replacement by each date, as a running total. A Mac falls due five years after its chip was released, or sooner if it already slows its person down (an Intel Mac, a struggling score, too little memory or a disk that is too small).</p>
        <table class="trend">${forecast.map(f => `<tr><th>${esc(f.name)}</th><td><div class="hbar thin"><i style="flex:${f.n};background:#dc2626"></i><i style="flex:${n - f.n};background:#e5e7eb"></i></div></td><td class="pct">${f.n} (${pc(f.n)})</td></tr>`).join("")}</table>
        <p class="sub" style="margin-top:8px">What to do now: replace <b>${plan.replace.length}</b> Macs; give <b>${plan.memory.length}</b> people a Mac with more memory (memory in Apple silicon Macs cannot be upgraded); book a battery service for <b>${plan.battery.length}</b>. <b>${spare.length}</b> Macs have far more memory than their person uses and could be handed to someone who needs it before buying new.</p></div>
    </div>
    <div class="two">
      <div class="card"><h3>macOS versions</h3><p class="sub">${behind ? `${behind} Macs (${pc(behind)}) are behind ${esc(osOrder[osOrder.length - 1])}.` : `Every Mac is on ${esc(osOrder[osOrder.length - 1] || "the same version")}.`}</p>
        ${exBar(osOrder.map(v => ({ name: v, n: osNow.get(v) })), n)}
        ${(t => t ? `<p class="sub" style="margin-top:8px">Over the last 12 months</p>${t}` : "")(exTrend(osRows, osAll))}</div>
      <div class="card"><h3>Power</h3>${power.length ? `<div class="kpis two-col">${power.slice(0, 4).map(k => exKpi(k.l, k.v, k.s)).join("")}</div>` : `<p class="sub">No power figures in this period.</p>`}</div>
    </div>
    ${secBlocks.length ? `<div class="card"><h3>Security tools: versions</h3><p class="sub">For each security tool: how many Macs run it, how many versions are installed, and the share of Macs on the newest version. The bars show the share of Macs on each version month by month. A Mac left on an old version of a security tool may miss protection the newer version gives.</p>
      <div class="two">${secBlocks.map(b => `<div><h4>${esc(b.name)}</h4><p class="sub">${b.T} Macs · ${b.versions} version${b.versions === 1 ? "" : "s"} now · <b>${Math.round(b.onNew / b.T * 100)}%</b> on the newest, ${esc(b.newest)}</p>${b.html}</div>`).join("")}</div></div>` : ""}
    ${headline.length ? `<div class="card"><h3>Headline figures from the other pages</h3><p class="sub">The detail for each is in its own section later in this report.</p><table class="heads">${headline.map(h => `<tr><th>${esc(h.name)}</th><td>${h.ks.map(k => `${esc(k.l)} <b>${esc(k.v)}</b>`).join(" · ")}</td></tr>`).join("")}</table></div>` : ""}
  </section>`;
}

function reportHtml(parts, title = "System Sentinel fleet report", summary = "") {
  const when = new Date().toLocaleString(undefined, { timeZone: tz(), dateStyle: "long", timeStyle: "short" });
  const pill = p => `<span class="pill ${p.tone}">${esc(p.pill)}</span>`;
  const hue = n => [...n].reduce((a, ch) => a + ch.charCodeAt(0), 0) % 360;
  const rowsHtml = c => {
    if (c.head) return `<table class="rows"><thead><tr>${c.head.map((h, i) => `<th class="${i ? "r" : ""}">${esc(h)}</th>`).join("")}</tr></thead><tbody>${c.rows.map(r => `<tr>${r.cells.map((x, i) => `<td class="${i ? "r" : ""} ${x.tone}">${x.pill != null ? pill(x) : esc(x.t)}</td>`).join("")}</tr>`).join("")}</tbody></table>`;
    return `<table class="rows"><tbody>${c.rows.map((r, i) => (r.section && r.section !== (c.rows[i - 1] || {}).section ? `<tr class="sect"><td colspan="3">${esc(r.section)}</td></tr>` : "") + (r.name != null
      ? `<tr><td class="who"><span class="av" style="background:hsl(${hue(r.name)} 55% 42%)">${esc(r.name.split(/\s+/).slice(0, 2).map(w => w[0]).join(""))}</span><span><b>${esc(r.name)}</b><small>${esc(r.group)}</small></span></td><td class="r">${esc(r.val)}</td><td class="r p">${r.pills.length ? `<span class="pl">score</span> ` : ""}${r.pills.map(pill).join(" ")}</td></tr>`
      : `<tr><td><b>${esc(r.title)}</b></td><td class="r">${esc(r.val)}</td><td class="r p">${r.pills.map(pill).join(" ")}</td></tr>`)).join("")}</tbody></table>`;
  };
  // Who is affected out of the whole fleet, as a pie: from "6 of 50 Macs", or from the card's count.
  const affected = c => {
    const people = c.rows.length && c.rows[0].name != null;
    const m = /(\d+) of (\d+) Macs/.exec(c.stat || ""), n = m ? +m[1] : c.head || !people ? null : +c.count, T = m ? +m[2] : REPORT_N;
    if (n == null || isNaN(n) || !T || n > T || c.count === "" && !m) return "";
    return exBar([{ name: "Affected", n }, { name: "Not affected", n: T - n }], T, ["#dc2626", "#cbd5e1"], 84);
  };
  const card = c => `<div class="card ${c.head || c.pic ? "wide" : ""}"><div class="ch"><h3>${esc(c.title)}</h3>${c.count !== "" && c.count != null ? `<span class="cnt">${esc(c.count)}</span>` : ""}${c.tag ? `<span class="tag">${esc(c.tag)}</span>` : ""}</div>${c.stat ? `<p class="stat">${esc(c.stat)}</p>` : ""}${affected(c)}${c.sub ? `<p class="sub">${esc(c.sub)}</p>` : ""}${c.what || c.why ? `<div class="ex">${c.what ? `<p><b>What this shows:</b> ${esc(c.what)}</p>` : ""}${c.why ? `<p><b>Why it matters:</b> ${esc(c.why)}</p>` : ""}</div>` : ""}${c.callout ? `<p class="callout">${esc(c.callout)}</p>` : ""}${c.todo ? `<p class="todo">${esc(c.todo)}</p>` : ""}
      ${c.pic ? `<div class="snap"><div style="zoom:${Math.min(1, 690 / c.pic.w).toFixed(3)}">${c.pic.html}</div></div>` : ""}
      ${c.rows.length ? rowsHtml(c) + (c.more ? `<p class="more">+ ${c.more} more in the console</p>` : "") : ""}</div>`;
  const sec = parts.map(({ key, name, d, err }) => {
    if (err) return `<section><div class="band"><h2>${esc(name)}</h2></div><p class="err">Could not load: ${esc(err)}</p></section>`;
    const full = d.cards.filter(c => c.rows.length || c.pic || c.callout || c.todo), clear = d.cards.filter(c => !full.includes(c));
    return `<section><div class="band"><h2>${esc(name)}</h2>${d.sub ? `<p>${esc(d.sub)}</p>` : ""}</div>
    ${PAGE_INTRO[key] ? `<p class="intro">${esc(PAGE_INTRO[key])}</p>` : ""}
    ${d.kpis.length ? `<div class="kpis">${d.kpis.slice(0, key === "hardware" ? 24 : 8).map(k => `<div class="kpi ${k.tone}"><span>${esc(k.l)}</span><b>${esc(k.v)}</b>${k.s ? `<small>${esc(k.s)}</small>` : ""}</div>`).join("")}</div>` : ""}
    ${d.tiles.length ? `<div class="tiles">${d.tiles.map(t => `<div class="tile"><b>${esc(t.big)}</b><h4>${esc(t.title)}</h4><p>${esc(noUi(t.text))}</p></div>`).join("")}</div>` : ""}
    <div class="cards">${full.map(card).join("")}</div>
    ${clear.length ? `<p class="clear"><b>Nothing to report this period:</b> ${clear.map(c => esc(c.title)).join(", ")}.</p>` : ""}</section>`;
  }).join("");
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
  .band { background: linear-gradient(120deg, #0f766e, #3b5bdb); color: #fff; border-radius: 10px; padding: 10px 16px; margin: 0 0 12px; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  .band h2 { color: #fff; border: 0; margin: 0; padding: 0; } .band p { margin: 2px 0 0; opacity: .92; font-size: 12px; }
  .kpi { border-top: 3px solid #0f766e; } .kpi.bad { border-top-color: #dc2626; } .kpi.bad b { color: #b91c1c; }
  .kpi.warn { border-top-color: #d97706; } .kpi.warn b { color: #b45309; } .kpi.good b { color: #15803d; }
  .kpi, .tile { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  .cards { display: grid; grid-template-columns: 1fr 1fr; gap: 10px; align-items: start; } .cards .card { margin: 0; } .cards .card.wide { grid-column: 1 / -1; }
  .ch { display: flex; align-items: center; gap: 8px; } .cnt { background: #0f766e; color: #fff; border-radius: 99px; padding: 0 8px; font-size: 12px; font-weight: 700; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  table.rows { width: 100%; border-collapse: collapse; font-size: 12px; margin-top: 4px; }
  table.rows th { text-align: left; font-size: 10.5px; text-transform: uppercase; letter-spacing: .04em; color: #374151; border-bottom: 1.5px solid #d1d5db; padding: 4px 6px; }
  table.rows td { padding: 5px 6px; border-bottom: 1px solid #f1f5f9; vertical-align: middle; } table.rows tr:last-child td { border-bottom: 0; }
  table.rows .r { text-align: right; } table.rows td.p { white-space: nowrap; width: 1%; } table.rows td.bad { color: #b91c1c; font-weight: 600; }
  table.rows small { display: block; color: #4b5563; font-size: 11.5px; }
  td.who { display: flex; align-items: center; gap: 8px; } td.who b { display: block; }
  .av { flex: none; width: 24px; height: 24px; border-radius: 50%; color: #fff; font-size: 10px; font-weight: 700; display: grid; place-items: center; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  .pill { display: inline-block; min-width: 28px; text-align: center; border-radius: 99px; padding: 1px 8px; font-weight: 700; font-size: 11.5px; background: #e5e7eb; color: #111827; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  .pill.good { background: #dcfce7; color: #166534; } .pill.warn { background: #fef3c7; color: #92400e; } .pill.bad { background: #fee2e2; color: #991b1b; }
  .tag { margin-left: auto; background: #eef2ff; color: #3730a3; border-radius: 99px; padding: 1px 10px; font-size: 11.5px; font-weight: 700; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  .stat { margin: 2px 0 4px; font-weight: 600; }
  tr.sect td { font-size: 10.5px; text-transform: uppercase; letter-spacing: .04em; color: #374151; font-weight: 700; padding-top: 8px; border-bottom: 1.5px solid #d1d5db; }
  .intro { font-size: 13px; color: #1f2937; background: #f8fafc; border-left: 3px solid #3b5bdb; border-radius: 6px; padding: 8px 12px; margin: 0 0 12px; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  .ex { background: #fffbeb; border-radius: 6px; padding: 6px 10px; margin: 6px 0; font-size: 12px; -webkit-print-color-adjust: exact; print-color-adjust: exact; } .ex p { margin: 2px 0; }
  .pl { font-size: 10.5px; color: #4b5563; text-transform: uppercase; letter-spacing: .03em; }
  .snap { margin-top: 6px; overflow: hidden; } .snap * { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  .clear { color: #374151; background: #f0fdf4; border-radius: 8px; padding: 8px 12px; margin-top: 10px; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  .exec .kpis { grid-template-columns: repeat(4, 1fr); } .kpi.bad b { color: #b91c1c; }
  .kpis.two-col { grid-template-columns: repeat(2, 1fr); }
  .two { display: grid; grid-template-columns: 1fr 1fr; gap: 10px; } .two > .card { margin-bottom: 10px; }
  h4 { margin: 8px 0 2px; font-size: 14px; }
  .hbar { display: flex; height: 14px; border-radius: 4px; overflow: hidden; background: #e5e7eb; margin: 4px 0; } .hbar.thin { height: 10px; margin: 0; }
  .hbar i, .legend i { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  .legend { display: flex; flex-wrap: wrap; gap: 4px 12px; font-size: 12px; color: #374151; margin-top: 4px; }
  .pie { display: flex; align-items: center; gap: 16px; margin: 6px 0; break-inside: avoid; } .pie svg { flex: none; }
  .pie circle { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  .legend.col { flex-direction: column; gap: 4px; font-size: 13px; margin: 0; }
  .legend i { display: inline-block; width: 10px; height: 10px; border-radius: 2px; margin-right: 4px; vertical-align: -1px; }
  table.trend, table.heads { width: 100%; border-collapse: collapse; font-size: 12px; }
  table.trend th, table.heads th { text-align: left; font-weight: 600; white-space: nowrap; padding: 2px 8px 2px 0; width: 1%; vertical-align: top; }
  table.trend td { padding: 2px 0; } table.trend td.pct { white-space: nowrap; padding-left: 8px; width: 1%; color: #374151; }
  table.heads td { padding: 3px 0; border-bottom: 1px solid #f3f4f6; }
  .meters { display: grid; grid-template-columns: auto 1fr auto; gap: 6px 10px; align-items: center; }
  ul.stand { margin: 4px 0 0; padding-left: 18px; } ul.stand li { margin: 3px 0; }
  @media print { .toolbar { display: none; } body { padding: 0; } header { -webkit-print-color-adjust: exact; print-color-adjust: exact; } }
</style></head><body>
<div class="toolbar"><button type="button" id="save-pdf">Save as PDF</button><span>Choose "Save as PDF" as the printer.</span></div>
<header><h1>${esc(title)}</h1><p>${esc(String(state.meta?.macs ?? ""))}${state.meta?.macs ? " Macs · " : ""}${esc(periodText())}, grouped by ${esc(state.by)} · made ${esc(when)} (${esc(tz())})</p></header>
${summary}${sec}</body></html>`;
}

let exporting = false;
async function exportReport() {
  exporting = true; state.fresh = true; state.cache.clear();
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
      const [{ macs }, tr] = await Promise.all([careData(), orElse(api("trends", { months: 12 }), {})]);
      REPORT_N = macs.length;
      summary = execSummary(parts, macs, tr);
    } catch (e) { summary = `<section><h2>Executive summary</h2><p class="err">Could not build: ${esc(e.message)}</p></section>`; }
    printHtml(reportHtml(parts, "System Sentinel fleet report", summary));
  } finally {
    veil.remove();
    exporting = false; state.fresh = false;
    if (location.hash !== back) location.hash = back; else route();
  }
}

// One page: what is on screen now, with more rows per card than the fleet report.
async function exportPage() {
  const root = view();
  const name = clean(root.querySelector(".page-head h1")) || "Page";
  const d = harvest(root, 15, 40);
  try { REPORT_N = (await careData()).macs.length; } catch { }
  printHtml(reportHtml([{ name, d }], `System Sentinel · ${name}`));
}

// A person's page prints as it is on screen, charts and colours included: every list opened up
// first, then the browser's print dialog ("Save as PDF"). The title becomes the file name.
function exportMac() {
  view().querySelectorAll(".more-btn").forEach(b => { for (let k = 0; k < 20 && b.isConnected; k++) b.click(); });
  const t = document.title, who = clean(view().querySelector(".profile h1")) || "Mac";
  document.title = `System Sentinel · ${who} · ${new Date().toLocaleDateString("en-CA")}`;
  setTimeout(() => { print(); document.title = t; }, 300);
}

// Print from a hidden frame on this page. The console stays in front the whole
// time: a report built in a background tab stalls, because the browser pauses
// hidden tabs. The print dialog's "Save as PDF" gives the file.
function printHtml(html) {
  document.querySelector("iframe.report-print")?.remove();
  const f = document.createElement("iframe");
  f.className = "report-print";
  f.style.cssText = "position:fixed;right:0;bottom:0;width:1px;height:1px;border:0;opacity:0;pointer-events:none";
  document.body.append(f);
  const d = f.contentDocument; d.open(); d.write(html); d.close();
  // Wired here, not with onclick="", so the Content-Security-Policy can forbid inline scripts.
  d.getElementById("save-pdf")?.addEventListener("click", () => f.contentWindow.print());
  const go = () => { try { f.contentWindow.focus(); f.contentWindow.print(); } catch { alertBar("Could not open the print dialog."); } };
  // Wait for fonts and images so the PDF is not missing pieces.
  Promise.race([Promise.all([d.fonts ? d.fonts.ready : 0, ...[...d.images].map(i => i.complete ? 0 : new Promise(r => { i.onload = i.onerror = r; }))]), new Promise(r => setTimeout(r, 3000))]).then(() => setTimeout(go, 200));
}

// The Export to PDF menu: close it on a choice or a click elsewhere.
document.addEventListener("click", e => {
  const b = e.target.closest("[data-pdf]");
  document.querySelectorAll("details.pdf-menu[open]").forEach(d => { if (b || !d.contains(e.target)) d.open = false; });
  if (!b) return;
  if (b.dataset.pdf === "mac") exportMac();
  else if (b.dataset.pdf === "all") { if (!exporting) exportReport(); } else exportPage();
});
document.addEventListener("keydown", e => { if (e.key === "Escape") document.querySelectorAll("details.pdf-menu[open]").forEach(d => { d.open = false; }); });
