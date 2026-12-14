"use strict";
// System Sentinel fleet console. No framework: sign-in (passkeys, emailed codes, invite links), five views and a Mac page.

const CAUSES = {
  mem:  { name: "Memory",          what: "Not enough memory for the apps in use: the Mac swaps to disk and stalls. Close heavy apps, or the Mac needs more memory." },
  cpu:  { name: "Processor",       what: "Apps keep the processor flat out. The Apps list on the Mac's page shows which." },
  heat: { name: "Heat",            what: "Running hot and slowing itself down. Usually one heavy app, or blocked vents." },
  wifi: { name: "Wi-Fi signal",    what: "Weak Wi-Fi signal. Sit closer to an access point; if a whole office shows it, coverage needs work." },
  lan:  { name: "Office network",  what: "Slow or dropping between the Mac and its router: the office network, or the home router." },
  net:  { name: "Internet & Zscaler", what: "Slow beyond the router: the internet line, the provider, or the Zscaler path." },
  dns:  { name: "Name lookups",    what: "DNS lookups failing or slow, so every new connection waits." },
};
const CK = Object.keys(CAUSES);
const $ = (s, el = document) => el.querySelector(s);
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const num = v => (v === null || v === undefined || v === "" ? null : Number(v));
const f0 = v => (v == null || isNaN(v) ? "–" : Math.round(v).toLocaleString());
const f1 = v => (v == null || isNaN(v) ? "–" : (Math.round(v * 10) / 10).toLocaleString());
const css = n => getComputedStyle(document.documentElement).getPropertyValue(n).trim();
const scoreClass = s => (s == null ? "" : s >= 85 ? "good" : s >= 70 ? "warn" : "bad");
const tz = () => state.meta?.timeZone || "UTC";
const when = iso => iso ? new Date(iso).toLocaleString(undefined, { timeZone: tz(), weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }) : "–";
const ago = iso => {
  if (!iso) return "–";
  const m = (Date.now() - new Date(iso)) / 60000;
  return m < 2 ? "just now" : m < 90 ? `${Math.round(m)} min ago` : m < 48 * 60 ? `${Math.round(m / 60)} h ago` : `${Math.round(m / 1440)} days ago`;
};
const causeTag = k => k ? `<span class="cause"><i style="background:var(--${k})"></i>${CAUSES[k].name}</span>` : `<span class="muted">None</span>`;
const topCause = r => { let best = null, v = 1; for (const k of CK) { const x = num(r["p_" + k]) || 0; if (x > v) { v = x; best = k; } } return best; };

// ---------------- sign-in ----------------
// The server sets an HttpOnly cookie; this page never sees a token.
let config, me = null;
const b64url = buf => btoa(String.fromCharCode(...new Uint8Array(buf))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const unb64url = s => Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), c => c.charCodeAt(0));
const FOLDER_NAMES = { unusedapps: "Unused apps", photofolders: "Photo folders", nodemodules: "node_modules folders", downloads: "Downloads", movies: "Movies", installers: "Installers", documents: "Documents", pictures: "Pictures", mail: "Mail", caches: "Caches", desktop: "Desktop", trash: "Bin", music: "Music", library: "Library", developer: "Developer", xcode: "Xcode", simulators: "Simulators", docker: "Docker", backups: "iPhone backups", cloud: "iCloud Drive", onedrive: "OneDrive" };
const folder = k => FOLDER_NAMES[k] || (k.charAt(0).toUpperCase() + k.slice(1));

