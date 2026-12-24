// ---------------- Internet providers: each ISP against the others over time ----------------
// Every Mac looks up the provider of the line it is on (its public address and that address's
// network, AS number) and sends it with each network minute. Latency, loss, dropouts and DNS come
// from the automatic network tests; speeds are the data actually moved in the busiest minutes.

let ispMeasure = "lat", ispTop = 8;
const ISP_MEASURES = [
  ["lat", "Latency", "Round trip from the Mac to the internet, in milliseconds. Lower is better.", " ms", f0, "low"],
  ["loss", "Packet loss", "Share of test packets to the internet that were lost, in percent. Lower is better.", "%", f1, "low"],
  ["drop", "Dropouts", "Internet tests where every packet was lost (the line was down), per 100 tests. Lower is better.", " per 100 tests", f1, "low"],
  ["dnsf", "DNS failures", "Name lookups that failed, per 100 lookups. Lower is better.", " per 100 lookups", f1, "low"],
  ["down", "Download", "Data the Macs actually moved down, in Mbit/s. Not a speed test: most minutes are quiet, so the 95th percentile (the busiest minutes) is closest to what the line can do. Higher is better.", " Mbit/s", f1, "high"],
  ["up", "Upload", "Data the Macs actually sent, in Mbit/s. Not a speed test: the 95th percentile (the busiest minutes) is closest to what the line can do.", " Mbit/s", f1, "high"],
  ["macs", "Macs on it", "How many different Macs used each provider in that period.", " Macs", f0, "high"],
];

// Each measure as an average or a percentile. Latency, loss and speeds: of all the minutes.
// Dropouts and DNS failures: of the Macs (a test either failed or did not, so the spread is
// between Macs), where the average is all tests together. Macs on it is a count: no choice.
const ISP_STATS = [["avg", "Average"], ["50", "Median"], ["95", "95th"], ["99", "99th"]];
const ispStat = { lat: "50", loss: "avg", drop: "avg", dnsf: "avg", down: "95", up: "95" };
function ispField(k, st) {
  if (k === "macs") return "macs";
  if (k === "lat") return { avg: "latavg", 50: "lat", 95: "lat95", 99: "lat99" }[st];
  if (k === "loss" || k === "drop" || k === "dnsf") return st === "avg" ? k : k + st;
  return st === "avg" ? k + "avg" : k + st;
}
function ispStatText(k, st, low) {
  const of = k === "drop" || k === "dnsf" ? "Macs" : "minutes";
  if (st === "avg") return of === "Macs" ? "Average: all the tests of all the Macs together." : "Average of every minute.";
  if (st === "50") return `Median: half the ${of} were better than this, half worse.`;
  const share = st === "95" ? "5%" : "1%";
  return (low ? `${st}th percentile: the worst ${share} of ${of} were this bad or worse.` : `${st}th percentile: the busiest ${share} of ${of} reached this or more.`)
    + (of === "Macs" ? " With only a few Macs on a provider, this is its worst Mac." : "");
}

function ispRow(r) {
  const o = { ...r };
  for (const k of Object.keys(o)) if (/^(macs|people|minutes|tests|dropouts|dnsfail|dnstests|asn|isps|(lat|loss|down|up|drop|dnsf)(avg|\d\d)?)$/.test(k)) o[k] = num(o[k]);
  o.drop = o.tests ? o.dropouts / o.tests * 100 : null;
  o.dnsf = o.dnstests ? o.dnsfail / o.dnstests * 100 : null;
  return o;
}

// Good, so-so or poor for a provider, from latency, loss and dropouts.
function ispVerdict(r) {
  if (r.lat == null && r.loss == null) return ["", "No tests yet"];
  if ((r.lat ?? 0) >= 120 || (r.loss ?? 0) >= 3 || (r.drop ?? 0) >= 3) return ["bad", "Poor"];
  if ((r.lat ?? 0) >= 60 || (r.loss ?? 0) >= 1 || (r.drop ?? 0) >= 1) return ["warn", "So-so"];
  return ["good", "Good"];
}