async function auth(path, body) {
  const r = await fetch(`/auth/${path}`, body === undefined ? {} : { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(j.error || `HTTP ${r.status}`);
  return j;
}
const hasPasskeys = () => !!(window.PublicKeyCredential && navigator.credentials);

async function passkeySignIn() {
  const o = await auth("passkey/options", { kind: "login" });
  const c = await navigator.credentials.get({ publicKey: { ...o, challenge: unb64url(o.challenge) } });
  const r = c.response;
  return auth("passkey/login", { id: c.id, clientDataJSON: b64url(r.clientDataJSON), authenticatorData: b64url(r.authenticatorData), signature: b64url(r.signature) });
}

async function addPasskey() {
  const o = await auth("passkey/options", { kind: "register" });
  const c = await navigator.credentials.create({ publicKey: { ...o, challenge: unb64url(o.challenge),
    user: { ...o.user, id: unb64url(o.user.id) }, excludeCredentials: o.excludeCredentials.map(x => ({ ...x, id: unb64url(x.id) })) } });
  const r = c.response;
  if (!r.getPublicKey) throw new Error("This browser is too old to add a passkey. Update it and try again.");
  await auth("passkey/register", { id: c.id, clientDataJSON: b64url(r.clientDataJSON), authenticatorData: b64url(r.getAuthenticatorData()),
    publicKey: b64url(r.getPublicKey()), alg: r.getPublicKeyAlgorithm(), device: navigator.platform || "" });
}

// The sign-in page: a passkey button, and (when the stack sends email) a 6-digit code.
function signInPage(msg = "") {
  document.body.classList.add("signed-out");
  view().innerHTML = `<div class="signin card">
    <h2>Sign in to System Sentinel Fleet</h2>
    ${msg ? `<p class="error">${esc(msg)}</p>` : ""}
    ${hasPasskeys() ? `<button id="pk" class="primary">Sign in with a passkey</button>` : ""}
    <form id="codeForm">
      <p class="muted">Or get a 6-digit code by email</p>
      <input id="email" type="email" autocomplete="username webauthn" placeholder="you@company.com" required>
      <button>Email me a code</button>
    </form>
    <form id="verifyForm" hidden>
      <p>We sent a code to <b id="sentTo"></b>. It works for 10 minutes.</p>
      <input id="code" inputmode="numeric" autocomplete="one-time-code" pattern="[0-9]{6}" maxlength="6" placeholder="123456" required>
      <button class="primary">Sign in</button>
    </form>
  </div>`;
  const fail = e => signInPage(e.name === "NotAllowedError" ? "" : e.message);
  $("#pk")?.addEventListener("click", () => passkeySignIn().then(signedIn, fail));
  $("#codeForm").onsubmit = async e => {
    e.preventDefault();
    const email = $("#email").value.trim();
    try {
      const r = await auth("code", { email });
      if (!r.codes) return signInPage("Codes by email are not set up here. Use a passkey, or ask for an invite link.");
      $("#codeForm").hidden = true; $("#verifyForm").hidden = false; $("#sentTo").textContent = email; $("#code").focus();
    } catch (err) { signInPage(err.message); }
  };
  $("#verifyForm").onsubmit = async e => {
    e.preventDefault();
    try { await auth("verify", { email: $("#sentTo").textContent, code: $("#code").value.trim() }); signedIn(); }
    catch (err) { signInPage(err.message); }
  };
}

// After an invite link or a code: offer a passkey once, so next time is one tap.
function offerPasskey() {
  view().innerHTML = `<div class="signin card">
    <h2>Add a passkey</h2>
    <p>Next time, sign in with Face ID, Touch ID or your device's passcode instead of a code. On an iPhone or Mac it syncs through iCloud Keychain to your other Apple devices.</p>
    <button id="add" class="primary">Add a passkey</button> <button id="skip">Not now</button>
    <p id="pkmsg" class="error"></p></div>`;
  $("#add").onclick = () => addPasskey().then(() => { me.passkeys++; signedIn(); }, e => { $("#pkmsg").textContent = e.name === "NotAllowedError" ? "Cancelled." : e.message; });
  $("#skip").onclick = () => { me.skip = true; signedIn(); };
}

async function signedIn() {
  try { me = { ...me, ...(await auth("me")) }; } catch { return signInPage(); }
  document.body.classList.remove("signed-out");
  setWho(me.email);
  if (!me.passkeys && !me.skip && hasPasskeys()) return offerPasskey();
  if (location.hash.startsWith("#invite=")) history.replaceState(null, "", location.pathname + "#overview");
  route();
}

async function ensureSignedIn() {
  const m = location.hash.match(/^#invite=([A-Za-z0-9_-]+)/);
  if (m) {
    history.replaceState(null, "", location.pathname + "#overview");
    try { await auth("invite", { token: m[1] }); } catch (e) { signInPage(e.message); return false; }
  }
  try { me = await auth("me"); } catch { signInPage(); return false; }
  setWho(me.email);
  if (!me.passkeys && hasPasskeys()) { offerPasskey(); return false; }
  return true;
}

// ---------------- data ----------------
const state = { days: 7, by: "office", cache: new Map(), meta: null, fleet: null };
async function api(path, params = {}) {
  const q = new URLSearchParams({ days: state.days, by: state.by, ...params });
  const key = `${path}?${q}`;
  if (state.cache.has(key)) return state.cache.get(key);
  const p = (async () => {
    const r = await fetch(`/api/${key}`);
    if (r.status === 401 && !config.local) { signInPage("Your session ended. Sign in again."); throw new Error("signed out"); }
    const j = await r.json().catch(() => ({}));
    if (!r.ok) throw new Error(j.error || j.message || `HTTP ${r.status}`);
    state.meta = j.meta;
    return j;
  })();
  state.cache.set(key, p);
  p.catch(() => state.cache.delete(key));
  return p;
}

// One row per Mac for this period, with the previous period alongside.
async function fleet() {
  const j = await api("fleet");
  const now = new Map(), before = new Map();
  for (const r of j.macs) (r.period === "now" ? now : before).set(r.serial, r);
  const macs = [...now.values()].map(r => {
    const m = { ...r };
    for (const k of Object.keys(m)) if (!["serial", "period", "person", "department", "office", "model", "chip", "macos", "app", "last_seen"].includes(k)) m[k] = num(m[k]);
    const b = before.get(r.serial);
    m.before = b ? num(b.score) : null;
    m.delta = m.before == null ? null : m.score - m.before;
    m.cause = topCause(m);
    m.beforeParts = b ? Object.fromEntries(CK.map(k => [k, num(b["p_" + k])])) : null;
    return m;
  });
  const dl = $("#people");
  dl.innerHTML = macs.map(m => `<option value="${esc(m.person)} · ${esc(m.serial)}">`).join("");
  state.fleet = macs;
  return macs;
}

// ---------------- charts ----------------
const tip = document.createElement("div");
tip.className = "tip"; tip.hidden = true; document.body.appendChild(tip);
function showTip(e, html) { tip.innerHTML = html; tip.hidden = false; const x = Math.min(e.clientX + 14, innerWidth - tip.offsetWidth - 8); tip.style.left = x + "px"; tip.style.top = (e.clientY + 14) + "px"; }
function hideTip() { tip.hidden = true; }
document.addEventListener("click", hideTip);   // tap elsewhere closes the details on a phone

// series: [{name, color, points: [[Date, value]], unit}], opts: {height, max, min, fmt}
function lineChart(el, series, opts = {}) {
  const W = el.clientWidth || 600, H = opts.height || 180, L = 44, R = 10, T = 10, B = 24;
  const pts = series.flatMap(s => s.points).filter(p => p[1] != null && !isNaN(p[1]));
  if (!pts.length) { el.innerHTML = `<p class="empty">No data for this period.</p>`; return; }
  const t0 = Math.min(...pts.map(p => +p[0])), t1 = Math.max(...pts.map(p => +p[0])) || t0 + 1;
  let lo = opts.min ?? Math.min(0, ...pts.map(p => p[1])), hi = opts.max ?? Math.max(...pts.map(p => p[1]));
  if (hi <= lo) hi = lo + 1;
  hi = opts.max ?? hi * 1.08;
  const x = t => L + (W - L - R) * ((+t - t0) / Math.max(1, t1 - t0)), y = v => T + (H - T - B) * (1 - (v - lo) / (hi - lo));
  const fmt = opts.fmt || f1;
  // Heat-map hours are already local time strings, read as UTC: show them in UTC so they stay put.
  const zone = opts.utc ? "UTC" : tz();
  let svg = `<svg viewBox="0 0 ${W} ${H}" height="${H}">`;
  for (let i = 0; i <= 4; i++) { const v = lo + (hi - lo) * i / 4; svg += `<line class="gridline" x1="${L}" x2="${W - R}" y1="${y(v)}" y2="${y(v)}"/><text class="axis" x="${L - 6}" y="${y(v) + 4}" text-anchor="end">${fmt(v)}</text>`; }
  const span = t1 - t0, ticks = 6;
  for (let i = 0; i <= ticks; i++) {
    const t = new Date(t0 + span * i / ticks);
    const label = span > 2.5 * 86400000 ? t.toLocaleDateString(undefined, { timeZone: zone, weekday: "short", day: "numeric" }) : t.toLocaleTimeString(undefined, { timeZone: zone, hour: "2-digit", minute: "2-digit" });
    svg += `<text class="axis" x="${x(t)}" y="${H - 6}" text-anchor="middle">${label}</text>`;
  }
  const gap = opts.gap || 3 * 3600000;
  for (const s of series) {
    let d = "", prev = null;
    for (const [t, v] of s.points) {
      if (v == null || isNaN(v)) { prev = null; continue; }
      d += (prev && +t - prev < gap ? "L" : "M") + x(t).toFixed(1) + "," + y(v).toFixed(1);
      prev = +t;
    }
    svg += `<path d="${d}" fill="none" stroke="${s.color}" stroke-width="2" stroke-linejoin="round"/>`;
  }
  svg += `<line class="cursor" x1="0" x2="0" y1="${T}" y2="${H - B}" stroke="${css("--muted")}" stroke-dasharray="3 3" visibility="hidden"/></svg>`;
  el.innerHTML = `<div class="chart">${svg}</div>` + (series.length > 1 ? `<div class="legend">${series.map(s => `<span class="cause"><i style="background:${s.color}"></i>${esc(s.name)}</span>`).join("")}</div>` : "");
  const sv = $("svg", el), cur = $(".cursor", el);
  const times = [...new Set(series.flatMap(s => s.points.map(p => +p[0])))].sort((a, b) => a - b);
  sv.addEventListener("mousemove", e => {
    const r = sv.getBoundingClientRect(), px = (e.clientX - r.left) * W / r.width;
    const t = t0 + (px - L) / (W - L - R) * (t1 - t0);
    let best = times[0];
    for (const tt of times) if (Math.abs(tt - t) < Math.abs(best - t)) best = tt;
    cur.setAttribute("x1", x(best)); cur.setAttribute("x2", x(best)); cur.setAttribute("visibility", "visible");
    const rows = series.map(s => { const p = s.points.find(p => +p[0] === best); return p && p[1] != null ? `<div><span class="cause"><i style="background:${s.color}"></i>${esc(s.name)}</span>: <b style="display:inline">${fmt(p[1])}${s.unit || ""}</b></div>` : ""; }).join("");
    showTip(e, `<b>${new Date(best).toLocaleString(undefined, { timeZone: zone, weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" })}</b>${rows}${opts.extra ? opts.extra(best) : ""}`);
  });
  sv.addEventListener("mouseleave", () => { cur.setAttribute("visibility", "hidden"); hideTip(); });
}

function causeBar(parts, total) {
  const sum = CK.reduce((a, k) => a + (parts[k] || 0), 0);
  if (sum < 0.05) return `<div class="stack"></div><div class="legend"><span>No points lost.</span></div>`;
  const bar = CK.filter(k => parts[k] > 0).map(k => `<span title="${CAUSES[k].name}: ${f1(parts[k])} points" style="width:${(parts[k] / sum * 100).toFixed(2)}%;background:var(--${k})"></span>`).join("");
  const legend = CK.filter(k => parts[k] >= 0.05).sort((a, b) => parts[b] - parts[a])
    .map(k => `<span class="cause"><i style="background:var(--${k})"></i>${CAUSES[k].name} <b>${f1(parts[k])}</b> (${Math.round(parts[k] / sum * 100)}%)</span>`).join("");
  return `<div class="stack">${bar}</div><div class="legend">${legend}</div>`;
}

// Sortable table: cols [{key, label, num, fmt(row)->html, sort(row)->value}]
function table(el, rows, cols, opts = {}) {
  let sortKey = opts.sort || cols[0].key, dir = opts.dir || 1;
  const draw = () => {
    const c = cols.find(c => c.key === sortKey);
    const val = r => (c.sort ? c.sort(r) : r[c.key]);
    const sorted = [...rows].sort((a, b) => { const x = val(a), y = val(b); if (x == null) return 1; if (y == null) return -1; return (x > y ? 1 : x < y ? -1 : 0) * dir; });
    const shown = opts.limit ? sorted.slice(0, opts.limit) : sorted;
    el.innerHTML = `<label class="sortby">Sort by <select>${cols.map(c => `<option value="${c.key}" ${c.key === sortKey ? "selected" : ""}>${esc(c.label)}</option>`).join("")}</select></label><div class="scroll"><table><thead><tr>${cols.map(c => `<th class="${c.num ? "num" : ""}" data-k="${c.key}">${c.label}${c.key === sortKey ? (dir > 0 ? " ▲" : " ▼") : ""}</th>`).join("")}</tr></thead><tbody>${shown.map((r, i) => `<tr class="${opts.click ? "click" : ""}" data-i="${i}">${cols.map(c => `<td class="${c.num ? "num" : ""}" data-l="${esc(c.label)}">${c.fmt ? c.fmt(r) : esc(r[c.key])}</td>`).join("")}</tr>`).join("") || `<tr><td colspan="${cols.length}" class="empty">Nothing here for this period.</td></tr>`}</tbody></table></div>`;
    el.querySelector(".sortby select").onchange = e => { sortKey = e.target.value; dir = cols.find(c => c.key === sortKey).num ? -1 : 1; draw(); };
    el.querySelectorAll("th").forEach(th => th.onclick = () => { const k = th.dataset.k; if (k === sortKey) dir = -dir; else { sortKey = k; dir = cols.find(c => c.key === k).num ? -1 : 1; } draw(); });
    if (opts.click) el.querySelectorAll("tbody tr[data-i]").forEach(tr => tr.onclick = () => opts.click(shown[+tr.dataset.i]));
  };
  draw();
}
function dayRange(list) {
  const d = (list || "").split(",").filter(Boolean).sort();
  if (!d.length) return "–";
  const f = x => new Date(x + "T12:00:00Z").toLocaleDateString(undefined, { timeZone: "UTC", day: "numeric", month: "short" });
  return `${d.length} <span class="muted">${d.length > 1 ? `${esc(f(d[0]))} to ${esc(f(d.at(-1)))}` : esc(f(d[0]))}</span>`;
}
const openMac = r => { location.hash = `#mac/${r.serial}`; };

// ---------------- incidents: office x hour runs with a low score ----------------
function incidents(heat) {
  const byGrp = new Map();
  for (const r of heat) { if (!byGrp.has(r.grp)) byGrp.set(r.grp, []); byGrp.get(r.grp).push(r); }
  const out = [];
  for (const [grp, rows] of byGrp) {
    rows.sort((a, b) => a.h.localeCompare(b.h));
    let run = null;
    const close = () => { if (run && run.rows.length) out.push(run); run = null; };
    for (const r of rows) {
      const s = num(r.score), macs = num(r.macs);
      const bad = s < 75 && macs >= 2;
      const contiguous = run && hourDiff(run.rows.at(-1).h, r.h) <= 1;
      if (bad) { if (!contiguous) close(); run = run || { grp, rows: [] }; run.rows.push(r); } else close();
    }
    close();
  }
  return out.map(i => {
    const parts = Object.fromEntries(CK.map(k => [k, i.rows.reduce((a, r) => a + (num(r["p_" + k]) || 0), 0) / i.rows.length]));
    const cause = CK.reduce((a, k) => (parts[k] > (parts[a] || 0) ? k : a), CK[0]);
    return { grp: i.grp, from: i.rows[0].h, to: i.rows.at(-1).h, hours: i.rows.length, worst: Math.min(...i.rows.map(r => num(r.score))),
      macs: Math.max(...i.rows.map(r => num(r.macs))), cause, parts, lat: Math.max(...i.rows.map(r => num(r.lat) || 0)), loss: Math.max(...i.rows.map(r => num(r.loss) || 0)) };
  }).sort((a, b) => b.to.localeCompare(a.to));
}
const hourDiff = (a, b) => (Date.parse(b.replace(" ", "T") + ":00Z") - Date.parse(a.replace(" ", "T") + ":00Z")) / 3600000;
const hourLabel = h => { const [d, hh] = h.split(" "); const dt = new Date(d + "T12:00:00Z"); return `${dt.toLocaleDateString(undefined, { timeZone: "UTC", weekday: "short", day: "numeric", month: "short" })} ${hh}:00`; };

// ---------------- views ----------------
const view = () => $("#view");
const fleetScore = macs => { const w = macs.reduce((a, m) => a + (m.reports || 0), 0); return w ? macs.reduce((a, m) => a + m.score * (m.reports || 0), 0) / w : null; };
const fleetParts = macs => { const w = macs.reduce((a, m) => a + (m.reports || 0), 0) || 1; return Object.fromEntries(CK.map(k => [k, macs.reduce((a, m) => a + (m["p_" + k] || 0) * (m.reports || 0), 0) / w])); };
const who = m => `<a href="#mac/${esc(m.serial)}">${esc(m.person)}</a><br><span class="muted">${esc(m.office)}</span>`;

async function overview() {
  const [macs, heat] = await Promise.all([fleet(), api("heat").then(j => j.heat)]);
  const score = fleetScore(macs);
  const prevMacs = macs.filter(m => m.before != null);
  const prev = prevMacs.length ? prevMacs.reduce((a, m) => a + m.before, 0) / prevMacs.length : null;
  const nowCount = macs.filter(m => Date.now() - new Date(m.last_seen) < 15 * 60000).length;
  const slow = macs.filter(m => m.score < 70);
  const parts = fleetParts(macs);
  const inc = incidents(heat);
  const lists = [
    { title: "Needs more memory", why: "8 or 16 GB Macs losing the most to memory pressure. Replace, or move them to lighter work.",
      rows: macs.filter(m => m.p_mem >= 6 && m.memgb <= 16).sort((a, b) => b.p_mem - a.p_mem), val: m => `${f0(m.memgb)} GB · ${f0(m.swapin_mb / 1024)} GB swapped in` },
    { title: "Got worse", why: "Score dropped 8 or more points since the period before.",
      rows: macs.filter(m => m.delta <= -8).sort((a, b) => a.delta - b.delta), val: m => `<span class="down">${f0(m.delta)}</span> · ${causeTag(m.cause)}` },
    { title: "Disk nearly full", why: "Under 10% free, or full within 30 days at the current rate.",
      rows: macs.filter(m => (m.free_gb / m.total_gb < 0.1) || (m.days_full != null && m.days_full < 30)).sort((a, b) => a.free_gb - b.free_gb), val: m => `${f0(m.free_gb)} GB free${m.days_full != null && m.days_full < 60 ? `, full in ${f0(m.days_full)} days` : ""}` },
    { title: "Apps crashing", why: "Crash reports this period.",
      rows: macs.filter(m => m.crashes > 0).sort((a, b) => b.crashes - a.crashes), val: m => `${f0(m.crashes)} crash${m.crashes === 1 ? "" : "es"}` },
    { title: "Battery worn", why: "Battery health under 80%: shorter days away from a charger.",
      rows: macs.filter(m => m.battery != null && m.battery < 80).sort((a, b) => a.battery - b.battery), val: m => `${f0(m.battery)}% · ${f0(m.cycles)} cycles` },
    { title: "More Mac than needed", why: "32 GB or more and rarely using half of it: candidates to swap with someone who is short.",
      rows: macs.filter(m => m.memgb >= 32 && m.mem_used < 45).sort((a, b) => b.memgb - a.memgb), val: m => `${f0(m.memgb)} GB · ${f0(m.mem_used)}% used` },
  ];
  view().innerHTML = `
    <div class="grid g4">
      <div class="card kpi"><div class="l">Experience score</div><div class="v ${scoreClass(score)}">${f0(score)}</div>
        <div class="s">${prev == null ? "No earlier period to compare" : `${score >= prev ? `<span class="up">▲ ${f1(score - prev)}</span>` : `<span class="down">▼ ${f1(prev - score)}</span>`} on the ${state.days === 1 ? "day" : state.days + " days"} before`}</div></div>
      <div class="card kpi"><div class="l">Macs reporting</div><div class="v">${macs.length}</div><div class="s">${nowCount} in use in the last 15 minutes</div></div>
      <div class="card kpi"><div class="l">Struggling Macs</div><div class="v ${slow.length ? "bad" : "good"}">${slow.length}</div><div class="s">Score under 70 for the period</div></div>
      <div class="card kpi"><div class="l">Incidents</div><div class="v ${inc.length ? "warn" : "good"}">${inc.length}</div><div class="s">Hours when an ${state.by} as a whole was slow</div></div>
    </div>
    <div class="card"><h2>Where the time goes</h2>
      <p class="lead">Each Mac starts every 2 minutes on 100. Points lost, fleet average, by cause:</p>${causeBar(parts)}
      <p class="muted" style="margin:10px 0 0">${(() => { const k = CK.reduce((a, k) => (parts[k] > parts[a] ? k : a), CK[0]); return parts[k] > 0.5 ? `<b>${CAUSES[k].name}</b> costs the most. ${CAUSES[k].what}` : "Nothing is costing much right now."; })()}</p></div>
    <div class="card"><h2>Experience by ${state.by}</h2><p class="muted" style="margin:0 0 8px">Hourly average score, ${esc(tz())} time. Hover for the main cause.</p><div id="trend"></div></div>
    <div class="card"><div class="row-head"><h2>Incidents</h2><a href="#heat">Open the heat map</a></div>
      ${inc.length ? inc.slice(0, 6).map(i => `<div class="incident ${i.worst >= 65 ? "warn" : ""}"><b>${esc(i.grp)}</b>: ${hourLabel(i.from)}${i.hours > 1 ? ` to ${hourLabel(i.to).split(" ").pop()}` : ""} (${i.hours} h), up to ${i.macs} Macs, score down to <b class="${scoreClass(i.worst)}">${f0(i.worst)}</b>. Mostly ${causeTag(i.cause)}${i.cause === "net" || i.cause === "lan" ? `: internet ${f0(i.lat)} ms, ${f1(i.loss)}% loss at worst` : ""}.</div>`).join("") : `<p class="empty">No ${state.by} had a slow hour in this period.</p>`}
    </div>
    <div class="grid g3">${lists.map(l => `<div class="card"><h3>${l.title} <span class="pill">${l.rows.length}</span></h3><p class="muted" style="margin:0 0 6px">${l.why}</p>
      ${l.rows.length ? `<ul class="list">${l.rows.slice(0, 6).map(m => `<li><span>${who(m)}</span><span>${l.val(m)}</span></li>`).join("")}</ul>${l.rows.length > 6 ? `<a href="#macs">and ${l.rows.length - 6} more</a>` : ""}` : `<p class="empty">None.</p>`}</div>`).join("")}</div>`;
  groupTrend($("#trend"), heat, "score");
}

function groupTrend(el, heat, key) {
  const palette = ["--cpu", "--net", "--mem", "--heat", "--wifi", "--lan", "--good", "--dns"].map(css);
  const byG = new Map(), rowAt = new Map();
  for (const r of heat) {
    const t = new Date(r.h.replace(" ", "T") + ":00Z");
    if (!byG.has(r.grp)) byG.set(r.grp, []);
    byG.get(r.grp).push([t, num(r[key])]);
    rowAt.set(r.grp + "|" + +t, r);
  }
  const groups = [...byG.keys()].sort();
  lineChart(el, groups.map((g, i) => ({ name: g, color: palette[i % palette.length], unit: key === "lat" ? " ms" : "", points: byG.get(g).sort((a, b) => a[0] - b[0]) })),
    { utc: true, height: 220, min: key === "score" ? Math.max(0, Math.floor(Math.min(...heat.map(r => num(r[key]))) / 10) * 10 - 10) : 0, max: key === "score" ? 100 : undefined, fmt: f0, gap: 2 * 3600000,
      extra: t => groups.map(g => { const r = rowAt.get(g + "|" + t); const c = r && topCause(r); return c && num(r["p_" + c]) > 3 ? `<div>${esc(g)}: ${causeTag(c)}</div>` : ""; }).join("") });
}

const HEAT_METRICS = {
  score: { label: "Experience", get: r => num(r.score), lo: 50, hi: 100, good: "high", fmt: f0 },
  lat: { label: "Internet latency (ms)", get: r => num(r.lat), lo: 30, hi: 300, good: "low", fmt: f0 },
  loss: { label: "Packet loss (%)", get: r => num(r.loss), lo: 0, hi: 5, good: "low", fmt: f1 },
  down: { label: "Download (Mbps)", get: r => num(r.down), lo: 2, hi: 50, good: "high", fmt: f1 },
  mem: { label: "Memory used (%)", get: r => num(r.mem), lo: 50, hi: 95, good: "low", fmt: f0 },
  cpu: { label: "Processor p95 (%)", get: r => num(r.cpu), lo: 20, hi: 95, good: "low", fmt: f0 },
};
function heatColor(v, m) {
  if (v == null || isNaN(v)) return null;
  let t = (v - m.lo) / (m.hi - m.lo); t = Math.max(0, Math.min(1, t));
  if (m.good === "high") t = 1 - t;           // t: 0 good .. 1 bad
  const hue = 140 - 140 * t, light = matchMedia("(prefers-color-scheme: dark)").matches ? 38 : 48;
  return `hsl(${hue.toFixed(0)} 70% ${light}%)`;
}
let heatMetric = "score";
async function heatView() {
  const heat = (await api("heat")).heat;
  const hours = [...new Set(heat.map(r => r.h))].sort();
  const daily = state.days > 7;
  const cols = daily ? [...new Set(hours.map(h => h.split(" ")[0]))] : hours;
  const key = r => (daily ? r.h.split(" ")[0] : r.h);
  const groups = [...new Set(heat.map(r => r.grp))].sort();
  const cells = new Map();
  for (const r of heat) { const k = r.grp + "|" + key(r); if (!cells.has(k)) cells.set(k, []); cells.get(k).push(r); }
  const avg = (rows, f) => { const v = rows.map(f).filter(x => x != null && !isNaN(x)); return v.length ? v.reduce((a, b) => a + b, 0) / v.length : null; };
  const m = HEAT_METRICS[heatMetric];
  const narrow = innerWidth < 700;
  const cw = Math.max(narrow ? 10 : 8, Math.min(26, Math.floor((view().clientWidth - (narrow ? 150 : 220)) / Math.max(cols.length, 1)) - 2));
  let html = `<div class="heat" style="grid-template-columns: auto repeat(${cols.length}, ${cw}px)"><div></div>`;
  let lastLab = -9; cols.forEach((c, i) => { const newDay = (i === 0 || c.slice(0, 10) !== cols[i - 1].slice(0, 10)) && i - lastLab >= 4 && (lastLab = i, true); const lab = daily ? (i % 7 === 0 ? c.slice(5) : "") : newDay ? hourLabel(c).replace(/ \d\d:00$/, "").replace(/ \w+$/, "") : ""; html += `<div class="hdr">${esc(lab)}</div>`; });
  for (const g of groups) {
    html += `<div class="row">${esc(g)}</div>`;
    for (const c of cols) {
      const rows = cells.get(g + "|" + c);
      const v = rows ? avg(rows, m.get) : null;
      const col = heatColor(v, m);
      html += `<div class="cell ${col ? "" : "none"}" ${col ? `style="background:${col}"` : ""} data-g="${esc(g)}" data-c="${c}"></div>`;
    }
  }
  html += "</div>";
  view().innerHTML = `<div class="card"><div class="row-head"><div><h2>Heat map: ${state.by === "office" ? "offices" : "departments"} by ${daily ? "day" : "hour"}</h2>
    <p class="muted" style="margin:0">Hours in ${esc(tz())}. ${matchMedia("(hover: hover)").matches ? "Hover" : "Tap"} a square for the cause. Grey: no Macs in use.${narrow ? " Swipe the squares sideways for other days." : ""}</p></div>
    <div class="seg">${Object.entries(HEAT_METRICS).map(([k, x]) => `<button data-m="${k}" class="${k === heatMetric ? "on" : ""}">${x.label.replace(/ \(.*/, "")}</button>`).join("")}</div></div>
    <div class="scroll">${html}</div>
    <div class="scale"><span>${m.good === "high" ? "Worse" : "Better"}: ${m.fmt(m.lo)}</span><div class="bar" style="background:linear-gradient(90deg, ${heatColor(m.lo, m)}, ${heatColor((m.lo + m.hi) / 2, m)}, ${heatColor(m.hi, m)})"></div><span>${m.fmt(m.hi)}+ ${m.label.replace(/.*\(|\)/g, "")}</span></div></div>
    <div class="card"><h2>Incidents</h2>${incidents(heat).map(i => `<div class="incident ${i.worst >= 65 ? "warn" : ""}"><b>${esc(i.grp)}</b>: ${hourLabel(i.from)}${i.hours > 1 ? ` to ${hourLabel(i.to).split(" ").pop()}` : ""}, up to ${i.macs} Macs, score ${f0(i.worst)}. ${causeTag(i.cause)}: ${CAUSES[i.cause].what}</div>`).join("") || `<p class="empty">None in this period.</p>`}</div>`;
  view().querySelectorAll(".seg button").forEach(b => b.onclick = () => { heatMetric = b.dataset.m; heatView(); });
  view().querySelectorAll(".cell[data-c]").forEach(el => {
    el.onmousemove = e => {
      const rows = cells.get(el.dataset.g + "|" + el.dataset.c);
      if (!rows) return showTip(e, `<b>${esc(el.dataset.g)}</b>No Macs in use`);
      const parts = Object.fromEntries(CK.map(k => [k, avg(rows, r => num(r["p_" + k]))]));
      const c = CK.reduce((a, k) => (parts[k] > parts[a] ? k : a), CK[0]);
      showTip(e, `<b>${esc(el.dataset.g)} · ${daily ? el.dataset.c : hourLabel(el.dataset.c)}</b>
        Macs: ${Math.max(...rows.map(r => num(r.macs)))}<br>Experience: <b style="display:inline" class="${scoreClass(avg(rows, r => num(r.score)))}">${f0(avg(rows, r => num(r.score)))}</b>
        <br>Internet: ${f0(avg(rows, r => num(r.lat)))} ms, ${f1(avg(rows, r => num(r.loss)))}% loss, ${f1(avg(rows, r => num(r.down)))} Mbps
        <br>Memory ${f0(avg(rows, r => num(r.mem)))}%, processor ${f0(avg(rows, r => num(r.cpu)))}%
        ${parts[c] > 1 ? `<br>Main cause: ${causeTag(c)}` : ""}`);
    };
    el.onclick = e => { e.stopPropagation(); el.onmousemove(e); };
    el.onmouseleave = hideTip;
  });
}

async function networkView() {
  const [net, heat] = await Promise.all([api("network").then(j => j.paths), api("heat").then(j => j.heat)]);
  const rows = net.map(r => { const o = { ...r }; for (const k of Object.keys(o)) if (!["grp", "path", "link"].includes(k)) o[k] = num(o[k]); return o; });
  // Zscaler versus direct, per group, Wi-Fi and wired together.
  const groups = [...new Set(rows.map(r => r.grp))].sort();
  const wavg = (rs, k) => { const w = rs.reduce((a, r) => a + (r[k] != null ? r.minutes : 0), 0); return w ? rs.reduce((a, r) => a + (r[k] != null ? r[k] * r.minutes : 0), 0) / w : null; };
  const paths = [...new Set(rows.map(r => r.path))];
  const cmp = groups.map(g => {
    const o = { grp: g };
    for (const p of paths) { const rs = rows.filter(r => r.grp === g && r.path === p && r.link !== "hotspot"); o[p] = rs.length ? { lat: wavg(rs, "lat"), down: wavg(rs, "down"), minutes: rs.reduce((a, r) => a + r.minutes, 0) } : null; }
    return o;
  });
  const z = paths.find(p => p !== "Direct");
  view().innerHTML = `
    <div class="card"><h2>Internet latency by ${state.by}</h2><p class="muted" style="margin:0 0 8px">Median round trip to the internet each hour, every Mac in the ${state.by}.</p><div id="latchart"></div></div>
    ${z ? `<div class="card"><h2>${esc(z)} versus direct</h2><p class="lead">The same ${state.by}, the same hours: what the ${esc(z)} path adds. Hotspots left out.</p><div id="zs"></div></div>` : ""}
    <div class="card"><h2>Every path</h2><p class="muted" style="margin:0 0 8px">Local = Mac to router. Weak Wi-Fi = minutes under -70 dBm.</p><div id="paths"></div></div>`;
  const palette = ["--cpu", "--net", "--mem", "--heat", "--wifi", "--lan", "--good", "--dns"].map(css);
  const byG = new Map();
  for (const r of heat) { if (!byG.has(r.grp)) byG.set(r.grp, []); byG.get(r.grp).push([new Date(r.h.replace(" ", "T") + ":00Z"), num(r.lat)]); }
  lineChart($("#latchart"), [...byG.entries()].sort().map(([g, pts], i) => ({ name: g, color: palette[i % palette.length], unit: " ms", points: pts.sort((a, b) => a[0] - b[0]) })), { utc: true, height: 220, min: 0, fmt: f0, gap: 2 * 3600000 });
  if (z) table($("#zs"), cmp.filter(c => c[z] && c.Direct), [
    { key: "grp", label: state.by === "office" ? "Office" : "Department" },
    { key: "dl", label: "Direct latency", num: true, sort: r => r.Direct.lat, fmt: r => `${f0(r.Direct.lat)} ms` },
    { key: "zl", label: `${esc(z)} latency`, num: true, sort: r => r[z].lat, fmt: r => `${f0(r[z].lat)} ms` },
    { key: "add", label: "Added", num: true, sort: r => r[z].lat - r.Direct.lat, fmt: r => { const d = r[z].lat - r.Direct.lat; return `<b class="${d > 40 ? "bad" : d > 15 ? "warn" : "good"}">${d >= 0 ? "+" : ""}${f0(d)} ms</b>`; } },
    { key: "dd", label: "Direct download", num: true, sort: r => r.Direct.down, fmt: r => `${f1(r.Direct.down)} Mbps` },
    { key: "zd", label: `${esc(z)} download`, num: true, sort: r => r[z].down, fmt: r => `${f1(r[z].down)} Mbps` },
  ], { sort: "add", dir: -1 });
  table($("#paths"), rows, [
    { key: "grp", label: state.by === "office" ? "Office" : "Department" },
    { key: "path", label: "Path" }, { key: "link", label: "Link", fmt: r => r.link === "hotspot" ? `<span class="warn">Phone hotspot</span>` : esc(r.link === "wifi" ? "Wi-Fi" : r.link === "ethernet" ? "Wired" : r.link) },
    { key: "macs", label: "Macs", num: true }, { key: "minutes", label: "Minutes", num: true, fmt: r => f0(r.minutes) },
    { key: "lat", label: "Internet", num: true, fmt: r => `${f0(r.lat)} ms` }, { key: "lat95", label: "Worst 5%", num: true, fmt: r => `${f0(r.lat95)} ms` },
    { key: "lan", label: "Local", num: true, fmt: r => `${f1(r.lan)} ms` }, { key: "loss", label: "Loss", num: true, fmt: r => `<span class="${r.loss > 1 ? "bad" : ""}">${f1(r.loss)}%</span>` },
    { key: "down", label: "Down", num: true, fmt: r => f1(r.down) }, { key: "up", label: "Up", num: true, fmt: r => f1(r.up) },
    { key: "dns", label: "DNS", num: true, fmt: r => `${f0(r.dns)} ms${r.dnsfail ? ` <span class="bad">${r.dnsfail} failed</span>` : ""}` },
    { key: "weak_pct", label: "Weak Wi-Fi", num: true, fmt: r => r.link === "wifi" ? `<span class="${r.weak_pct > 20 ? "warn" : ""}">${f0(r.weak_pct)}%</span>` : "–" },
  ], { sort: "minutes", dir: -1 });
}

async function appsView() {
  const [j, macs] = await Promise.all([api("apps"), fleet()]);
  const base = fleetScore(macs);
  const apps = j.apps.map(r => { const o = { ...r }; for (const k of ["macs", "reports", "cpu", "cpumax", "mem", "memmax", "pagein", "gpu", "versions", "score"]) o[k] = num(o[k]); return o; });
  const crashes = j.crashes.map(r => ({ ...r, macs: num(r.macs), n: num(r.n) }));
  view().innerHTML = `<div class="card"><h2>Apps doing the most work</h2><p class="lead">Only apps that stood out in a report are counted (1% of a core, 200 MB, or the top 3 for graphics or disk reads). "Score while running" below the fleet's ${f0(base)} means Macs do worse with it open.</p><div id="apps"></div></div>
    <div class="card"><h2>Crashes</h2><div id="crashes"></div></div>`;
  table($("#apps"), apps, [
    { key: "name", label: "App", fmt: r => `<b>${esc(r.name)}</b>` },
    { key: "macs", label: "Macs", num: true },
    { key: "cpu", label: "Processor (median)", num: true, fmt: r => `${f1(r.cpu)}%` },
    { key: "mem", label: "Memory (median)", num: true, fmt: r => r.mem >= 1024 ? `${f1(r.mem / 1024)} GB` : `${f0(r.mem)} MB` },
    { key: "memmax", label: "Memory (most)", num: true, fmt: r => r.memmax >= 1024 ? `${f1(r.memmax / 1024)} GB` : `${f0(r.memmax)} MB` },
    { key: "pagein", label: "Disk reads per Mac", num: true, fmt: r => r.pagein >= 1024 ? `${f1(r.pagein / 1024)} GB` : `${f0(r.pagein)} MB` },
    { key: "versions", label: "Versions", num: true, fmt: r => `${r.versions}${r.latest ? ` <span class="muted">(${esc(r.latest)})</span>` : ""}` },
    { key: "score", label: "Score while running", num: true, fmt: r => `<b class="${r.score < base - 5 ? "bad" : ""}">${f0(r.score)}</b>` },
  ], { sort: "macs", dir: -1 });
  table($("#crashes"), crashes, [
    { key: "name", label: "What crashed", fmt: r => `<b>${esc(r.name)}</b>` }, { key: "version", label: "Version" },
    { key: "macs", label: "Macs", num: true }, { key: "n", label: "Crashes", num: true },
    { key: "last", label: "Last", fmt: r => esc(when(r.last)), sort: r => r.last }, { key: "days", label: "Days", num: true, fmt: r => dayRange(r.days), sort: r => (r.days || "").split(",").filter(Boolean).length },
  ], { sort: "n", dir: -1 });
}

async function macsView(filter = "") {
  const macs = await fleet();
  const f = filter.toLowerCase();
  const rows = f ? macs.filter(m => [m.person, m.serial, m.office, m.department, m.model].some(x => String(x || "").toLowerCase().includes(f))) : macs;
  view().innerHTML = `<div class="card"><div class="row-head"><h2>Macs <span class="pill">${rows.length}</span></h2><input id="mf" type="search" placeholder="Filter by name, office, model" value="${esc(filter)}"></div><div id="mt"></div></div>`;
  $("#mf").oninput = e => { clearTimeout(macsView.t); macsView.t = setTimeout(() => macsView(e.target.value).then(() => { const i = $("#mf"); i.focus(); i.setSelectionRange(i.value.length, i.value.length); }), 200); };
  table($("#mt"), rows, [
    { key: "person", label: "Person", fmt: r => `<b>${esc(r.person)}</b><br><span class="muted">${esc(r.serial)}</span>` },
    { key: state.by, label: state.by === "office" ? "Office" : "Department" },
    { key: "model", label: "Mac", fmt: r => `${esc(r.chip)}<br><span class="muted">${f0(r.memgb)} GB · macOS ${esc(r.macos)}</span>`, sort: r => r.memgb },
    { key: "score", label: "Score", num: true, fmt: r => `<b class="${scoreClass(r.score)}">${f0(r.score)}</b>${r.delta != null && Math.abs(r.delta) >= 3 ? ` <span class="${r.delta > 0 ? "up" : "down"}">${r.delta > 0 ? "▲" : "▼"}${f0(Math.abs(r.delta))}</span>` : ""}` },
    { key: "cause", label: "Main cause", fmt: r => causeTag(r.cause), sort: r => r.cause || "" },
    { key: "free_gb", label: "Free disk", num: true, fmt: r => `<span class="${r.free_gb / r.total_gb < 0.1 ? "bad" : ""}">${f0(r.free_gb)} GB</span>` },
    { key: "battery", label: "Battery", num: true, fmt: r => r.battery == null ? "–" : `<span class="${r.battery < 80 ? "warn" : ""}">${f0(r.battery)}%</span>` },
    { key: "crashes", label: "Crashes", num: true, fmt: r => (r.crashes ? `<span class="bad">${f0(r.crashes)}</span>` : "0") },
    { key: "last_seen", label: "Last seen", fmt: r => esc(ago(r.last_seen)), sort: r => r.last_seen },
  ], { sort: "score", dir: 1, click: openMac });
}

async function macView(serial) {
  const [j, macs] = await Promise.all([api("device", { serial }), fleet().catch(() => [])]);
  const i = j.info[0] || {};
  if (!i.last_seen) { view().innerHTML = `<div class="card"><h2>${esc(serial)}</h2><p>No reports from this Mac in the period.</p></div>`; return; }
  const lc = o => (o ? Object.fromEntries(Object.entries(o).map(([k, v]) => [k.toLowerCase(), v])) : null);
  const dev = lc(JSON.parse(i.device || "{}")), sto = lc(JSON.parse(i.storage || "{}")), scan = lc(i.scan ? JSON.parse(i.scan) : null);
  const me = macs.find(m => m.serial === serial);
  const parts = Object.fromEntries(CK.map(k => [k, num(i["p_" + k])]));
  const score = num(i.score);
  const tl = j.timeline.map(r => ({ ...r, t: new Date(r.t) }));
  const S = (k, f = num) => tl.map(r => [r.t, f(r[k])]);
  // What changed against the period before, in words.
  let change = "";
  if (me?.beforeParts) {
    const d = CK.map(k => [k, (parts[k] || 0) - (me.beforeParts[k] || 0)]).sort((a, b) => Math.abs(b[1]) - Math.abs(a[1]))[0];
    if (Math.abs(me.delta) >= 3) change = `${me.delta < 0 ? `Down <b class="down">${f0(-me.delta)}</b>` : `Up <b class="up">${f0(me.delta)}</b>`} on the period before, mostly ${CAUSES[d[0]].name.toLowerCase()} (${d[1] > 0 ? "+" : ""}${f1(d[1])} points lost).`;
    else change = "About the same as the period before.";
  }
  const top = CK.reduce((a, k) => (parts[k] > (parts[a] || 0) ? k : a), CK[0]);
  view().innerHTML = `
    <div class="card"><div class="row-head"><div><h1>${esc(i.person)}</h1><div class="muted">${esc(serial)} · ${esc(i.office)} · ${esc(i.department)}</div></div>
      <div class="kpi" style="text-align:right"><div class="v ${scoreClass(score)}">${f0(score)}</div><div class="s">Experience score</div></div></div>
      <div class="facts">
        <div><b>${esc(dev.chip)}</b>${esc(dev.model)}</div><div><b>${f0(dev.memorygb)} GB memory</b>${f0(dev.diskgb)} GB disk</div>
        <div><b>macOS ${esc(dev.macos)}</b>System Sentinel ${esc(dev.app)}</div>
        <div><b>${f0(sto.freegb)} GB free</b>${sto.daysuntilfull != null ? `full in ${f0(sto.daysuntilfull)} days` : "not filling up"}</div>
        <div><b>Battery ${i.battery == null ? "–" : f0(num(i.battery)) + "%"}</b>${i.cycles == null ? "" : f0(num(i.cycles)) + " cycles"}</div>
        <div><b>Last seen ${esc(ago(i.last_seen))}</b>${esc(when(i.last_seen))}</div>
      </div></div>
    <div class="card"><h2>Why it scores ${f0(score)}</h2>${causeBar(parts)}
      <p class="lead" style="margin-top:12px">${parts[top] > 1 ? `<b>${CAUSES[top].name}</b>: ${CAUSES[top].what}` : "Nothing is costing this Mac much."} ${change}</p></div>
    <div class="grid g2">
      <div class="card"><h3>Experience</h3><div id="c-score"></div></div>
      <div class="card"><h3>Processor and memory (%)</h3><div id="c-cpu"></div></div>
      <div class="card"><h3>Swapped in from disk (MB)</h3><div id="c-swap"></div></div>
      <div class="card"><h3>Network (ms)</h3><div id="c-net"></div></div>
      <div class="card"><h3>Wi-Fi signal (dBm) and download (Mbps)</h3><div id="c-wifi"></div></div>
      <div class="card"><h3>Battery (%) and power (W)</h3><div id="c-bat"></div></div>
    </div>
    <div class="card"><h2>Apps</h2><div id="apps"></div></div>
    <div class="grid g2">
      <div class="card"><h2>Crashes</h2><div id="crashes"></div></div>
      <div class="card"><h2>Time away</h2><p class="muted" style="margin:0 0 6px">When reports stopped and why: locked, asleep, display off, someone else logged in, or the app not running.</p><div id="away"></div></div>
    </div>
    ${scan ? `<div class="card"><h2>Storage scan</h2><p class="muted">From ${esc(when(scan.at))}${scan.fulldiskaccess ? "" : ", without Full Disk Access, so some folders are missing"}. ${scan.localsnapshots ? `${scan.localsnapshots} local Time Machine snapshots.` : ""}</p>
      <div class="grid g2"><div><h3>Biggest folders</h3><ul class="list">${Object.entries(scan.folders || {}).sort((a, b) => b[1] - a[1]).slice(0, 10).map(([k, v]) => `<li><span>${esc(folder(k))}</span><b>${f1(v)} GB</b></li>`).join("")}</ul></div>
      <div><h3>Could be cleaned up</h3><ul class="list">${Object.entries(scan.recoverable || {}).filter(([, v]) => v.gb >= 0.05).sort((a, b) => b[1].gb - a[1].gb).map(([k, v]) => `<li><span>${esc(folder(k))}</span><b>${f1(v.gb)} GB</b></li>`).join("") || `<li class="empty">Nothing.</li>`}</ul></div></div></div>` : ""}`;
  const C = n => css(n);
  lineChart($("#c-score"), [{ name: "Score", color: C("--accent"), points: S("score") }], { min: 0, max: 100, fmt: f0,
    extra: t => { const r = tl.find(r => +r.t === t); if (!r) return ""; const c = topCause(r); return c ? `<div>Main cause: ${causeTag(c)}</div>` : ""; } });
  lineChart($("#c-cpu"), [{ name: "Processor", color: C("--cpu"), unit: "%", points: S("cpu") }, { name: "Memory used", color: C("--mem"), unit: "%", points: S("mem") }], { min: 0, max: 100, fmt: f0 });
  lineChart($("#c-swap"), [{ name: "Swapped in", color: C("--mem"), unit: " MB", points: S("swapin") }], { min: 0, fmt: f0 });
  lineChart($("#c-net"), [{ name: "Internet", color: C("--net"), unit: " ms", points: S("lat") }, { name: "Router", color: C("--lan"), unit: " ms", points: S("lan") }], { min: 0, fmt: f0,
    extra: t => { const r = tl.find(r => +r.t === t); return r ? `<div>${esc(r.link === "wifi" ? "Wi-Fi" : r.link || "")}${r.vpn ? " via " + esc(r.vpn) : ""}${num(r.loss) ? `, ${f1(num(r.loss))}% loss` : ""}</div>` : ""; } });
  lineChart($("#c-wifi"), [{ name: "Signal", color: C("--wifi"), unit: " dBm", points: S("rssi") }, { name: "Download", color: C("--good"), unit: " Mbps", points: S("down") }], { fmt: f0 });
  lineChart($("#c-bat"), [{ name: "Battery", color: C("--good"), unit: "%", points: S("battery") }, { name: "Power", color: C("--heat"), unit: " W", points: S("watts") }], { min: 0, fmt: f0 });
  table($("#apps"), j.apps.map(r => ({ ...r, reports: num(r.reports), cpu: num(r.cpu), cpumax: num(r.cpumax), mem: num(r.mem), pagein: num(r.pagein), score: num(r.score) })), [
    { key: "name", label: "App", fmt: r => `<b>${esc(r.name)}</b> <span class="muted">${esc(r.version || "")}</span>` },
    { key: "reports", label: "Time busy", num: true, fmt: r => `${f0(r.reports * 2)} min` },
    { key: "cpu", label: "Processor", num: true, fmt: r => `${f1(r.cpu)}%` }, { key: "cpumax", label: "Peak", num: true, fmt: r => `${f0(r.cpumax)}%` },
    { key: "mem", label: "Memory (most)", num: true, fmt: r => r.mem >= 1024 ? `${f1(r.mem / 1024)} GB` : `${f0(r.mem)} MB` },
    { key: "pagein", label: "Disk reads", num: true, fmt: r => r.pagein >= 1024 ? `${f1(r.pagein / 1024)} GB` : `${f0(r.pagein)} MB` },
    { key: "score", label: "Score while running", num: true, fmt: r => `<b class="${scoreClass(r.score)}">${f0(r.score)}</b>` },
  ], { sort: "reports", dir: -1 });
  table($("#crashes"), j.crashes.map(r => ({ ...r, n: num(r.n) })), [
    { key: "name", label: "What", fmt: r => `<b>${esc(r.name)}</b> <span class="muted">${esc(r.version)}</span>` }, { key: "n", label: "Times", num: true },
    { key: "last", label: "Last", fmt: r => esc(when(r.last)), sort: r => r.last }], { sort: "n", dir: -1 });
  const reasons = { locked: "Locked", displayOff: "Display off", asleep: "Asleep", otherUser: "Someone else logged in", notRunning: "App not running" };
  table($("#away"), j.away.map(r => ({ ...r, mins: (new Date(r.back) - new Date(r.since)) / 60000 })), [
    { key: "since", label: "From", fmt: r => esc(when(r.since)), sort: r => r.since }, { key: "back", label: "Back", fmt: r => esc(when(r.back)) },
    { key: "mins", label: "For", num: true, fmt: r => r.mins >= 90 ? `${f1(r.mins / 60)} h` : `${f0(r.mins)} min` },
    { key: "reason", label: "Why", fmt: r => esc(reasons[r.reason] || r.reason) }], { sort: "since", dir: -1, limit: 12 });
}

function aboutView() {
  view().innerHTML = `<div class="card"><h2>How the score works</h2>
    <p class="lead">Every 2 minutes each Mac in use sends a short report. Each report starts on 100 and loses points for what got in the way, so a low score always says why.</p>
    <table><thead><tr><th>Cause</th><th class="num">Up to</th><th>Counted from</th><th>What it usually means</th></tr></thead><tbody>
    ${[["mem", 40, "minutes at critical memory pressure, data swapped back in from disk"], ["cpu", 20, "processor above 85% (the busiest 5% of the time)"], ["heat", 10, "minutes the Mac throttled itself hot"],
       ["wifi", 20, "Wi-Fi signal weaker than -70 dBm"], ["lan", 25, "time and loss between the Mac and its router"], ["net", 35, "latency beyond the router over 80 ms, packet loss, under 2 Mbps"], ["dns", 15, "failed or slow name lookups"]]
      .map(([k, n, from]) => `<tr><td>${causeTag(k)}</td><td class="num">${n}</td><td>${from}</td><td>${CAUSES[k].what}</td></tr>`).join("")}
    </tbody></table>
    <p class="lead" style="margin-top:14px">Nothing is sent while a Mac is locked, asleep, has its display off or someone else is logged in; the next report says where it was. No file names, web addresses, window titles, messages or keystrokes are ever sent.</p></div>`;
}

// ---------------- routing ----------------
async function route() {
  const h = location.hash.slice(1) || "overview";
  document.querySelectorAll("#tabs a").forEach(a => a.classList.toggle("on", a.getAttribute("href") === "#" + h.split("/")[0] || (h.startsWith("mac/") && a.getAttribute("href") === "#macs")));
  view().innerHTML = `<p class="loading">Loading…</p>`;
  try {
    if (h === "overview") await overview();
    else if (h === "heat") await heatView();
    else if (h === "network") await networkView();
    else if (h === "apps") await appsView();
    else if (h === "macs") await macsView();
    else if (h === "about") aboutView();
    else if (h.startsWith("mac/")) await macView(h.slice(4));
    else await overview();
  } catch (e) {
    view().innerHTML = `<p class="error">Could not load this page: ${esc(e.message)}</p>`;
  }
}

function setWho(name) {
  $("#who").innerHTML = `<span class="full">${esc(name)}</span><span class="short" aria-hidden="true">${esc(name.slice(0, 1).toUpperCase())}</span>`;
  $("#who").title = name;
}

function alertBar(msg) {
  let b = document.getElementById("bar");
  if (!b) { b = document.createElement("div"); b.id = "bar"; b.className = "alertbar"; document.body.prepend(b); }
  b.textContent = msg; b.hidden = false;
  clearTimeout(alertBar.t); alertBar.t = setTimeout(() => { b.hidden = true; }, 6000);
}

async function start() {
  try { config = await (await fetch("config.json", { cache: "no-store" })).json(); }
  catch { view().innerHTML = `<p class="error">The console is not set up yet: config.json is missing. Run metrics/setup-aws.sh.</p>`; return; }
  try { state.days = +(localStorage.getItem("days") || 7); state.by = localStorage.getItem("by") || "office"; } catch { }
  $("#days").value = state.days; $("#by").value = state.by;
  $("#days").onchange = e => { state.days = +e.target.value; try { localStorage.setItem("days", state.days); } catch { } route(); };
  $("#by").onchange = e => { state.by = e.target.value; try { localStorage.setItem("by", state.by); } catch { } route(); };
  $("#search").onchange = e => {
    const v = e.target.value.trim(), m = v.match(/([A-Z0-9]{6,20})\s*$/);
    if (m) { location.hash = `#mac/${m[1]}`; e.target.value = ""; } else if (v) { macsView(v); }
  };
  $("#passkey").onclick = e => { e.preventDefault(); e.target.closest("details").open = false;
    addPasskey().then(() => alertBar("Passkey added. Next time, sign in with it."), err => err.name === "NotAllowedError" || alertBar(err.message)); };
  $("#signout").onclick = async e => { e.preventDefault(); e.target.closest("details").open = false; await auth("logout", {}).catch(() => { }); me = null; signInPage(); };
  addEventListener("hashchange", () => { if (config.local || (me && !document.body.classList.contains("signed-out"))) route(); });
  if (config.local) { setWho("Local preview"); return route(); }
  try { if (await ensureSignedIn()) signedIn(); } catch (e) { signInPage(e.message); }
}
start();