// ---------------- Right now: each provider's last hour, red, amber or green ----------------
// Like a status page: is a provider in trouble now, for the Macs on it, compared with its usual?
// A "problem minute" is a network minute with 5% or more of the test packets lost (the line down
// counts) or a failed name lookup. Each limit is the higher of a fixed floor and a multiple of the
// provider's own usual over the 7 days before, so a line that is always a bit lossy is not red.
let ispNowTimer = null;
const ISP_RAG = {
  bad: ["Problem", "Most likely an outage or a fault on this provider's network now."],
  warn: ["Some trouble", "Worse than usual. Worth watching; act if it turns red."],
  good: ["Normal", "Working as usual."],
  none: ["Too few readings", "Fewer than 10 network tests on this provider in the hour: too little to judge."],
};
function ispRates(r) {
  return {
    hit: r.minutes ? r.hitmin / r.minutes * 100 : null,
    drop: r.tests ? r.dropouts / r.tests * 100 : null,
    dns: r.dnstests ? r.dnsfail / r.dnstests * 100 : null,
    lat: r.lat,
  };
}
// Red, amber or green, and the reasons in plain words. u: the usual rates (may be missing).
function ispNowRag(now, u, tests) {
  if (!tests || tests < 10) return { rag: "none", why: [] };
  const why = [];
  const check = (v, uv, floorBad, multBad, floorWarn, multWarn, say) => {
    if (v == null) return;
    const lvl = v >= Math.max(floorBad, (uv ?? 0) * multBad) ? "bad" : v >= Math.max(floorWarn, (uv ?? 0) * multWarn) ? "warn" : "";
    if (lvl) why.push([lvl, say(v, uv)]);
  };
  const usual = (uv, f) => uv == null ? "" : ` (usually ${f(uv)})`;
  check(now.drop, u?.drop, 5, 4, 2, 2, (v, uv) => `Line down in ${f1(v)} of every 100 tests${usual(uv, f1)}`);
  check(now.hit, u?.hit, 10, 4, 4, 2, (v, uv) => `${f0(v)}% of minutes had lost packets or failed name lookups${usual(uv, x => f1(x) + "%")}`);
  check(now.lat, u?.lat, 150, 2.5, 80, 1.5, (v, uv) => `Slow: ${f0(v)} ms to the internet${usual(uv, x => f0(x) + " ms")}`);
  check(now.dns, u?.dns, 5, 4, 2, 2, (v, uv) => `${f1(v)} of every 100 name lookups failed${usual(uv, f1)}`);
  const rag = why.some(w => w[0] === "bad") ? "bad" : why.length ? "warn" : "good";
  return { rag, why: why.sort((a, b) => (a[0] === "bad" ? 0 : 1) - (b[0] === "bad" ? 0 : 1)) };
}
async function ispNowCard(el, seq) {
  const got = await apiGet(`/api/isp-now?${new URLSearchParams({ days: 1, by: state.by, t: Math.floor(Date.now() / 60000) })}`);
  const j = answer(got.r, got.j);
  if (seq !== routeSeq) throw new Stale();
  const N = r => { const o = { ...r }; for (const k of ["macs", "minutes", "hitmin", "hitmacs", "lat", "loss", "tests", "dropouts", "dnsfail", "dnstests", "t", "asn"]) if (k in o) o[k] = num(o[k]); return o; };
  const usual = new Map((j.usual || []).map(N).map(r => [r.isp, ispRates(r)]));
  const B = 300000, end = Math.floor(Date.now() / B) * B + B, slots = Array.from({ length: 12 }, (_, i) => end - (12 - i) * B);
  const buckets = new Map();
  for (const b of (j.buckets || []).map(N)) { if (!buckets.has(b.isp)) buckets.set(b.isp, new Map()); buckets.get(b.isp).set(b.t * 1000, b); }
  const order = { bad: 0, warn: 1, good: 2, none: 3 };
  const rows = (j.now || []).map(N).map(r => {
    const rates = ispRates(r), u = usual.get(r.isp);
    return { ...r, rates, u, ...ispNowRag(rates, u, r.tests) };
  }).sort((a, b) => order[a.rag] - order[b.rag] || b.macs - a.macs);
  const hm = t => new Date(t).toLocaleTimeString(undefined, { timeZone: tz(), hour: "2-digit", minute: "2-digit" });
  const nBad = rows.filter(r => r.rag === "bad").length, nWarn = rows.filter(r => r.rag === "warn").length;
  const head = !rows.length ? ["none", "No Mac reported its provider in the last hour."]
    : nBad ? ["bad", `${nBad} provider${nBad === 1 ? "" : "s"} with a problem now${nWarn ? `, ${nWarn} with some trouble` : ""}`]
    : nWarn ? ["warn", `${nWarn} provider${nWarn === 1 ? "" : "s"} worse than usual; none down`]
    : ["good", `All ${rows.length} provider${rows.length === 1 ? "" : "s"} working normally`];
  const bars = r => {
    const mine = buckets.get(r.isp) || new Map();
    return `<div class="rag-bars" aria-label="Each 5 minutes of the last hour">${slots.map(t => {
      const b = mine.get(t);
      if (!b) return `<i class="empty" title="${hm(t)}–${hm(t + B)}: no readings"></i>`;
      // One bad minute in a 5-minute slot is a blip, not trouble.
      const v = b.hitmin < 2 && !b.dropouts ? "good" : ispNowRag(ispRates({ ...b, tests: b.minutes }), r.u, b.minutes >= 3 ? 10 : 0).rag;
      const h = Math.max(8, Math.min(100, (b.minutes ? b.hitmin / b.minutes : 0) * 250));
      return `<i class="${v}" style="height:${v === "good" ? 8 : h}%" title="${hm(t)}–${hm(t + B)}: ${b.hitmacs} of ${b.macs} Mac${b.macs === 1 ? "" : "s"} had a problem${b.dropouts ? `, line down in ${b.dropouts} test${b.dropouts === 1 ? "" : "s"}` : ""}"></i>`;
    }).join("")}</div><div class="rag-axis"><span>60 min ago</span><span>now</span></div>`;
  };
  const tile = r => `<div class="rag-tile rag-${r.rag}">
      <div class="rag-top"><span class="rag-dot ${r.rag}"></span><b>${esc(r.isp)}</b><span class="badge ${r.rag === "none" ? "" : r.rag}">${ISP_RAG[r.rag][0]}</span></div>
      <div class="rag-big">${r.rag === "bad" || r.rag === "warn" ? `${r.hitmacs} of ${r.macs} Mac${r.macs === 1 ? "" : "s"} <span>had a problem</span>` : `${r.macs} Mac${r.macs === 1 ? "" : "s"} <span>on it</span>`}</div>
      ${r.why.length ? `<ul class="rag-why">${r.why.map(([c, t]) => `<li class="${c}">${esc(t)}</li>`).join("")}</ul>` : `<p class="rag-what">${esc(ISP_RAG[r.rag][1])}${r.rag === "good" ? ` Median ${f0(r.lat)} ms to the internet.` : ""}</p>`}
      ${r.rag === "bad" || r.rag === "warn" ? `<p class="rag-what">${esc(ISP_RAG[r.rag][1])}${r.macs < 3 ? ` Only ${r.macs === 1 ? "one Mac" : r.macs + " Macs"} on it, so this may be ${r.macs === 1 ? "that home's own line" : "their own lines"}, not the provider.` : ""}</p>` : ""}
      ${bars(r)}
    </div>`;
  el.innerHTML = cardHead("Right now: the last 60 minutes",
      `Each provider's last hour, like a status page, against its own usual over the 7 days before. Red: a problem now (likely an outage). Amber: worse than usual. Green: normal. The bars are each 5 minutes; taller and redder means more of its Macs had lost packets, a dropped line or failed name lookups. Refreshes every 2 minutes; last read ${hm(Date.now())}.`) +
    `<div class="callout rag-head ${head[0]}"><span class="rag-dot ${head[0]}"></span><b>${head[1]}</b></div>` +
    (rows.length ? `<div class="rag-grid">${rows.map(tile).join("")}</div>`
      : `<p class="empty">Nothing to judge: no Mac sent a network reading with its provider in the last hour. Macs that are asleep or off send nothing.</p>`);
}

async function ispView() {
  clearInterval(ispNowTimer);
  const seq = routeSeq;
  const nowEl = document.createElement("div");
  nowEl.className = "card rag-card";
  nowEl.id = "isp-now";
  const nowP = ispNowCard(nowEl, seq).catch(e => { if (e instanceof Stale) throw e; nowEl.innerHTML = cardHead("Right now: the last 60 minutes", "") + `<p class="empty">Could not read the last hour: ${esc(e.message)}</p>`; });
  const [j] = await Promise.all([api("isp"), nowP]);
  // Dropout and DNS spreads between Macs come from a second query, joined on hour or day and provider.
  const spread = new Map((j.spread || []).map(r => [r.t + "|" + r.isp, r]));
  const series = (j.series || []).map(r => ispRow({ ...spread.get(r.t + "|" + r.isp), ...r }));
  const summary = (j.summary || []).map(ispRow).sort((a, b) => b.macs - a.macs);
  const macs = (j.macs || []).map(ispRow);
  const hourly = state.days <= 2;
  const unitT = hourly ? "hour" : "day";
  const T = t => new Date((t.length === 13 ? t.replace(" ", "T") + ":00" : t + "T12:00") + ":00Z");
  const top = summary.slice(0, ispTop);
  const shown = new Set(top.map(r => r.isp));
  const color = new Map(summary.map((r, i) => [r.isp, pal(i)]));
  const m = ISP_MEASURES.find(x => x[0] === ispMeasure) || ISP_MEASURES[0];
  const st = m[0] === "macs" ? null : ispStat[m[0]], field = st ? ispField(m[0], st) : "macs";
  const stName = st ? ` (${st === "avg" ? "average" : st === "50" ? "median" : st + "th percentile"})` : "";
  const tested = summary.filter(r => r.tests >= 10);
  const best = [...tested].sort((a, b) => a.lat - b.lat)[0];
  const worstDrop = [...tested].sort((a, b) => b.drop - a.drop)[0];
  const totalMacs = new Set(macs.map(x => x.serial)).size;

  const missing = j.missing || [];
  const tooOld = v => { const p = String(v || "").split(".").map(Number); if (p.length < 3 || p.some(isNaN)) return false; return p[0] < 1 || (p[0] === 1 && (p[1] === 0 && p[2] < 26)); };
  const old = missing.filter(x => tooOld(x.app)), blocked = missing.filter(x => !tooOld(x.app));
  const needs = `<div class="callout ${missing.length || !summary.length ? "bad-call" : ""}" id="isp-needs">
      <p><b>${missing.length ? `${missing.length} Mac${missing.length === 1 ? "" : "s"} sent network readings in ${periodText()} but no internet provider.` : summary.length ? "What this page needs from each Mac" : "No provider has been reported yet."}</b></p>
      <table class="keep needs"><thead><tr><th>Needed</th><th>Why</th>${missing.length ? "<th>Macs missing it</th>" : ""}</tr></thead><tbody>
        <tr><td>System Sentinel <b>1.0.26 or later</b></td><td>Older versions do not look up the provider.</td>${missing.length ? `<td>${old.length ? `<span class="badge bad">${old.length}</span>` : `<span class="badge good">0</span>`}</td>` : ""}</tr>
        <tr><td>The network (Zscaler, firewall, proxy) lets the Mac reach <code>https://ip.zscaler.com</code> and <code>https://1.1.1.1/cdn-cgi/trace</code></td><td>They tell the Mac the public address of the line it is on. Behind Zscaler, ip.zscaler.com names the line's own address; if it names only Zscaler's, no provider is sent.</td>${missing.length ? `<td rowspan="3">${blocked.length ? `<span class="badge bad">${blocked.length}</span><span class="sub">one of these three</span>` : `<span class="badge good">0</span>`}</td>` : ""}</tr>
        <tr><td>DNS TXT lookups of <code>*.origin.asn.cymru.com</code>, <code>*.origin6.asn.cymru.com</code> and <code>*.asn.cymru.com</code> through the Mac's own DNS servers</td><td>Team Cymru turns that address into the provider's name and network (AS number).</td></tr>
        <tr><td>The settings profile does not set <code>DisableISPLookup</code> to <code>true</code>, and <code>MetricsCollectNetwork</code> is not <code>false</code></td><td>Either one turns the lookup off on purpose.</td></tr>
      </tbody></table>
      ${missing.length ? `<details class="needs-list"><summary class="btn">Show the ${missing.length} Mac${missing.length === 1 ? "" : "s"}</summary><div id="isp-missing"></div></details>` : ""}
    </div>`;
  const needsCard = `<div class="card">${cardHead("Why a Mac may have no provider", "Each Mac looks the provider up itself. This is what it needs; check the network rules once, at rollout.")}${needs}</div>`;
  view().innerHTML = pageHead("ISP performance", `Each internet provider (ISP) the Macs used, against the others, ${hourly ? "hour by hour" : "day by day"} over ${periodText()}. Each Mac looks up the provider of the line it is on. Times in ${esc(tz())}.`) + (summary.length ? `
    <div class="grid g4">
      <div class="card kpi tone-accent"><div class="l">Providers seen</div><div class="v">${summary.length}</div><div class="s">Used by ${totalMacs} Mac${totalMacs === 1 ? "" : "s"} in ${periodText()}</div></div>
      <div class="card kpi"><div class="l">Lowest latency</div><div class="v" style="font-size:22px">${best ? esc(best.isp) : "–"}</div><div class="s">${best ? `Median ${f0(best.lat)} ms to the internet, on ${best.macs} Mac${best.macs === 1 ? "" : "s"}` : "Not enough tests yet (10 per provider)"}</div></div>
      <div class="card kpi"><div class="l">Most dropouts</div><div class="v" style="font-size:22px">${worstDrop && worstDrop.drop > 0 ? esc(worstDrop.isp) : "None"}</div><div class="s">${worstDrop && worstDrop.drop > 0 ? `${f1(worstDrop.drop)} tests in every 100 found the line down` : "No provider's line went down in a test"}</div></div>
      <div class="card kpi"><div class="l">Most used</div><div class="v" style="font-size:22px">${esc(summary[0].isp)}</div><div class="s">${summary[0].macs} Mac${summary[0].macs === 1 ? "" : "s"}, ${summary[0].people} ${summary[0].people === 1 ? "person" : "people"}</div></div>
    </div>
    ${missing.length ? needsCard : ""}
    <div class="card accent" style="--c:var(--net)">${cardHead(`${m[1]}${stName} by provider, per ${unitT}`, m[2] + (st ? " " + ispStatText(m[0], st, m[5] === "low") : "") + (summary.length > ispTop ? ` The ${ispTop} providers with the most Macs are drawn; all are in the table below.` : ""), segBtns(ISP_MEASURES.map(x => [x[0], x[1]]), ispMeasure, "ism"))}
      ${st ? `<div class="isp-stat"><span class="muted">Show</span>${segBtns(ISP_STATS, st, "iss")}</div>` : `<p class="muted small">A count of Macs: there is no average or percentile to pick.</p>`}
      <div id="isp-chart"></div></div>
    <div class="card">${cardHead(`Providers compared ${count(summary.length)}`, `Over ${periodText()}. Latency, loss, dropouts and DNS come from the automatic network tests the Macs run; "Busiest down/up" are the data actually moved (95th percentile of the minutes), not a speed test. Dropouts = tests where the line was down; DNS fails = failed name lookups, each per 100. Providers on fewer than 3 Macs say more about those homes than about the provider.`)}<div id="isp-table"></div></div>
    <div class="card">${cardHead(`Each Mac's provider ${count(macs.length)}`, "The provider and public address each Mac was on when last seen, newest first. More than one provider means the person moved between lines (home, office, phone hotspot).")}<div id="isp-macs"></div></div>
    ${missing.length ? "" : needsCard}`
    : `<div class="card"><p class="empty">No Mac has reported its internet provider in ${periodText()} yet.</p>${needs}</div>`);
  const ph = view().querySelector(".page-head");
  ph ? ph.after(nowEl) : view().prepend(nowEl);
  ispNowTimer = setInterval(() => {
    if (location.hash !== "#isp" || !document.getElementById("isp-now")) return clearInterval(ispNowTimer);
    if (!document.hidden) ispNowCard(nowEl, routeSeq).catch(() => { });
  }, 120000);
  if (missing.length) table($("#isp-missing"), missing, [
    { key: "person", label: "Person", fmt: x => `<a href="#mac/${esc(x.serial)}"><b>${esc(x.person)}</b></a><span class="sub">${esc(x.office)} · ${esc(x.serial)}</span>` },
    { key: "app", label: "App version", fmt: x => `${esc(x.app || "?")}${tooOld(x.app) ? ` <span class="badge bad">update</span>` : ""}` },
    { key: "reason", label: "Most likely", sort: x => tooOld(x.app) ? 0 : 1, fmt: x => tooOld(x.app) ? "App older than 1.0.26" : "Lookup blocked by the network, or turned off by the profile" },
    { key: "last", label: "Last seen", sort: x => x.last, fmt: x => x.last ? new Date(String(x.last).replace(" ", "T").replace(/(\.\d+)?( UTC)?$/, "Z")).toLocaleString(undefined, { timeZone: tz(), weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }) : "–" },
  ], { sort: "last", dir: -1 });
  if (!summary.length) return;

  view().querySelectorAll("[data-ism]").forEach(b => b.onclick = () => { ispMeasure = b.dataset.ism; route(true); });
  view().querySelectorAll("[data-iss]").forEach(b => b.onclick = () => { ispStat[m[0]] = b.dataset.iss; route(true); });
  const byIsp = new Map();
  for (const r of series) if (shown.has(r.isp)) { if (!byIsp.has(r.isp)) byIsp.set(r.isp, []); byIsp.get(r.isp).push([T(r.t), r[field]]); }
  const axis = periodAxis(hourly);
  // The server's window is rolling (now minus N days), so it can start part-way into an extra day.
  const inside = p => +p[0] >= axis.from && +p[0] <= axis.to;
  lineChart($("#isp-chart"), top.filter(r => byIsp.has(r.isp)).map(r => ({ name: r.isp, color: color.get(r.isp), unit: m[3], points: byIsp.get(r.isp).filter(inside).sort((a, b) => a[0] - b[0]) })),
    { utc: true, height: 240, min: 0, fmt: m[4], gap: (hourly ? 3 : 2) * (hourly ? 3600000 : 86400000), ...axis });

  table($("#isp-table"), summary, [
    { key: "isp", label: "Provider", fmt: r => `<span class="cause"><i style="background:${color.get(r.isp)}"></i><b>${esc(r.isp)}</b></span><span class="sub">AS${esc(r.asn ?? "?")}${r.macs < 3 ? " · few Macs: read with care" : ""}</span>` },
    { key: "verdict", label: "Verdict", sort: r => ({ good: 0, warn: 1, bad: 2 }[ispVerdict(r)[0]] ?? -1), fmt: r => { const [c, t] = ispVerdict(r); return `<span class="badge ${c}">${t}</span>`; } },
    { key: "macs", label: "Macs", num: true, fmt: r => `${r.macs}<span class="sub">${r.people} ${r.people === 1 ? "person" : "people"}</span>` },
    { key: "lat", label: "Latency", num: true, fmt: r => r.lat == null ? "–" : `${f0(r.lat)} ms<span class="sub">worst 5%: ${f0(r.lat95)} ms</span>` },
    { key: "loss", label: "Packet loss", num: true, fmt: r => r.loss == null ? "–" : `<span class="${r.loss >= 3 ? "bad" : r.loss >= 1 ? "warn" : ""}">${f1(r.loss)}%</span>` },
    { key: "drop", label: "Dropouts /100 tests", num: true, fmt: r => r.drop == null ? "–" : `<span class="${r.drop >= 3 ? "bad" : r.drop >= 1 ? "warn" : ""}">${f1(r.drop)}</span><span class="sub">of ${f0(r.tests)} tests</span>` },
    { key: "dnsf", label: "DNS fails /100", num: true, fmt: r => r.dnsf == null ? "–" : `<span class="${r.dnsf >= 2 ? "bad" : r.dnsf >= 0.5 ? "warn" : ""}">${f1(r.dnsf)}</span>` },
    { key: "down95", label: "Busiest down", num: true, fmt: r => r.down95 == null ? "–" : `${f1(r.down95)} Mbit/s` },
    { key: "up95", label: "Busiest up", num: true, fmt: r => r.up95 == null ? "–" : `${f1(r.up95)} Mbit/s` },
  ], { sort: "macs", dir: -1 });

  table($("#isp-macs"), macs, [
    { key: "person", label: "Person", fmt: x => `<a href="#mac/${esc(x.serial)}"><b>${esc(x.person)}</b></a><span class="sub">${esc(x.office)} · ${esc(x.serial)}</span>` },
    { key: "isp", label: "Provider when last seen", fmt: x => `${esc(x.isp)} <span class="sub">AS${esc(x.asn ?? "?")}</span>` },
    { key: "ip", label: "Public address", fmt: x => `<code>${esc(x.ip || "–")}</code>` },
    { key: "last", label: "Last seen", sort: x => x.last, fmt: x => x.last ? new Date(String(x.last).replace(" ", "T").replace(/(\.\d+)?( UTC)?$/, "Z")).toLocaleString(undefined, { timeZone: tz(), weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }) : "–" },
    { key: "isps", label: "Providers used", num: true },
  ], { sort: "last", dir: -1 });
}
