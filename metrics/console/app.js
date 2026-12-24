"use strict";
// System Sentinel fleet console. No framework: sign-in (passkeys, emailed codes, invite links), six views and a Mac page.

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
// A view whose answer arrives after the person has moved on must not draw over the new page; a request
// refused for an ended session must not draw an error over the sign-in form. Both are dropped quietly.
class Stale extends Error { constructor() { super("This page was left before it loaded."); this.name = "Stale"; } }
class SignedOut extends Error { constructor() { super("Your session ended. Sign in again."); this.name = "SignedOut"; } }
const quietErr = e => e && (e.name === "Stale" || e.name === "SignedOut");
// A fallback for an optional answer that still lets "left the page" and "signed out" through.
const orElse = (p, fallback) => p.catch(e => { if (quietErr(e)) throw e; return fallback; });
const sleep = ms => new Promise(ok => setTimeout(ok, ms));
let routeSeq = 0;
const f0 = v => (v == null || isNaN(v) ? "–" : Math.round(v).toLocaleString());
const f1 = v => (v == null || isNaN(v) ? "–" : (Math.round(v * 10) / 10).toLocaleString());
const css = n => getComputedStyle(document.documentElement).getPropertyValue(n).trim();
// Judged on the number shown: an 84.6 shows as 85 and must be green like any other 85.
const scoreClass = s => (s == null ? "" : Math.round(s) >= 85 ? "good" : Math.round(s) >= 70 ? "warn" : "bad");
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
const FOLDER_NAMES = { unusedapps: "Unused apps", photofolders: "Photo folders", nodemodules: "node_modules folders", downloads: "Downloads", movies: "Movies", installers: "Installers", documents: "Documents", pictures: "Pictures", mail: "Mail", caches: "Caches", desktop: "Desktop", trash: "Bin", deriveddata: "Xcode build files", homebrew: "Homebrew", npm: "npm cache", music: "Music", library: "Library", developer: "Developer", xcode: "Xcode", simulators: "Simulators", docker: "Docker", backups: "iPhone backups", cloud: "iCloud Drive", onedrive: "OneDrive" };
const folder = k => FOLDER_NAMES[k] || (k.charAt(0).toUpperCase() + k.slice(1));

async function auth(path, body) {
  let r;
  try { r = await fetch(`/auth/${path}`, body === undefined ? { credentials: "same-origin" } : { method: "POST", credentials: "same-origin", headers: { "content-type": "application/json" }, body: JSON.stringify(body) }); }
  catch { throw new Error("Could not reach the server. Check the network connection and try again."); }
  const j = await r.json().catch(() => null);
  if (!r.ok) throw new Error((r.status < 500 && j && j.error) || httpMessage(r.status));
  if (!j) throw new Error(httpMessage(0));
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
    <div class="pulse signin-mark" aria-hidden="true"><span></span><span></span><span></span><i></i></div>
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
// Answers are kept in this browser (IndexedDB) for 12 hours. A page draws at once from the kept
// answer while a fresh one is fetched; if the fresh one differs, the page redraws quietly.
// They hold names and serials, so they go when the session ends or the person signs out.
const SAVED_MS = 12 * 3600 * 1000;
const idb = (() => {
  let db;
  const open = () => db || (db = new Promise((ok, no) => { try { const r = indexedDB.open("sentinel-console", 1); r.onupgradeneeded = () => r.result.createObjectStore("api"); r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); } catch (e) { no(e); } }));
  const tx = (mode, fn) => open().then(d => new Promise((ok, no) => { const t = d.transaction("api", mode); const r = fn(t.objectStore("api")); t.oncomplete = () => ok(r && r.result); t.onerror = () => no(t.error); }));
  return {
    get: k => tx("readonly", st => st.get(k)).catch(() => null),
    set: (k, v) => tx("readwrite", st => st.put(v, k)).catch(() => null),
    clear: () => tx("readwrite", st => st.clear()).catch(() => null),
    // Answers past their 12 hours are never read again: remove them rather than keep them on disk.
    prune: () => tx("readwrite", st => { const c = st.openCursor(); c.onsuccess = () => { const cur = c.result; if (!cur) return; if (!(Date.now() - (cur.value?.at || 0) < SAVED_MS)) cur.delete(); cur.continue(); }; }).catch(() => null),
  };
})();
const sameData = (a, b) => { const { meta: _a, ...x } = a || {}; const { meta: _b, ...y } = b || {}; return JSON.stringify(x) === JSON.stringify(y); };
let redrawT;
function quietRedraw() {
  clearTimeout(redrawT);
  redrawT = setTimeout(() => { if (document.querySelector(".report-veil")) return; const y = scrollY; route(true).then(() => scrollTo(0, y)); }, 250);
}
// What to tell the person for an HTTP status the server gave no words for.
function httpMessage(status) {
  if (status === 401) return "Your session ended. Sign in again.";
  if (status === 403) return "The server refused this request (403). Sign out and in again; if it keeps happening, ask IT whether this network may reach the console.";
  if (status === 404) return "The server does not know this page (404). Reload the console.";
  if (status === 429) return "Too many requests at once. Wait a minute and try again.";
  if (status >= 500) return `The server had a problem (HTTP ${status}). Try again in a minute.`;
  return status ? `Unexpected answer from the server (HTTP ${status}).` : "The server sent an answer the console could not read. Reload the page.";
}
// One GET: a dropped connection, 429 and 5xx are tried again twice (a GET changes nothing), then
// the answer is read as JSON (j is null when the body is not JSON, such as an error page).
async function getJSON(url) {
  for (let attempt = 0; ; attempt++) {
    let r;
    try { r = await fetch(url, { credentials: "same-origin", headers: { accept: "application/json" } }); }
    catch {
      if (attempt < 2) { await sleep(1000 * (attempt + 1)); continue; }
      throw new Error("Could not reach the server. Check the network connection and try again.");
    }
    if ((r.status === 429 || r.status === 500 || r.status === 502 || r.status === 503 || r.status === 504) && attempt < 2) {
      const wait = Math.min(10, +r.headers.get("retry-after") || 0) * 1000;
      await sleep(wait || 1500 * (attempt + 1)); continue;
    }
    const j = await r.json().catch(() => null);
    return { r, j };
  }
}
// The session ended: forget the kept answers and show the sign-in page once.
function sessionEnded() {
  state.cache.clear(); idb.clear();
  if (!document.body.classList.contains("signed-out")) signInPage("Your session ended. Sign in again.");
  throw new SignedOut();
}
// A good JSON answer, or an error worded for the person. 4xx words come from the API; a 5xx shows
// only the API's reference number, never the server's own text.
function answer(r, j) {
  if (r.status === 401 && !config.local) sessionEnded();
  if (!r.ok) {
    if (r.status < 500) throw new Error((j && typeof j.error === "string" && j.error) || httpMessage(r.status));
    // The API's own 500s end "(ref <request id>)": pass the reference on for support, nothing else.
    const ref = j && typeof j.error === "string" && (j.error.match(/\(ref ([\w-]{1,64})\)$/) || [])[1];
    throw new Error(httpMessage(r.status) + (ref ? ` Reference for support: ${ref}.` : ""));
  }
  if (!j || typeof j !== "object") throw new Error(httpMessage(0));
  return j;
}
// The API answers 202 while a page's queries are still running (ask again), and sends a big answer
// (a large fleet's one row per Mac) as {url}: a file of its own on this site to fetch.
async function apiGet(url) {
  for (let i = 0; ; i++) {
    const { r, j } = await getJSON(url);
    if (r.status === 202) {
      if (i < 150) { await sleep(i < 10 ? 1000 : 2000); continue; }
      throw new Error("This page is still being worked out after 5 minutes. Try again shortly.");
    }
    if (r.ok && j && typeof j.url === "string") {
      if (!/^\/r\/[A-Za-z0-9._\/-]+$/.test(j.url) || j.url.includes("..")) throw new Error(httpMessage(0));
      const big = await getJSON(j.url);
      if (!big.r.ok) throw new Error(httpMessage(big.r.status));
      if (!big.j) throw new Error(httpMessage(0));
      return { r, j: { ...big.j, meta: j.meta } };
    }
    return { r, j };
  }
}
// Answers kept in memory: shared while in flight (two views asking at once make one request), for
// 10 minutes after (then the kept copy draws and a fresh one is fetched), at most 80 of them.
const CACHE_MS = 10 * 60 * 1000, CACHE_MAX = 80;
function cacheGet(key) {
  const e = state.cache.get(key);
  if (!e) return null;
  state.cache.delete(key);
  if (!e.p || Date.now() - e.at > CACHE_MS) return null;
  state.cache.set(key, e);   // most recently used last
  return e.p;
}
function cacheSet(key, p) {
  state.cache.set(key, { p, at: Date.now() });
  while (state.cache.size > CACHE_MAX) state.cache.delete(state.cache.keys().next().value);
}
// A view's answer: refused as Stale if the person moved to another page while it was on its way.
async function api(path, params = {}) {
  const seq = routeSeq;
  const j = await apiShared(path, params);
  if (seq !== routeSeq) throw new Stale();
  return j;
}
function apiShared(path, params) {
  const q = new URLSearchParams({ days: state.days, by: state.by, ...params });
  const key = `${path}?${q}`;
  const hit = cacheGet(key);
  if (hit) return hit;
  const net = (async () => {
    const { r, j } = await apiGet(`/api/${key}`);
    const a = answer(r, j);
    idb.set(key, { at: Date.now(), j: a });
    return a;
  })();
  const p = (async () => {
    // A PDF export waits for the server: it must not print a saved answer that is hours old.
    const kept = path === "urgent" || state.fresh ? null : await idb.get(key);
    if (kept && Date.now() - kept.at < SAVED_MS) {
      const hash = location.hash;
      net.then(j => {
        cacheSet(key, Promise.resolve(j));
        if (!sameData(j, kept.j) && location.hash === hash) quietRedraw();
      }).catch(() => { });
      state.meta = kept.j.meta;
      return kept.j;
    }
    const j = await net;
    state.meta = j.meta;
    return j;
  })();
  cacheSet(key, p);
  p.catch(() => { if (state.cache.get(key)?.p === p) state.cache.delete(key); });
  return p;
}
// After the first page, fetch the other pages' answers one by one while the browser is idle,
// so moving between tabs is instant.
let warmed = false;
function warmUp() {
  if (warmed) return; warmed = true;
  const list = [["fleet"], ["security"], ["network"], ["apps"], ["heat"], ["dims"], ["power", { range: 30 }], ["hardware", { months: 12 }]];
  const next = () => { const it = list.shift(); if (!it) return; api(...it).catch(() => { }).finally(() => setTimeout(() => (window.requestIdleCallback ? requestIdleCallback(next, { timeout: 2000 }) : next()), 300)); };
  setTimeout(next, 1500);
}

// One row per Mac for this period, with the previous period alongside.
async function fleet() {
  const j = await api("fleet");
  if (state.fleetSrc === j && state.fleet) return state.fleet;   // same answer: reuse the Macs already built
  const now = new Map(), before = new Map();
  for (const r of j.macs) (r.period === "now" ? now : before).set(r.serial, r);
  const macs = [...now.values()].map(r => {
    const m = { ...r };
    for (const k of Object.keys(m)) if (!["serial", "period", "person", "department", "office", "model", "chip", "macos", "app", "last_seen", "fda"].includes(k)) m[k] = num(m[k]);
    const b = before.get(r.serial);
    m.before = b ? num(b.score) : null;
    m.delta = m.before == null ? null : m.score - m.before;
    m.cause = topCause(m);
    m.beforeParts = b ? Object.fromEntries(CK.map(k => [k, num(b["p_" + k])])) : null;
    return withRes(m);
  });
  attachExtras(macs, j);
  const dl = $("#people");
  dl.innerHTML = macs.map(m => `<option value="${esc(m.person)} · ${esc(m.serial)}">`).join("");
  state.fleet = macs; state.fleetSrc = j;
  return macs;
}

// ---------------- charts ----------------
const tip = document.createElement("div");
tip.className = "tip"; tip.hidden = true; document.body.appendChild(tip);
function showTip(e, html) { tip.innerHTML = html; tip.hidden = false; const x = Math.min(e.clientX + 14, innerWidth - tip.offsetWidth - 8); tip.style.left = x + "px"; tip.style.top = (e.clientY + 14) + "px"; }
function hideTip() { tip.hidden = true; }
document.addEventListener("click", hideTip);   // tap elsewhere closes the details on a phone

// The x axis spans the whole period picked, not just the hours that have data: 3 days shows three
// days, nights and weekends as gaps. Times are local wall-clock read as UTC, as the hour strings
// make them; real: true for real times (a Mac's own timeline). Daily points sit at noon, so each
// day is a labelled band from midnight to midnight. days: the period, if not the page's own.
function periodAxis(hourly, days = state.days, real = false) {
  const H = 3600000, D = 86400000;
  const local = Date.parse(new Date().toLocaleString("sv-SE", { timeZone: tz() }).replace(" ", "T") + "Z");
  // Real times are shifted to the local clock for the day bands and back at the end.
  const off = real ? Math.round((local - Date.now()) / 60000) * 60000 : 0, now = local;
  let from, to;
  if (hourly || days > 31) { to = Math.ceil(now / H) * H; from = to - days * D; }
  else { const today = Math.floor(now / D) * D; from = today - (days - 1) * D; to = today + D; }
  if (days < 2 || days > 31) return { from: from - off, to: to - off, compact: false };
  // One labelled band a day, midnight to midnight; a sliver of a day at the start is not labelled.
  let ticks = [];
  for (let d = Math.floor(from / D) * D; d < to; d += D) {
    const a = Math.max(d, from), b = Math.min(d + D, to);
    if (b - a < D / 3) continue;
    ticks.push([(a + b) / 2 - off, new Date(d).toLocaleDateString(undefined, days > 7 ? { timeZone: "UTC", day: "numeric", month: "short" } : { timeZone: "UTC", weekday: "short", day: "numeric" }), d > from ? d - off : null]);
  }
  if (ticks.length > 8) { const n = Math.ceil(ticks.length / 8); ticks = ticks.filter((_, i) => i % n === 0); }
  return { from: from - off, to: to - off, compact: false, ticks };
}

// series: [{name, color, points: [[Date, value]], unit}], opts: {height, max, min, fmt, from, to, ticks}
function lineChart(el, series, opts = {}) {
  // The server's window is rolling (now minus N days), so it can start part-way into an extra day.
  if (opts.from != null) series = series.map(s => ({ ...s, points: s.points.filter(p => +p[0] >= opts.from && +p[0] <= opts.to) }));
  const W = el.clientWidth || 600, H = opts.height || 180, L = 44, R = 10, T = 10, B = 24;
  const pts = series.flatMap(s => s.points).filter(p => p[1] != null && !isNaN(p[1]));
  if (!pts.length) { el.innerHTML = `<p class="empty">No data for this period.</p>`; return; }
  // opts.from / opts.to: the period picked, so the axis shows all of it even where there is no data.
  const t0 = opts.from ?? Math.min(...pts.map(p => +p[0])), t1 = opts.to ?? (Math.max(...pts.map(p => +p[0])) || t0 + 1);
  let lo = opts.min ?? Math.min(0, ...pts.map(p => p[1])), hi = opts.max ?? Math.max(...pts.map(p => p[1]));
  if (hi <= lo) hi = lo + 1;
  hi = opts.max ?? hi * 1.08;
  const y = v => T + (H - T - B) * (1 - (v - lo) / (hi - lo));
  const fmt = opts.fmt || f1;
  // Heat-map hours are already local time strings, read as UTC: show them in UTC so they stay put.
  const zone = opts.utc ? "UTC" : tz();
  const gap = opts.gap || 3 * 3600000;
  const times = [...new Set(series.flatMap(s => s.points.filter(p => p[1] != null && !isNaN(p[1])).map(p => +p[0])))].sort((a, b) => a - b);
  // Nights and weekends with no data are left out of the x axis rather than drawn as empty space:
  // the hours in use sit side by side, with a faint line where each day starts.
  const compact = opts.compact ?? times.some((t, i) => i && t - times[i - 1] >= gap);
  const idx = new Map(times.map((t, i) => [t, i]));
  const x = compact ? t => L + (W - L - R) * ((idx.get(+t) ?? 0) / Math.max(1, times.length - 1))
                    : t => L + (W - L - R) * ((+t - t0) / Math.max(1, t1 - t0));
  const dayOf = t => new Date(t).toLocaleDateString("en-CA", { timeZone: zone });
  let svg = `<svg viewBox="0 0 ${W} ${H}" height="${H}">`;
  for (let i = 0; i <= 4; i++) { const v = lo + (hi - lo) * i / 4; svg += `<line class="gridline" x1="${L}" x2="${W - R}" y1="${y(v)}" y2="${y(v)}"/><text class="axis" x="${L - 6}" y="${y(v) + 4}" text-anchor="end">${fmt(v)}</text>`; }
  const span = t1 - t0, ticks = Math.max(1, Math.min(6, Math.floor((W - L - R) / 64)));  // small charts get fewer dates, so they never overlap
  if (compact) {
    const starts = times.filter((t, i) => !i || dayOf(t) !== dayOf(times[i - 1]) || t - times[i - 1] >= gap);
    const every = Math.ceil(starts.length / 8);
    let lastX = -1e9;
    starts.forEach((t, i) => {
      if (i) svg += `<line class="daysep" x1="${x(t)}" x2="${x(t)}" y1="${T}" y2="${H - B}"/>`;
      if (i % every === 0 && x(t) - lastX >= 46 && x(t) <= W - R - 30) {
        lastX = x(t);
        const label = span > 1.5 * 86400000 ? new Date(t).toLocaleDateString(undefined, { timeZone: zone, weekday: "short", day: "numeric" }) : new Date(t).toLocaleTimeString(undefined, { timeZone: zone, hour: "2-digit", minute: "2-digit" });
        svg += `<text class="axis" x="${x(t) + 3}" y="${H - 6}" text-anchor="start">${label}</text>`;
      }
    });
  } else if (opts.ticks) {
    // [middle, label, where the band starts]: a faint line where each day starts.
    opts.ticks.forEach(([t, label, start], i) => {
      const sep = start !== undefined ? start : i ? t - (opts.ticks[1][0] - opts.ticks[0][0]) / 2 : null;
      if (sep != null) svg += `<line class="daysep" x1="${x(sep)}" x2="${x(sep)}" y1="${T}" y2="${H - B}"/>`;
      if (label) svg += `<text class="axis" x="${x(t)}" y="${H - 6}" text-anchor="middle">${label}</text>`;
    });
  } else for (let i = 0; i <= ticks; i++) {
    const t = new Date(t0 + span * i / ticks);
    const label = span > 2.5 * 86400000 ? t.toLocaleDateString(undefined, { timeZone: zone, weekday: "short", day: "numeric" }) : t.toLocaleTimeString(undefined, { timeZone: zone, hour: "2-digit", minute: "2-digit" });
    svg += `<text class="axis" x="${x(t)}" y="${H - 6}" text-anchor="middle">${label}</text>`;
  }
  for (const s of series) {
    let d = "", prev = null;
    for (const [t, v] of s.points) {
      if (v == null || isNaN(v)) { prev = null; continue; }
      d += (prev && (compact || +t - prev < gap) ? "L" : "M") + x(t).toFixed(1) + "," + y(v).toFixed(1);
      prev = +t;
    }
    svg += `<path d="${d}" fill="none" stroke="${s.color}" stroke-width="2" stroke-linejoin="round"/>`;
  }
  svg += `<line class="cursor" x1="0" x2="0" y1="${T}" y2="${H - B}" stroke="${css("--muted")}" stroke-dasharray="3 3" visibility="hidden"/></svg>`;
  el.innerHTML = `<div class="chart">${svg}</div>` + (series.length > 1 ? `<div class="legend">${series.map(s => `<span class="cause"><i style="background:${s.color}"></i>${esc(s.name)}</span>`).join("")}</div>` : "");
  const sv = $("svg", el), cur = $(".cursor", el);
  sv.addEventListener("mousemove", e => {
    const r = sv.getBoundingClientRect(), px = (e.clientX - r.left) * W / r.width;
    let best = times[0];
    for (const tt of times) if (Math.abs(x(tt) - px) < Math.abs(x(best) - px)) best = tt;
    cur.setAttribute("x1", x(best)); cur.setAttribute("x2", x(best)); cur.setAttribute("visibility", "visible");
    const rows = series.map(s => { const p = s.points.find(p => +p[0] === best); return p && p[1] != null ? `<div><span class="cause"><i style="background:${s.color}"></i>${esc(s.name)}</span>: <b style="display:inline">${fmt(p[1])}${s.unit || ""}</b></div>` : ""; }).join("");
    showTip(e, `<b>${new Date(best).toLocaleString(undefined, { timeZone: zone, weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" })}</b>${rows}${opts.extra ? opts.extra(best) : ""}`);
  });
  sv.addEventListener("mouseleave", () => { cur.setAttribute("visibility", "hidden"); hideTip(); });
}

// ---------------- resource scores ----------------
// The overall score splits into resources. Each resource starts on 100 and reaches 0 when it alone
// loses "max" points in a report. Storage and battery come from the Mac's state, not from reports.
const RES = {
  net: { name: "Network", parts: ["wifi", "lan", "net", "dns"], max: 35, color: "--net", what: "Wi-Fi, the office network, the internet path and name lookups together." },
  mem: { name: "Memory", parts: ["mem"], max: 40, color: "--mem", what: "Memory pressure and data swapped back in from disk." },
  cpu: { name: "Processor", parts: ["cpu", "heat"], max: 30, color: "--cpu", what: "The processor flat out, or the Mac slowing itself down hot." },
};
const RK = Object.keys(RES);
const resScore = (parts, k) => { const lost = RES[k].parts.reduce((a, p) => a + (num(parts[p]) || 0), 0); return Math.max(0, 100 - 100 * lost / RES[k].max); };
const rowParts = r => Object.fromEntries(CK.map(k => [k, num(r["p_" + k]) || 0]));
const diskScore = (free, total, daysFull) => {
  if (free == null || !total) return null;
  const pct = free / total * 100;
  let s = Math.max(0, Math.min(100, (pct - 2) / 18 * 100));
  if (daysFull != null && daysFull < 30) s = Math.min(s, 50);
  return s;
};
function withRes(m) {
  const parts = rowParts(m);
  m.res = Object.fromEntries(RK.map(k => [k, resScore(parts, k)]));
  m.res.disk = diskScore(m.free_gb, m.total_gb, m.days_full);
  return m;
}
const avgOf = (xs, w) => { let a = 0, n = 0; xs.forEach((x, i) => { if (x != null && !isNaN(x)) { const ww = w ? w[i] : 1; a += x * ww; n += ww; } }); return n ? a / n : null; };

// ---------------- small pieces ----------------
const badge = (s, txt) => (s == null || isNaN(s) ? `<span class="badge">–</span>` : `<span class="badge ${scoreClass(s)}">${txt ?? f0(s)}</span>`);
const initials = n => String(n || "?").split(/[\s.@_-]+/).filter(Boolean).slice(0, 2).map(w => w[0].toUpperCase()).join("") || "?";
const avatar = (n, big) => `<span class="avatar${big ? " big" : ""}" aria-hidden="true">${esc(initials(n))}</span>`;
const periodText = () => (state.days === 1 ? "the last 24 hours" : `the last ${state.days} days`);
const gw = () => (state.by === "office" ? "office" : "department");
const GW = () => (state.by === "office" ? "Office" : "Department");
// Every page states its period and lets you change it where you are looking (same setting as the header).
const PERIODS = [[1, "24 hours"], [3, "3 days"], [7, "7 days"], [14, "14 days"], [30, "30 days"], [90, "90 days"]];
const periodSeg = () => `<div class="seg period" role="group" aria-label="Period">${PERIODS.map(([d, l]) => `<button data-days="${d}" class="${state.days === d ? "on" : ""}">${l}</button>`).join("")}</div>`;
function setDays(d) {
  state.days = d; try { localStorage.setItem("days", d); } catch { }
  $("#days").value = d; route();
}
document.addEventListener("click", e => { const b = e.target.closest("[data-days]"); if (b && !b.classList.contains("on")) { b.parentElement.querySelectorAll("button").forEach(x => x.classList.toggle("on", x === b)); setDays(+b.dataset.days); } });
// Menu groups: open on click (and on hover with a mouse); a click elsewhere or Escape closes them.
document.addEventListener("click", e => {
  const btn = e.target.closest("#tabs .tg-btn");
  document.querySelectorAll("#tabs .tg.open").forEach(g => { if (!btn || g !== btn.parentElement) { g.classList.remove("open"); g.querySelector(".tg-btn").setAttribute("aria-expanded", "false"); } });
  if (btn) { const g = btn.parentElement, o = g.classList.toggle("open"); btn.setAttribute("aria-expanded", String(o)); }
  // Picking a page closes its menu at once, even with the mouse still over it.
  const pick = e.target.closest("#tabs .tg-body a");
  if (pick) { const g = pick.closest(".tg"); g.classList.add("shut"); pick.blur(); g.addEventListener("mouseleave", () => g.classList.remove("shut"), { once: true }); }
});
document.addEventListener("keydown", e => { if (e.key === "Escape") document.querySelectorAll("#tabs .tg.open").forEach(g => g.classList.remove("open")); });
// Every page can be saved as a PDF of what it shows (report.js).
const pdfBtn = `<details class="pdf-menu"><summary class="report-btn">Export to PDF <span aria-hidden="true">▾</span></summary><div class="menu-body">
  <button data-pdf="page"><b>This page</b><span>What this page shows, in full</span></button>
  <button data-pdf="all"><b>All pages</b><span>An executive summary first, then every page</span></button></div></details>`;
const pageHead = (title, sub, right = periodSeg()) => `<div class="page-head"><div><h1>${title}</h1>${sub ? `<p>${sub}</p>` : ""}</div><div class="head-right">${right}${pdfBtn}</div></div>`;
const cardHead = (title, sub, right = "", tag = "h2") => `<div class="card-head"><div><${tag}>${title}</${tag}>${sub ? `<p>${sub}</p>` : ""}</div>${right}</div>`;
const count = n => `<span class="count ${n ? "on" : ""}">${n}</span>`;
const mb = v => (v == null ? "–" : v >= 1024 ? `${f1(v / 1024)} GB` : `${f0(v)} MB`);
function ring(score, size = 124) {
  const r = (size - 12) / 2, c = 2 * Math.PI * r, v = score == null ? 0 : Math.max(0, Math.min(100, score)), h = size / 2;
  return `<svg class="ring ${size < 100 ? "small" : ""} ${scoreClass(score)}" width="${size}" height="${size}" viewBox="0 0 ${size} ${size}" role="img" aria-label="Score ${f0(score)}">
    <circle class="track" cx="${h}" cy="${h}" r="${r}"/><circle class="val" cx="${h}" cy="${h}" r="${r}" stroke-dasharray="${(c * v / 100).toFixed(1)} ${c.toFixed(1)}" transform="rotate(-90 ${h} ${h})"/>
    <text x="${h}" y="${h}" text-anchor="middle" dominant-baseline="central">${f0(score)}</text></svg>`;
}
const meterRow = (name, s, txt) => `<span>${name}</span><div class="meter"><i class="${scoreClass(s) === "good" ? "" : scoreClass(s)}" style="width:${s == null ? 0 : Math.max(2, s).toFixed(1)}%"></i></div>${badge(s, txt)}`;
const deltaChip = (d, words) => (d == null ? `<span class="delta flat">No earlier period</span>` : Math.abs(d) < 0.5 ? `<span class="delta flat">Same as ${words}</span>`
  : `<span class="delta ${d > 0 ? "up" : "down"}">${d > 0 ? "▲" : "▼"} ${f1(Math.abs(d))} on ${words}</span>`);
const personRow = (m, val) => `<li><a class="person" href="#mac/${esc(m.serial)}">${avatar(m.person)}<span class="who"><b>${esc(m.person)}</b><span>${esc(m[state.by] || m.office)}</span></span><span class="val">${val}</span></a></li>`;

function causeBar(parts) {
  const sum = CK.reduce((a, k) => a + (parts[k] || 0), 0);
  if (sum < 0.05) return `<div class="stack"></div><p class="empty" style="margin-top:10px">No points lost.</p>`;
  const max = Math.max(...CK.map(k => parts[k] || 0));
  const bar = CK.filter(k => parts[k] > 0).map(k => `<span title="${CAUSES[k].name}: ${f1(parts[k])} points" style="width:${(parts[k] / sum * 100).toFixed(2)}%;background:var(--${k})"></span>`).join("");
  const rows = CK.filter(k => parts[k] >= 0.05).sort((a, b) => parts[b] - parts[a])
    .map(k => `${causeTag(k)}<div class="meter"><i style="width:${(parts[k] / max * 100).toFixed(1)}%;background:var(--${k})"></i></div><b>${f1(parts[k])}</b><span class="pct">${Math.round(parts[k] / sum * 100)}%</span>`).join("");
  return `<div class="stack">${bar}</div><div class="crows">${rows}</div>`;
}

// Sortable table: cols [{key, label, num, fmt(row)->html, sort(row)->value}]
function table(el, rows, cols, opts = {}) {
  let sortKey = opts.sort || cols[0].key, dir = opts.dir || 1;
  const draw = () => {
    const c = cols.find(c => c.key === sortKey);
    const val = r => (c.sort ? c.sort(r) : r[c.key]);
    const sorted = [...rows].sort((a, b) => { const x = val(a), y = val(b); if (x == null) return 1; if (y == null) return -1; return (x > y ? 1 : x < y ? -1 : 0) * dir; });
    const page = opts.limit || 25;
    // Numeric columns get a faint bar behind the value, scaled to the column's largest: tables read like charts.
    const barVal = (c, r) => { if (!c.num || c.nobar) return null; const v = c.sort ? c.sort(r) : r[c.key]; return typeof v === "number" && isFinite(v) && v > 0 ? v : null; };
    const maxes = cols.map(c => { const vs = sorted.map(r => barVal(c, r)).filter(v => v != null); return vs.length > 1 ? Math.max(...vs) : 0; });
    const shown = sorted.slice(0, Math.max(page, el._shown || 0));
    // A column holding sentences (a next step, an explanation) wraps instead of running off the card.
    const plain = h => String(h ?? "").replace(/<[^>]+>/g, "").replace(/&[a-z#0-9]+;/gi, " ").trim().length;
    const wraps = cols.map(c => c.wrap ?? shown.some(r => plain(c.fmt ? c.fmt(r) : esc(r[c.key])) > 48));
    el.innerHTML = `<label class="sortby">Sort by <select>${cols.map(c => `<option value="${c.key}" ${c.key === sortKey ? "selected" : ""}>${esc(c.label)}</option>`).join("")}</select></label><div class="scroll"><table class="${opts.keep ? "keep" : ""}"><thead><tr>${cols.map(c => `<th class="${c.num ? "num" : ""}" data-k="${c.key}">${c.label}${c.key === sortKey ? (dir > 0 ? " ▲" : " ▼") : ""}</th>`).join("")}</tr></thead><tbody>${shown.map((r, i) => `<tr class="${opts.click ? "click" : ""}" data-i="${i}">${cols.map((c, ci) => { const h = c.fmt ? c.fmt(r) : esc(r[c.key]); const v = barVal(c, r), mx = maxes[ci];
      const bar = mx && v != null && !/badge|fpill/.test(h);
      // A thin bar under the number (share of the column's largest), not a filled cell.
      return `<td class="${c.num ? "num" : ""}${wraps[ci] ? " wrap" : ""}" data-l="${esc(c.label)}">${h}${bar ? `<span class="dbar"><i style="width:${Math.max(2, Math.min(100, v / mx * 100)).toFixed(0)}%"></i></span>` : ""}</td>`; }).join("")}</tr>`).join("") || `<tr><td colspan="${cols.length}" class="empty">Nothing here for this period.</td></tr>`}</tbody></table></div><div class="more-bar">${sorted.length > shown.length ? `<button class="more-btn">Show ${Math.min(page, sorted.length - shown.length)} more (${sorted.length - shown.length} left)</button>` : ""}${shown.length > page ? `<button class="more-btn less-btn">Show fewer</button>` : ""}</div>`;
    const mb2 = el.querySelector(".more-btn:not(.less-btn)"); if (mb2) mb2.onclick = () => { el._shown = shown.length + page; draw(); };
    const lb2 = el.querySelector(".less-btn"); if (lb2) lb2.onclick = () => { el._shown = page; draw(); el.scrollIntoView({ block: "nearest", behavior: "smooth" }); };
    el.querySelector(".sortby select").onchange = e => { sortKey = e.target.value; dir = cols.find(c => c.key === sortKey).num ? -1 : 1; draw(); };
    el.querySelectorAll("th").forEach(th => th.onclick = () => { const k = th.dataset.k; if (k === sortKey) dir = -dir; else { sortKey = k; dir = cols.find(c => c.key === k).num ? -1 : 1; } draw(); });
    if (opts.click) el.querySelectorAll("tbody tr[data-i]").forEach(tr => tr.onclick = () => opts.click(shown[+tr.dataset.i]));
  };
  el._shown = 0;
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
const hourLabel = h => { const [d, hh] = String(h).split(" "); const dt = new Date(d + "T12:00:00Z"); return `${dt.toLocaleDateString(undefined, { timeZone: "UTC", weekday: "short", day: "numeric", month: "short" })} ${/^\d\d$/.test(hh) ? hh : "??"}:00`; };
const incidentRow = i => `<div class="incident ${i.worst >= 65 ? "warn" : ""}"><div class="why"><b>${esc(i.grp)}</b> <span class="when">· ${hourLabel(i.from)}${i.hours > 1 ? ` to ${hourLabel(i.to).split(" ").pop()}` : ""} · ${i.hours} h · up to ${i.macs} Macs</span>
  <p>Mostly ${causeTag(i.cause)}${i.cause === "net" || i.cause === "lan" ? `: internet ${f0(i.lat)} ms, ${f1(i.loss)}% loss at worst` : ""}. ${CAUSES[i.cause].what}</p></div>${badge(i.worst)}</div>`;

// ---------------- views ----------------
const view = () => $("#view");
const fleetScore = macs => { const w = macs.reduce((a, m) => a + (m.reports || 0), 0); return w ? macs.reduce((a, m) => a + m.score * (m.reports || 0), 0) / w : null; };
const fleetParts = macs => { const w = macs.reduce((a, m) => a + (m.reports || 0), 0) || 1; return Object.fromEntries(CK.map(k => [k, macs.reduce((a, m) => a + (m["p_" + k] || 0) * (m.reports || 0), 0) / w])); };
const fleetRes = macs => { const w = macs.map(m => m.reports || 0); return { ...Object.fromEntries(RK.map(k => [k, avgOf(macs.map(m => m.res[k]), w)])), disk: avgOf(macs.map(m => m.res.disk)) }; };

async function overview() {
  const [{ macs, ctx }, heat] = await Promise.all([careData(), api("heat").then(j => j.heat)]);
  const score = fleetScore(macs);
  const prevMacs = macs.filter(m => m.before != null);
  const prev = prevMacs.length ? prevMacs.reduce((a, m) => a + m.before, 0) / prevMacs.length : null;
  const nowCount = macs.filter(m => Date.now() - new Date(m.last_seen) < 15 * 60000).length;
  const slow = macs.filter(m => m.score < 70);
  const parts = fleetParts(macs);
  const res = fleetRes(macs);
  const inc = incidents(heat);
  const top = CK.reduce((a, k) => (parts[k] > parts[a] ? k : a), CK[0]);
  const desk = [
    { l: "To call", ms: macs.filter(m => needsCall(m, m.fs)), s: "Struggling, or a problem a call can fix", h: ["#calls", "Open the call list"], val: m => m.fs.filter(x => x.how === "call").slice(0, 2).map(sevPill).join(" ") || badge(m.score) },
    { l: "Fix remotely", ms: macs.filter(m => m.fs.some(x => x.how === "remote")), s: "Updates and settings to push through MDM", h: ["#calls", "Open the call list"], val: m => m.fs.filter(x => x.how === "remote").slice(0, 2).map(sevPill).join(" ") },
    { l: "Needs new hardware", ms: hardwarePlan(macs).all, s: "Replace, a Mac with more memory, or a battery", h: ["#refresh", "Open inventory and ordering"], val: m => m.fs.filter(x => x.how === "plan").slice(0, 2).map(sevPill).join(" ") },
    { l: "Got worse", ms: macs.filter(m => m.delta <= -8), s: "Down 8+ points on the period before", h: ["#macs", "Open People"], val: m => `<span class="delta down">▼ ${f0(-m.delta)}</span>` },
  ];
  const lists = [
    { title: "Needs more memory", why: "8 or 16 GB Macs losing the most to memory pressure.",
      rows: macs.filter(m => m.p_mem >= 6 && m.memgb <= 16).sort((a, b) => b.p_mem - a.p_mem), val: m => `${f0(m.memgb)} GB ${badge(m.res.mem)}` },
    { title: "Got worse", why: "Score dropped 8 or more points since the period before.",
      rows: macs.filter(m => m.delta <= -8).sort((a, b) => a.delta - b.delta), val: m => `<span class="delta down">▼ ${f0(-m.delta)}</span>` },
    { title: "Disk nearly full", why: "Under 10% free, or full within 30 days.",
      rows: macs.filter(m => (m.free_gb / m.total_gb < 0.1) || (m.days_full != null && m.days_full < 30)).sort((a, b) => a.free_gb - b.free_gb), val: m => `${f0(m.free_gb)} GB free` },
    { title: "Apps crashing", why: "Which app crashed most on each Mac. Out-of-memory closures are counted under memory, not here.",
      rows: macs.filter(m => appCrashes(m).n > 0).sort((a, b) => appCrashes(b).n - appCrashes(a).n),
      val: m => { const c = appCrashes(m); return `<span class="crashv"><b>${esc(c.top.replace(/^Google |^Microsoft /, ""))}</b> ${f0(c.topN)}×</span>`; } },
    { title: "Battery worn", why: "Battery health under 80%.",
      rows: macs.filter(m => m.battery != null && m.battery < 80).sort((a, b) => a.battery - b.battery), val: m => `${f0(m.battery)}% health` },
    { title: "Over-specified Macs", why: "32 GB or more, rarely using half of it: could go to someone short of memory.",
      rows: macs.filter(m => m.memgb >= 32 && m.mem_used < 45).sort((a, b) => b.memgb - a.memgb), val: m => `${f0(m.memgb)} GB · ${f0(m.mem_used)}% used` },
  ];
  view().innerHTML = pageHead("Overview", `${macs.length} Macs over ${periodText()}. Times in ${esc(tz())}.`) + `
    <div class="grid g4">
      <div class="card hero">${ring(score)}<div class="body">
        <div class="head"><span class="l">Fleet experience</span>${deltaChip(prev == null ? null : score - prev, state.days === 1 ? "the day before" : `the ${state.days} days before`)}</div>
        <div class="meters">${RK.map(k => meterRow(RES[k].name, res[k])).join("")}${meterRow("Storage", res.disk)}</div></div></div>
      <div class="card kpi pick tone-bad" ${drill("Struggling Macs", slow, m => `${causeTag(m.cause)} ${badge(m.score)}`, "Average score under 70 this period, with the main cause.", ["#issues", "Open Issues"])}><div class="l">Struggling Macs</div><div class="v ${slow.length ? "bad" : "good"}">${slow.length}</div><div class="s">Score under 70. <u>Show who</u></div></div>
      <div class="card kpi pick" ${drill("In use now", macs.filter(m => Date.now() - new Date(m.last_seen) < 15 * 60000), m => `last seen ${esc(ago(m.last_seen))}`, "Macs that reported in the last 15 minutes.", ["#urgent", "Open Urgent Attention"])}><div class="l">In use now</div><div class="v">${nowCount}</div><div class="s">Reported in the last 15 minutes. <u>Show who</u></div></div>
    </div>
    ${insightTiles(macs, parts, ctx)}
    <div class="grid g4 desk">${desk.map(d => `<div class="card kpi pick" ${drill(d.l, d.ms, d.val, d.s, d.h)}><div class="l">${d.l}</div><div class="v">${d.ms.length}</div><div class="s">${d.s}. <u>Show who</u></div></div>`).join("")}</div>
    <div class="grid g2">
      <div class="card">${cardHead("Where the points go", "Each Mac starts every 2 minutes on 100. Average points lost, by cause.")}${causeBar(parts)}
        <div class="callout">${parts[top] > 0.5 ? `<b>${CAUSES[top].name}</b> costs the most. ${CAUSES[top].what}` : "Nothing is costing much right now."}</div></div>
      <div class="card">${cardHead(`Experience by ${gw()}`, `Is one ${gw()} worse than the others, and when? Hourly average score while most of its Macs are in use; nights and weekends are left out, and a faint line marks each new day. ${matchMedia("(hover: hover)").matches ? "Hover" : "Tap"} for the main cause.`)}<div id="trend"></div></div>
    </div>
    <div class="card">${cardHead(`Incidents ${count(inc.length)}`, `Hours when a whole ${gw()} was slow.`, `<a href="#heat">Open the heat map</a>`)}
      ${inc.length ? `<ul class="incs" data-n="6">${inc.map(r => `<li>${incidentRow(r)}</li>`).join("")}</ul>` : `<p class="empty">No ${gw()} had a slow hour in this period.</p>`}</div>
    <div class="grid g3 watch">${lists.map(l => `<div class="card">${cardHead(l.title, l.why, count(l.rows.length), "h3")}
      ${l.rows.length ? `<ul class="people" data-n="5">${l.rows.map(m => personRow(m, l.val(m))).join("")}</ul>` : `<p class="empty">None.</p>`}</div>`).join("")}</div>`;
  groupTrend($("#trend"), heat, "score");
}

function groupTrend(el, heat, key) {
  const palette = ["--cpu", "--net", "--mem", "--heat", "--wifi", "--lan", "--good", "--dns"].map(css);
  const byG = new Map(), rowAt = new Map();
  // Only hours when at least half a group's Macs were in use: an evening or weekend hour with a
  // Mac or two is one person, not the office, and showed as stray dashes. Gaps are nights and weekends.
  const most = new Map(); for (const r of heat) most.set(r.grp, Math.max(most.get(r.grp) || 0, num(r.macs) || 0));
  for (const r of heat) {
    if ((num(r.macs) || 0) < Math.max(2, 0.5 * most.get(r.grp))) continue;
    const t = new Date(r.h.replace(" ", "T") + ":00Z");
    if (!byG.has(r.grp)) byG.set(r.grp, []);
    byG.get(r.grp).push([t, num(r[key])]);
    rowAt.set(r.grp + "|" + +t, r);
  }
  const groups = [...byG.keys()].sort();
  lineChart(el, groups.map((g, i) => ({ name: g, color: palette[i % palette.length], unit: key === "lat" ? " ms" : "", points: byG.get(g).sort((a, b) => a[0] - b[0]) })),
    { ...periodAxis(true), utc: true, height: 220, min: key === "score" ? Math.max(0, Math.floor(Math.min(...heat.map(r => num(r[key]))) / 10) * 10 - 10) : 0, max: key === "score" ? 100 : undefined, fmt: f0, gap: 2 * 3600000,
      extra: t => groups.map(g => { const r = rowAt.get(g + "|" + t); const c = r && topCause(r); return c && num(r["p_" + c]) > 3 ? `<div>${esc(g)}: ${causeTag(c)}</div>` : ""; }).join("") });
}

// ---------------- issues: is it everyone, one office, or a few people? ----------------
const ISSUES = [
  { k: "net", name: "Network", color: "--net", test: m => m.res.net < 70, val: m => badge(m.res.net),
    fleet: "Most Macs are hit: look at what everyone shares, such as the Zscaler path or the internet breakout.",
    group: "Look at what that office shares: its Wi-Fi coverage, its router or its internet line.",
    people: "Each person's own setup: home Wi-Fi, a phone hotspot, or sitting far from an access point." },
  { k: "mem", name: "Memory", color: "--mem", test: m => m.res.mem < 70, val: m => `${f0(m.memgb)} GB ${badge(m.res.mem)}`,
    fleet: "A fleet-wide app (often a browser or a security agent) is using more memory than the Macs have.",
    group: "A team running heavy tools on Macs with too little memory. Check the Apps page for that team.",
    people: "Individual Macs too small for their work: upgrade, or swap with someone who has memory to spare." },
  { k: "cpu", name: "Processor", color: "--cpu", test: m => m.res.cpu < 70, val: m => badge(m.res.cpu),
    fleet: "Something every Mac runs is busy: a security scan, an indexer or a misbehaving update.",
    group: "A team's tools keep the processor flat out, or an office is hot. Check the Apps page.",
    people: "One app on each Mac: the Mac's page lists which." },
  { k: "disk", name: "Storage", color: "--lan", test: m => m.res.disk != null && m.res.disk < 50, val: m => `${f0(m.free_gb)} GB free`,
    fleet: "Disks filling everywhere: check sync clients, caches or a policy that keeps local copies.",
    group: "A team with large local files: shared storage or bigger disks for that team.",
    people: "Clean-up on each Mac: its page shows the biggest folders and what can go." },
  { k: "bat", name: "Battery", color: "--good", test: m => m.battery != null && m.battery < 80, val: m => `holds ${f0(m.battery)}% of its new charge`,
    fleet: "An ageing fleet: plan battery service or replacement.",
    group: "One batch of older Macs in that group: plan a refresh.",
    people: "Book a battery service for these Macs." },
];
async function issuesView() {
  const [macs, heat] = await Promise.all([fleet(), api("heat").then(j => j.heat)]);
  const groups = [...new Set(macs.map(m => m[state.by] || "Unassigned"))].sort();
  const totals = Object.fromEntries(groups.map(g => [g, macs.filter(m => (m[state.by] || "Unassigned") === g).length]));
  const out = ISSUES.map(is => {
    const hit = macs.filter(is.test);
    const per = Object.fromEntries(groups.map(g => [g, hit.filter(m => (m[state.by] || "Unassigned") === g).length]));
    const wide = groups.filter(g => per[g] >= 3 && per[g] / totals[g] >= 0.3);
    const fleetWide = macs.length >= 5 && hit.length / macs.length >= 0.3;
    const shared = hit.filter(m => wide.includes(m[state.by] || "Unassigned"));
    const alone = hit.filter(m => !wide.includes(m[state.by] || "Unassigned"));
    // Hours when a whole group was slow for this resource (network, memory, processor only).
    const hours = RES[is.k] ? heat.filter(r => num(r.macs) >= 3 && resScore(rowParts(r), is.k) < 70) : [];
    const verdict = fleetWide ? ["fleet", "Fleet-wide"] : wide.length ? ["group", `${GW()}-wide`] : hit.length ? ["people", "Individuals"] : hours.length ? ["group", "Slow hours"] : ["none", "All clear"];
    return { ...is, hit, per, wide, fleetWide, shared, alone, hours, verdict };
  });
  // One card per resource: the verdict, a bar of how many Macs, then the people (all of them, paged) and the offices.
  const card = o => `<div class="card issue-card accent" style="--c:var(${o.color})">
    <div class="top-line"><h3><span class="cause"><i style="background:var(${o.color})"></i>${o.name}</span></h3><span class="verdict ${o.verdict[0]}">${o.verdict[1]}</span></div>
    <div class="issue-n" ${o.hit.length ? drill(`${o.name}: weak`, o.hit, o.val, `Every Mac with a weak ${o.name.toLowerCase()} score, worst first.`) : ""}><span class="big">${o.hit.length}</span><span>of ${macs.length} Macs<br><b>${f0(o.hit.length / Math.max(1, macs.length) * 100)}%</b> of the fleet</span></div>
    <div class="meter fat"><i style="width:${(o.hit.length / Math.max(1, macs.length) * 100).toFixed(1)}%;background:var(${o.color})"></i></div>
    ${o.hours.length ? `<p class="muted">${o.hours.length} ${gw()}-hours when a whole ${gw()} was slow.</p>` : ""}
    ${o.hit.length ? `<div class="callout">${o.fleetWide ? o.fleet : o.wide.length ? o.group : o.people}</div>
      ${o.wide.length ? `<h4>Shared by ${state.by === "office" ? "an office" : "a department"} ${count(o.shared.length)}</h4><ul class="list">${o.wide.map(g => `<li class="pickrow" ${drill(`${o.name} in ${g}`, o.shared.filter(m => (m[state.by] || "Unassigned") === g), o.val, `${esc(g)}: Macs with a weak ${o.name.toLowerCase()} score.`)}><span><b>${esc(g)}</b></span><b>${o.per[g]} of ${totals[g]}</b></li>`).join("")}</ul>` : ""}
      ${o.alone.length ? `<h4>On their own ${count(o.alone.length)}</h4><ul class="people" data-n="5">${o.alone.sort((a, b) => a.score - b.score).map(m => personRow(m, o.val(m))).join("")}</ul>` : ""}` : `<p class="good" style="font-weight:650">No Mac is weak here.</p>`}</div>`;
  const share = (n, t, wide) => { const p = t ? n / t : 0; const s = !n ? 0 : wide ? 3 : p >= 0.15 ? 2 : 1; return `<span class="share s${s}">${n ? `${n} of ${t}` : "–"}</span>`; };
  view().innerHTML = pageHead("Issues", `Is a problem everyone's, one ${gw()}'s, or a few people's? ${periodText().replace(/^t/, "T")}.`) + `
    <div class="grid g3">${out.map(card).join("")}</div>
    <div class="card">${cardHead(`Who is affected, by ${gw()}`, `Macs with a weak score for each resource. Red: at least 3 Macs and 30% of the ${gw()}, so look for a shared cause.`)}
      <div class="scroll"><table class="keep matrix"><thead><tr><th>Resource</th>${groups.map(g => `<th class="num">${esc(g)}</th>`).join("")}<th class="num">Fleet</th></tr></thead><tbody>
      ${out.map(o => `<tr><td><span class="cause"><i style="background:var(${o.color})"></i>${o.name}</span></td>${groups.map(g => `<td class="cellv">${share(o.per[g], totals[g], o.wide.includes(g))}</td>`).join("")}<td class="cellv">${share(o.hit.length, macs.length, o.fleetWide)}</td></tr>`).join("")}
      </tbody></table></div>
      <p class="muted" style="margin-top:12px">Weak means a score under 70 for network, memory and processor, under 50 for storage, and battery health under 80%. Graphics is measured per app, not per Mac: see the Apps page.</p></div>`;
}

// ---------------- heat map ----------------
const HEAT_METRICS = {
  score: { label: "Experience", get: r => num(r.score), lo: 50, hi: 100, good: "high", fmt: f0 },
  rnet: { label: "Network score", get: r => resScore(rowParts(r), "net"), lo: 50, hi: 100, good: "high", fmt: f0 },
  rmem: { label: "Memory score", get: r => resScore(rowParts(r), "mem"), lo: 50, hi: 100, good: "high", fmt: f0 },
  rcpu: { label: "Processor score", get: r => resScore(rowParts(r), "cpu"), lo: 50, hi: 100, good: "high", fmt: f0 },
  lat: { label: "Latency (ms)", get: r => num(r.lat), lo: 30, hi: 300, good: "low", fmt: f0 },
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
let heatWho = "groups";
// Who to call: every Mac by the share of its time in use that was slow (across) and how far its
// average score is under 100 (up). Top right first. The lines sit at the worst quarter of the
// fleet, so there is always someone to start with, but never below 5% slow or a score of 92.
function whoToCall(el, macs) {
  const pts = macs.filter(m => m.reports >= 5 && m.score != null).map(m => ({ m,
    x: m.slow_pct || 0,
    y: Math.max(0, 100 - m.score), h: (m.awake_min || 0) / 60, k: topCause(m) }));
  if (!pts.length) { el.innerHTML = `<p class="empty">No Macs reporting in this period.</p>`; return { call: [], X0: 0, Y0: 0 }; }
  const W = el.clientWidth || 900, narrow = W < 600, H = narrow ? 320 : 400, L = 48, R = 16, T = 16, B = 40;
  const xmax = Math.max(10, ...pts.map(p => p.x)) * 1.08, ymax = Math.max(20, ...pts.map(p => p.y)) * 1.1;
  const x = v => L + (W - L - R) * v / xmax, y = v => T + (H - T - B) * (1 - v / ymax);
  const hmax = Math.max(...pts.map(p => p.h), 1), r = p => (narrow ? 4 : 5) + (narrow ? 8 : 13) * Math.sqrt(p.h / hmax);
  const q3 = a => { const v = [...a].sort((p, q) => p - q); return v[Math.floor(v.length * .75)] ?? 0; };
  const X0 = Math.max(5, q3(pts.map(p => p.x))), Y0 = Math.max(8, q3(pts.map(p => p.y)));
  const call = pts.filter(p => p.x >= X0 && p.y >= Y0).sort((a, b) => b.x * b.y - a.x * a.y);
  let svg = `<svg viewBox="0 0 ${W} ${H}" height="${H}">`;
  svg += `<rect x="${x(X0)}" y="${T}" width="${W - R - x(X0)}" height="${y(Y0) - T}" fill="var(--bad-bg)" opacity=".55"/>`;
  svg += `<text class="axis" x="${W - R - 6}" y="${T + 16}" text-anchor="end" font-weight="700">Call first</text>`;
  const xs = xmax > 60 ? 20 : xmax > 25 ? 10 : 5;
  for (let v = 0; v <= xmax; v += xs) svg += `<line class="gridline" x1="${x(v)}" x2="${x(v)}" y1="${T}" y2="${H - B}"/><text class="axis" x="${x(v)}" y="${H - B + 16}" text-anchor="middle">${v}%</text>`;
  for (let v = 0; v <= ymax; v += ymax > 60 ? 20 : 10) svg += `<line class="gridline" x1="${L}" x2="${W - R}" y1="${y(v)}" y2="${y(v)}"/><text class="axis" x="${L - 6}" y="${y(v) + 4}" text-anchor="end">${f0(100 - v)}</text>`;
  svg += `<line x1="${x(X0)}" x2="${x(X0)}" y1="${T}" y2="${H - B}" stroke="var(--muted)" stroke-dasharray="4 4"/><line x1="${L}" x2="${W - R}" y1="${y(Y0)}" y2="${y(Y0)}" stroke="var(--muted)" stroke-dasharray="4 4"/>`;
  svg += `<text class="axis" x="${(L + W - R) / 2}" y="${H - 4}" text-anchor="middle">Share of their time in use that was slow (score under 70) →</text>`;
  svg += `<text class="axis" transform="translate(12 ${(T + H - B) / 2}) rotate(-90)" text-anchor="middle">Average score, worse ↑</text>`;
  const order = [...pts].sort((a, b) => a.x * a.y - b.x * b.y);
  order.forEach((p, i) => { svg += `<circle data-i="${pts.indexOf(p)}" cx="${x(p.x).toFixed(1)}" cy="${y(p.y).toFixed(1)}" r="${r(p).toFixed(1)}" fill="var(--${p.k || "good"})" fill-opacity=".75" stroke="var(--panel)" stroke-width="1.5" style="cursor:pointer"/>`; });
  // Names for the worst few, nudged down when two would overlap.
  const placed = [];
  for (const p of call.slice(0, narrow ? 5 : 9)) {
    let ly = y(p.y) + r(p) + 14; const lx = x(p.x);
    while (placed.some(q => Math.abs(q.x - lx) < 120 && Math.abs(q.y - ly) < 15)) ly += 15;
    placed.push({ x: lx, y: ly });
    svg += `<text x="${lx}" y="${ly}" text-anchor="${lx > W - 90 ? "end" : "middle"}" font-size="13" font-weight="700" fill="var(--text)" paint-order="stroke" stroke="var(--panel)" stroke-width="3" style="pointer-events:none">${esc(p.m.person)}</text>`;
  }
  svg += "</svg>";
  el.innerHTML = `<div class="chart">${svg}</div><div class="legend">${CK.map(k => `<span class="cause"><i style="background:var(--${k})"></i>${CAUSES[k].name}</span>`).join("")}<span class="cause"><i style="background:var(--good)"></i>No main cause</span><span class="muted">Size: hours in use</span></div>`;
  el.querySelectorAll("circle").forEach(c => {
    const p = pts[+c.dataset.i];
    c.onmousemove = e => showTip(e, `<b>${esc(p.m.person)}</b>${esc(macName(p.m.model, p.m.chip))}, ${f0(p.m.memgb)} GB · ${esc(p.m[state.by] || "")}<br>Score <span class="${scoreClass(p.m.score)}" style="font-weight:700">${f0(p.m.score)}</span>, slow ${f0(p.x)}% of the time (${hrsOf(p.x / 100 * p.h * 60)} of ${hrsOf(p.h * 60)} in use)${p.k ? `<br>Main cause: ${causeTag(p.k)}` : ""}<br><span class="muted">Click for this Mac</span>`);
    c.onmouseleave = hideTip;
    c.onclick = () => { hideTip(); location.hash = `#mac/${p.m.serial}`; };
  });
  return { call, X0, Y0 };
}
const hrsOf = m => (m >= 90 ? `${f1(m / 60)} h` : `${f0(m)} min`);
async function heatView() {
  const people = heatWho === "people";
  const [heat, macs] = await Promise.all([api("heat", people ? { by: "person" } : {}).then(j => j.heat), people ? fleet() : null]);
  // People: one row each, labelled by name, worst first (the API's order is by slow time).
  const label = new Map(heat.map(r => [r.grp, r.person || r.grp]));
  const slowOf = new Map(heat.map(r => [r.grp, num(r.slow)]));
  const hours = [...new Set(heat.map(r => r.h))].sort();
  const daily = state.days > 7;
  const cols = daily ? [...new Set(hours.map(h => h.split(" ")[0]))] : hours;
  const key = r => (daily ? r.h.split(" ")[0] : r.h);
  const groups = people ? [...new Set(heat.map(r => r.grp))].sort((a, b) => slowOf.get(b) - slowOf.get(a) || label.get(a).localeCompare(label.get(b)))
    : [...new Set(heat.map(r => r.grp))].sort();
  const cells = new Map();
  for (const r of heat) { const k = r.grp + "|" + key(r); if (!cells.has(k)) cells.set(k, []); cells.get(k).push(r); }
  const avg = (rows, f) => { const v = rows.map(f).filter(x => x != null && !isNaN(x)); return v.length ? v.reduce((a, b) => a + b, 0) / v.length : null; };
  const m = HEAT_METRICS[heatMetric];
  const narrow = innerWidth < 700;
  const cw = Math.max(narrow ? 10 : 8, Math.min(26, Math.floor((view().clientWidth - (narrow ? 150 : 260)) / Math.max(cols.length, 1)) - 3));
  let html = `<div class="heat" style="grid-template-columns: auto repeat(${cols.length}, ${cw}px)"><div></div>`;
  let lastLab = -9; cols.forEach((c, i) => { const newDay = (i === 0 || c.slice(0, 10) !== cols[i - 1].slice(0, 10)) && i - lastLab >= 4 && (lastLab = i, true); const lab = daily ? (i % 7 === 0 ? c.slice(5) : "") : newDay ? hourLabel(c).replace(/ \d\d:00$/, "").replace(/ \w+$/, "") : ""; html += `<div class="hdr">${esc(lab)}</div>`; });
  for (const g of groups) {
    html += people ? `<div class="row"><a href="#mac/${esc(g)}">${esc(label.get(g))}</a></div>` : `<div class="row">${esc(g)}</div>`;
    for (const c of cols) {
      const rows = cells.get(g + "|" + c);
      const v = rows ? avg(rows, m.get) : null;
      const col = heatColor(v, m);
      html += `<div class="cell ${col ? "" : "none"}" ${col ? `style="background:${col}"` : ""} data-g="${esc(g)}" data-c="${esc(c)}"></div>`;
    }
  }
  html += "</div>";
  const btn = k => `<button data-m="${k}" class="${k === heatMetric ? "on" : ""}">${HEAT_METRICS[k].label.replace(/ \(.*/, "")}</button>`;
  const inc = people ? [] : incidents(heat);
  const who = `<div class="seg" style="margin-bottom:16px"><button data-w="groups" class="${people ? "" : "on"}">${state.by === "office" ? "Offices" : "Departments"}</button><button data-w="people" class="${people ? "on" : ""}">People</button></div>`;
  view().innerHTML = pageHead("Heat map", `${people ? `The ${groups.length} people slow the longest` : state.by === "office" ? "Offices" : "Departments"} by ${daily ? "day" : "hour"}, ${esc(tz())} time. ${matchMedia("(hover: hover)").matches ? "Hover" : "Tap"} a square for details. Grey: not in use.`) + who +
    (people ? `<div class="card">${cardHead("Who to call", "Every Mac: how much of its time in use was slow, against its average score. Start at the top right. Click a dot for that Mac.")}<div id="wtc"></div></div>
    <div class="card" id="callfirst"></div>` : "") + `
    <div class="card">${people ? cardHead("Hour by hour", "Worst first. Click a name for that Mac.") : ""}<div class="seg">${["score", "rnet", "rmem", "rcpu"].map(btn).join("")}<span class="gap"></span>${["lat", "loss", "down", "mem", "cpu"].map(btn).join("")}</div>
    <div class="scroll">${html}</div>
    <div class="scale"><span>${m.good === "high" ? "Worse" : "Better"}: ${m.fmt(m.lo)}</span><div class="bar" style="background:linear-gradient(90deg, ${heatColor(m.lo, m)}, ${heatColor((m.lo + m.hi) / 2, m)}, ${heatColor(m.hi, m)})"></div><span>${m.fmt(m.hi)}+ ${m.label.replace(/.*\(|\)/g, "").replace(/ score$/, "").replace(/^(Network|Memory|Processor|Experience)$/, "score")}</span></div>
    ${narrow ? `<p class="muted" style="margin-top:8px">Swipe the squares sideways for other days.</p>` : ""}</div>
    ${people ? "" : `<div class="card">${cardHead(`Incidents ${count(inc.length)}`, `Runs of hours when a whole ${gw()} scored under 75.`)}${inc.map(incidentRow).join("") || `<p class="empty">None in this period.</p>`}</div>`}`;
  view().querySelectorAll(".seg button[data-m]").forEach(b => b.onclick = () => { heatMetric = b.dataset.m; heatView(); });
  view().querySelectorAll(".seg button[data-w]").forEach(b => b.onclick = () => { heatWho = b.dataset.w; heatView(); });
  if (people) {
    const { call, X0, Y0 } = whoToCall($("#wtc"), macs);
    $("#callfirst").innerHTML = cardHead(`Call first ${count(call.length)}`, `Slow ${f0(X0)}% of the time or more, and an average score of ${f0(100 - Y0)} or less: the shaded corner. Most affected first.`) +
      (call.length ? `<ul class="people">${call.slice(0, 12).map(p => personRow(p.m, `${badge(p.m.score)} <span class="muted">slow ${f0(p.x)}% of the time</span> ${causeTag(p.k)}`)).join("")}</ul>` : `<p class="empty">Nobody in this period.</p>`);
  }
  view().querySelectorAll(".cell[data-c]").forEach(el => {
    el.onmousemove = e => {
      const rows = cells.get(el.dataset.g + "|" + el.dataset.c);
      if (!rows) return showTip(e, `<b>${esc(el.dataset.g)}</b>No Macs in use`);
      const parts = Object.fromEntries(CK.map(k => [k, avg(rows, r => num(r["p_" + k]))]));
      const c = CK.reduce((a, k) => (parts[k] > parts[a] ? k : a), CK[0]);
      const sc = avg(rows, r => num(r.score));
      showTip(e, `<b>${esc(el.dataset.g)} · ${esc(daily ? el.dataset.c : hourLabel(el.dataset.c))}</b>
        ${Math.max(...rows.map(r => num(r.macs)))} Macs · experience <span class="${scoreClass(sc)}" style="font-weight:700">${f0(sc)}</span>
        <br>${RK.map(k => `${RES[k].name} <span class="${scoreClass(resScore(parts, k))}" style="font-weight:700">${f0(resScore(parts, k))}</span>`).join(" · ")}
        <br>Internet ${f0(avg(rows, r => num(r.lat)))} ms, ${f1(avg(rows, r => num(r.loss)))}% loss, ${f1(avg(rows, r => num(r.down)))} Mbps
        <br>Memory ${f0(avg(rows, r => num(r.mem)))}% used, processor ${f0(avg(rows, r => num(r.cpu)))}%
        ${parts[c] > 1 ? `<br>Main cause: ${causeTag(c)}` : ""}`);
    };
    el.onclick = e => { e.stopPropagation(); el.onmousemove(e); };
    el.onmouseleave = hideTip;
  });
}

// ---------------- network ----------------
let netSpeedG = "all", netDir = "up";
// "2026-12-14 09" (office time) or "2026-12-14": a Date read as UTC so it stays in office time.
const tLocal = t => new Date(t.length > 10 ? t.replace(" ", "T") + ":00:00Z" : t + "T00:00:00Z");
const dot = cls => `<i class="qdot ${cls}"></i>`;
function drawNetExtras(nj, rows, groups, wavg, palette) {
  const sp = (nj.speed || []).map(r => ({ t: r.t, grp: r.grp, macs: num(r.macs), down: num(r.down), up: num(r.up), downmax: num(r.downmax), dns: num(r.dns), dns95: num(r.dns95), dnsfail: num(r.dnsfail), samples: num(r.samples) }));
  // Quality: one row per group, like the Mac app's Quality card.
  const q = groups.map(g => { const rs = rows.filter(r => r.grp === g && r.link !== "hotspot");
    const wifi = rs.filter(r => r.link === "wifi");
    return { g, lan: wavg(rs, "lan"), lat: wavg(rs, "lat"), loss: wavg(rs, "loss"), dns: wavg(rs, "dns"), fail: rs.reduce((a, r) => a + (r.dnsfail || 0), 0), rssi: wavg(wifi, "rssi"), weak: wavg(wifi, "weak_pct"), down: wavg(rs, "down") }; });
  const lv = (v, a, b) => v == null ? "" : v >= b ? "bad" : v >= a ? "warn" : "good";
  $("#quality").innerHTML = `<div class="qgrid"><span></span><b>To the router</b><b>To the internet</b><b>Name lookup</b><b>Wi-Fi signal</b><b>Download</b>
    ${q.map(x => `<b class="qg">${esc(x.g)}</b>
      <span>${dot(lv(x.lan, 10, 30))}<b>${f0(x.lan)} ms</b><small>inside the ${gw()}</small></span>
      <span>${dot(x.loss >= 2 ? "bad" : lv(x.lat, 60, 120))}<b>${f0(x.lat)} ms</b><small>${f1(x.loss)}% loss</small></span>
      <span>${dot(x.fail ? (x.fail > 20 ? "bad" : "warn") : lv(x.dns, 80, 200))}<b>${f0(x.dns)} ms</b><small>${x.fail ? `${x.fail} failed` : "no failures"}</small></span>
      <span>${x.rssi == null ? "–" : `${dot(x.rssi <= -75 ? "bad" : x.rssi <= -67 ? "warn" : "good")}<b>${f0(x.rssi)} dBm</b><small>${f0(x.weak)}% of the time weak</small>`}</span>
      <span>${dot(x.down < 2 ? "bad" : x.down < 10 ? "warn" : "good")}<b>${f1(x.down)} Mbps</b><small>median</small></span>`).join("")}</div>`;
  // DNS doctor: per group, an hourly strip of lookups (red share failed, amber slow), and the Macs failing most.
  const slowMs = 1000;
  const tot = sp.reduce((a, r) => a + r.samples, 0), failed = sp.reduce((a, r) => a + r.dnsfail, 0);
  const slow = sp.filter(r => r.dns95 >= slowMs).reduce((a, r) => a + Math.round(r.samples * 0.05), 0);
  const ts = [...new Set(sp.map(r => r.t))].sort();
  const strip = gs => { const rs = sp.filter(r => gs.includes(r.grp));
    const by = new Map(); for (const r of rs) { const o = by.get(r.t) || { n: 0, f: 0, slow: 0 }; o.n += r.samples; o.f += r.dnsfail; if (r.dns95 >= slowMs) o.slow += Math.round(r.samples * 0.05); by.set(r.t, o); }
    const every = Math.ceil(ts.length / 8);
    return `<div class="dnsstrip" style="--n:${ts.length}">${ts.map((t, i) => { const o = by.get(t); if (!o) return `<span class="off"></span>`;
      const fp = o.f / o.n * 100, sp_ = o.slow / o.n * 100;
      return `<span title="${esc(t.length > 10 ? t + ":00" : t)} · ${o.n} lookups, ${o.f} failed${o.slow ? `, ~${o.slow} slow` : ""}"><i class="f" style="height:${fp ? Math.max(8, fp * 4).toFixed(0) : 0}%"></i><i class="s" style="height:${sp_ ? Math.max(8, sp_ * 4).toFixed(0) : 0}%"></i></span>`; }).join("")}</div>
      <div class="dnsx">${ts.map((t, i) => `<span>${i % every === 0 ? esc(t.length > 10 ? (t.slice(11) === "00" || i === 0 ? new Date(t.slice(0, 10) + "T12:00Z").toLocaleDateString(undefined, { weekday: "short", timeZone: "UTC" }) + " " : "") + t.slice(11) : t.slice(5)) : ""}</span>`).join("")}</div>`; };
  const dm = (nj.dnsmacs || []).map(r => ({ ...r, dns: num(r.dns), dns95: num(r.dns95), dnsfail: num(r.dnsfail), samples: num(r.samples) }));
  $("#dnsdoc").innerHTML = `
    <h4 class="dnsh">${periodText()}: ${tot.toLocaleString()} lookups, ${failed.toLocaleString()} failed (${f1(failed / Math.max(1, tot) * 100)}%)${slow ? `, about ${slow.toLocaleString()} slow` : ", none slow"}</h4>
    ${strip(groups)}
    <p class="muted small">Each column is ${state.days <= 14 ? "an hour" : "a day"}; grey is no Mac awake. Red: share of lookups that failed. Amber: lookups over a second.</p>
    <div class="grid g2">
      <div><h4 class="dnsh">Each ${gw()}</h4><div class="dnsoff">${groups.map(g => { const rs = sp.filter(r => r.grp === g), n = rs.reduce((a, r) => a + r.samples, 0), f = rs.reduce((a, r) => a + r.dnsfail, 0);
        const med = avgOf(rs.map(r => r.dns), rs.map(r => r.samples)), p95 = Math.max(0, ...rs.map(r => r.dns95));
        return `<div>${dot(f / Math.max(1, n) > .02 ? "bad" : f ? "warn" : med > 80 ? "warn" : "good")}<b>${esc(g)}</b><span class="muted">${n.toLocaleString()} lookups · ${f} failed · worst hour ${f0(p95)} ms</span><b class="num">${f0(med)} ms</b></div>`; }).join("")}</div></div>
      <div><h4 class="dnsh">Macs with failing or slow lookups ${count(dm.length)}</h4>${dm.length ? `<ul class="people" data-n="6">${dm.map(r => `<li><a class="person" href="#mac/${esc(r.serial)}">${avatar(r.person)}<span class="who"><b>${esc(r.person)}</b><span>${esc(r.grp)}</span></span><span class="val">${r.dnsfail ? `<span class="bad">${r.dnsfail} failed</span> · ` : ""}worst ${f0(r.dns95)} ms</span></a></li>`).join("")}</ul>` : `<p class="good">${dot("good")} Every Mac's lookups answered, and quickly.</p>`}</div>
    </div>`;
  // Speed over time.
  const drawSpeed = () => {
    const rs = sp.filter(r => netSpeedG === "all" || r.grp === netSpeedG), by = new Map();
    for (const r of rs) { const o = by.get(r.t) || { w: 0, d: 0, u: 0 }; o.w += r.samples; o.d += r.down * r.samples; o.u += r.up * r.samples; by.set(r.t, o); }
    // A day's figure sits at noon, in the middle of its day on the axis.
    const pts = [...by.entries()].sort(), tp = t => new Date(+tLocal(t) + (t.length > 10 ? 0 : 43200000));
    lineChart($("#speedchart"), [{ name: "Download", color: css("--net"), unit: " Mbps", points: pts.map(([t, o]) => [tp(t), o.d / o.w]) }, { name: "Upload", color: css("--heat"), unit: " Mbps", points: pts.map(([t, o]) => [tp(t), o.u / o.w]) }], { ...periodAxis(state.days <= 14), utc: true, height: 200, min: 0, fmt: f1, gap: (state.days <= 14 ? 2 * 3600000 : 2 * 86400000) });
  };
  drawSpeed();
  view().querySelectorAll("[data-spg]").forEach(b => b.onclick = () => { netSpeedG = b.dataset.spg; view().querySelectorAll("[data-spg]").forEach(x => x.classList.toggle("on", x === b)); drawSpeed(); });
  // Traffic by app: stacked columns, top apps plus "Other".
  const tr = (nj.traffic || []).map(r => ({ t: r.t, name: r.name, down: num(r.down), up: num(r.up) }));
  const drawTraffic = () => {
    const v = r => netDir === "down" ? r.down : netDir === "up" ? r.up : r.down + r.up;
    const totals = new Map(); for (const r of tr) totals.set(r.name, (totals.get(r.name) || 0) + v(r));
    const top = [...totals.entries()].sort((a, b) => b[1] - a[1]).slice(0, 10).map(([n]) => n);
    const keys = [...top.map((n, i) => ({ k: n, name: n, color: pal(i) })), { k: "Other", name: "Other apps", color: css("--muted") }];
    const tsT = [...new Set(tr.map(r => r.t))].sort();
    const buckets = tsT.map(t => { const parts = {}; for (const r of tr.filter(r => r.t === t)) { const k = top.includes(r.name) ? r.name : "Other"; parts[k] = (parts[k] || 0) + v(r); }
      return { t, label: t.length > 10 ? `${t.slice(8, 10)}/${t.slice(5, 7)} ${t.slice(11)}:00` : new Date(t + "T12:00Z").toLocaleDateString(undefined, { day: "numeric", month: "short", timeZone: "UTC" }), parts }; });
    const el = $("#traffic");
    stackBars(el, buckets, keys, { fmt: v => mb(v), unit: "" });
    const sum = [...totals.values()].reduce((a, b) => a + b, 0), other = sum - top.reduce((a, n) => a + totals.get(n), 0);
    el.insertAdjacentHTML("beforeend", `<div class="tlegend">${keys.map(k => { const t = k.k === "Other" ? other : totals.get(k.k) || 0; return t ? `<span><i style="background:${k.color}"></i>${esc(k.name)}<b>${mb(t)}</b></span>` : ""; }).join("")}</div>
      <p class="muted small">${netDir === "down" ? "Received" : netDir === "up" ? "Sent" : "Sent and received"} by each app over the internet, all Macs together. ${mb(sum)} in all.</p>`);
    el.querySelector(".legend")?.remove();
  };
  drawTraffic();
  const tun = /zscaler|netskope|globalprotect|anyconnect|forticlient|warp|tunnel/i;
  const tk = new Map(); for (const r of tr) { const o = tk.get(r.name) || { name: r.name, down: 0, up: 0 }; o.down += r.down; o.up += r.up; tk.set(r.name, o); }
  const hrs = Math.max(1, new Set(tr.map(r => r.t)).size);
  table($("#talkers"), [...tk.values()].map(o => ({ ...o, tot: o.down + o.up, carrier: tun.test(o.name) })).sort((a, b) => a.carrier - b.carrier || b.tot - a.tot), [
    { key: "name", label: "App", fmt: r => `<b>${esc(r.name)}</b>${r.carrier ? ` <span class="pill">carries other apps</span>` : ""}` },
    { key: "down", label: "Received", num: true, fmt: r => mb(r.down) },
    { key: "up", label: "Sent", num: true, fmt: r => mb(r.up) },
    { key: "tot", label: "Total", num: true, fmt: r => `<b>${mb(r.tot)}</b>` },
    { key: "rate", label: `Per ${state.days <= 14 ? "hour" : "day"} in use`, num: true, sort: r => r.tot, fmt: r => mb(r.tot / hrs) },
  ], { sort: "tot", dir: -1 });
  view().querySelectorAll("[data-ndir]").forEach(b => b.onclick = () => { netDir = b.dataset.ndir; view().querySelectorAll("[data-ndir]").forEach(x => x.classList.toggle("on", x === b)); drawTraffic(); });
}
async function networkView() {
  const [nj, heat] = await Promise.all([api("network"), api("heat").then(j => j.heat)]);
  const net = nj.paths || [];
  const rows = net.map(r => { const o = { ...r }; for (const k of Object.keys(o)) if (!["grp", "path", "link"].includes(k)) o[k] = num(o[k]); return o; });
  const groups = [...new Set(rows.map(r => r.grp))].sort();
  const wavg = (rs, k) => { const w = rs.reduce((a, r) => a + (r[k] != null ? r.minutes : 0), 0); return w ? rs.reduce((a, r) => a + (r[k] != null ? r[k] * r.minutes : 0), 0) / w : null; };
  const paths = [...new Set(rows.map(r => r.path))];
  const cmp = groups.map(g => {
    const o = { grp: g };
    for (const p of paths) { const rs = rows.filter(r => r.grp === g && r.path === p && r.link !== "hotspot"); o[p] = rs.length ? { lat: wavg(rs, "lat"), down: wavg(rs, "down"), minutes: rs.reduce((a, r) => a + r.minutes, 0) } : null; }
    return o;
  });
  const z = paths.find(p => p !== "Direct");
  // Network score per group, from the heat rows.
  const gscore = groups.map(g => { const hs = heat.filter(r => r.grp === g); return { g, s: avgOf(hs.map(r => resScore(rowParts(r), "net")), hs.map(r => num(r.macs))) }; });
  view().innerHTML = pageHead("Network", `Wi-Fi, office network, internet path and name lookups, by ${gw()}.`) + `
    <div class="grid g2">
      <div class="card">${cardHead(`Network score by ${gw()}`, "100 is no time lost to the network. Green 85 and up, amber 70 to 84, red below 70.")}<div class="meters">${gscore.map(x => meterRow(esc(x.g), x.s)).join("")}</div></div>
      <div class="card">${cardHead(`Internet latency by ${gw()}`, "Median round trip to the internet each hour.")}<div id="latchart"></div></div>
    </div>
    <div class="card accent" style="--c:var(--net)">${cardHead(`Quality by ${gw()}`, "Each step of the way out, the median over the period: Mac to router, router to the internet, and name lookups. Green fine, amber noticeable, red people feel it.")}<div id="quality"></div></div>
    <div class="card accent" style="--c:var(--dns)">${cardHead("DNS doctor", "Name lookups across the fleet: every Mac looks one up every few minutes through its own resolver.")}<div id="dnsdoc"></div></div>
    <div class="card accent" style="--c:var(--good)">${cardHead("Speed", `Median download and upload the Macs measured, ${state.days <= 14 ? "each hour" : "each day"}. Gaps are nights and weekends.`, segBtns([["all", "Fleet"], ...groups.map(g => [g, esc(g)])], netSpeedG, "spg"))}<div id="speedchart"></div></div>
    <div class="card accent" style="--c:var(--heat)">${cardHead("Top talkers", "Apps that moved the most data over the internet this period, all Macs together. Zero-trust clients and VPNs such as Zscaler carry other apps' traffic, so they are marked.")}<div id="talkers"></div></div>
    <div class="card accent" style="--c:var(--cpu)">${cardHead("Internet traffic by app", `Data each app moved over the internet, ${state.days <= 14 ? "per hour" : "per day"}, all Macs together.`, segBtns([["down", "Download"], ["up", "Upload"], ["both", "Both"]], netDir, "ndir"))}<div id="traffic"></div></div>
    ${z ? `<div class="card">${cardHead(`${esc(z)} versus direct`, `The same ${gw()}, the same hours: what the ${esc(z)} path adds. Hotspots left out.`)}<div id="zs"></div></div>` : ""}
    <div class="card">${cardHead("Every path", `Each ${gw()}'s time in use split by path (Zscaler or direct) and link. Share = part of that ${gw()}'s time; per Mac a day = average time each of its Macs spent on it. Local = Mac to router. Weak Wi-Fi = share of the time under -70 dBm.`)}<div id="paths"></div></div>`;
  const palette = ["--cpu", "--net", "--mem", "--heat", "--wifi", "--lan", "--good", "--dns"].map(css);
  const byG = new Map();
  for (const r of heat) { if (!byG.has(r.grp)) byG.set(r.grp, []); byG.get(r.grp).push([new Date(r.h.replace(" ", "T") + ":00Z"), num(r.lat)]); }
  lineChart($("#latchart"), [...byG.entries()].sort().map(([g, pts], i) => ({ name: g, color: palette[i % palette.length], unit: " ms", points: pts.sort((a, b) => a[0] - b[0]) })), { ...periodAxis(true), utc: true, height: 200, min: 0, fmt: f0, gap: 2 * 3600000 });
  if (z) table($("#zs"), cmp.filter(c => c[z] && c.Direct), [
    { key: "grp", label: GW() },
    { key: "dl", label: "Direct latency", num: true, sort: r => r.Direct.lat, fmt: r => `${f0(r.Direct.lat)} ms` },
    { key: "zl", label: `${esc(z)} latency`, num: true, sort: r => r[z].lat, fmt: r => `${f0(r[z].lat)} ms` },
    { key: "add", label: "Added", num: true, sort: r => r[z].lat - r.Direct.lat, fmt: r => { const d = r[z].lat - r.Direct.lat; return `<span class="badge ${d > 40 ? "bad" : d > 15 ? "warn" : "good"}">${d >= 0 ? "+" : ""}${f0(d)} ms</span>`; } },
    { key: "dd", label: "Direct download", num: true, sort: r => r.Direct.down, fmt: r => `${f1(r.Direct.down)} Mbps` },
    { key: "zd", label: `${esc(z)} download`, num: true, sort: r => r[z].down, fmt: r => `${f1(r[z].down)} Mbps` },
  ], { sort: "add", dir: -1 });
  drawNetExtras(nj, rows, groups, wavg, palette);
  // Time on a path only means something per Mac and against the group's whole time in use.
  const grpMin = {}; for (const r of rows) grpMin[r.grp] = (grpMin[r.grp] || 0) + r.minutes;
  for (const r of rows) { r.permac = r.minutes / Math.max(1, r.macs) / state.days; r.share = r.minutes / Math.max(1, grpMin[r.grp]) * 100; }
  table($("#paths"), rows, [
    { key: "grp", label: GW(), fmt: r => `<b>${esc(r.grp)}</b>` },
    { key: "path", label: "Path" }, { key: "link", label: "Link", fmt: r => r.link === "hotspot" ? `<span class="warn">Phone hotspot</span>` : esc(r.link === "wifi" ? "Wi-Fi" : r.link === "ethernet" ? "Wired" : r.link) },
    { key: "macs", label: "Macs", num: true }, { key: "share", label: `Share of ${gw()} time`, num: true, fmt: r => `<span class="sharebar"><i style="width:${Math.min(100, r.share).toFixed(0)}%"></i></span>${f0(r.share)}%` },
    { key: "permac", label: "Per Mac a day", num: true, fmt: r => hrsOf(r.permac) },
    { key: "lat", label: "Internet", num: true, fmt: r => `${f0(r.lat)} ms` }, { key: "lat95", label: "Worst 5%", num: true, fmt: r => `${f0(r.lat95)} ms` },
    { key: "lan", label: "Local", num: true, fmt: r => `${f1(r.lan)} ms` }, { key: "loss", label: "Loss", num: true, fmt: r => `<span class="${r.loss > 1 ? "bad" : ""}">${f1(r.loss)}%</span>` },
    { key: "down", label: "Down", num: true, fmt: r => `${f1(r.down)} Mbps` }, { key: "up", label: "Up", num: true, fmt: r => `${f1(r.up)} Mbps` },
    { key: "dns", label: "DNS", num: true, fmt: r => `${f0(r.dns)} ms${r.dnsfail ? ` <span class="bad">${r.dnsfail} failed</span>` : ""}` },
    { key: "weak_pct", label: "Weak Wi-Fi", num: true, fmt: r => r.link === "wifi" ? `<span class="${r.weak_pct > 20 ? "warn" : ""}">${f0(r.weak_pct)}%</span>` : "–" },
  ], { sort: "share", dir: -1 });
}

// ---------------- apps: usage, resources, versions, crashes ----------------
let appsTab = "usage";
const vcmp = (a, b) => String(b).localeCompare(String(a), undefined, { numeric: true });
function barList(rows, val, fmt, color, sub) {
  const max = Math.max(...rows.map(val), 0) || 1;
  return rows.length ? `<div class="crows bars">${rows.map(r => `<span><b>${esc(r.name)}</b>${sub ? `<span class="sub">${sub(r)}</span>` : ""}</span><div class="meter"><i style="width:${(val(r) / max * 100).toFixed(1)}%;background:var(${color})"></i></div><b>${fmt(r)}</b><span></span>`).join("")}</div>` : `<p class="empty">Nothing in this period.</p>`;
}
// What an app costs a Mac: what it uses itself, and how the Mac fares while it is busy.
const perH = v => (v == null ? "–" : `${mb(v)}/h`);
// Flags, worst first. Thresholds are per app, so one heavy Mac does not decide it.
function appFlags(r, fl, base) {
  const f = [];
  if (r.cpu >= 50) f.push(["Hogs the processor", `Half a core or more, typically, while busy (${f0(r.cpu)}%)`]);
  if (fl && r.swap_h >= Math.max(60, 2 * fl.swap_h) && r.pagein_h >= 30) f.push(["Causes swap", `Macs swap ${perH(r.swap_h)} while it runs, the fleet ${perH(fl.swap_h)}; it reads back ${perH(r.pagein_h)} itself`]);
  else if (fl && r.swap_h >= Math.max(60, 2 * fl.swap_h)) f.push(["Runs with swap", `Macs swap ${perH(r.swap_h)} while it runs, the fleet ${perH(fl.swap_h)}`]);
  if (r.mem >= 2048) f.push(["Memory heavy", `${mb(r.mem)} typically`]);
  if (r.gpu >= 20) f.push(["Graphics heavy", `${f0(r.gpu)}% of the graphics chip`]);
  if (r.net_h >= 500) f.push(["Network heavy", `Moves ${perH(r.net_h)} while busy`]);
  if (r.score != null && r.reports >= 5 && r.score < base - 5) f.push(["Slows Macs", `Score ${f0(r.score)} while it runs, the fleet ${f0(base)}`]);
  return f;
}
const flagPills = f => f.map(([t, why]) => `<span class="pill ${/swap|Slows|Hogs/.test(t) ? "bad" : "warn"}" title="${esc(why)}">${t}</span>`).join(" ");
// A resource score while the app runs, with the gap to the fleet.
function resCell(r, fl, k) {
  const s = resScore(rowParts(r), k);
  if (!fl) return badge(s);
  const d = s - resScore(rowParts(fl), k);
  return `${badge(s)}${Math.abs(d) >= 1 ? ` <span class="${d < 0 ? "bad" : "good"}">${d < 0 ? "▼" : "▲"}${f0(Math.abs(d))}</span>` : ""}`;
}
function appImpact(el, apps, fl, base) {
  const rows = apps.map(r => ({ ...r, flags: appFlags(r, fl, base), drop: r.reports >= 5 && r.score != null ? base - r.score : null }));
  const flagged = rows.filter(r => r.flags.length).sort((a, b) => b.flags.length - a.flags.length || b.macs - a.macs);
  const top = (k, n = 6) => [...rows].filter(r => r[k] > 0).sort((a, b) => b[k] - a[k]).slice(0, n);
  el.innerHTML = `<p class="lead">What each app uses itself, and how the Mac does while it is busy. Hover a flag for why. "While it runs" is a link, not proof: heavy apps run on busy Macs.</p>
    <div class="card">${cardHead("Needs a look", flagged.length ? `${flagged.length} app${flagged.length > 1 ? "s" : ""} flagged, most flags first.` : "Nothing stands out in this period.")}
      ${flagged.length ? `<ul class="flagged">${flagged.slice(0, 10).map(r => `<li><b>${esc(r.name)}</b> <span class="muted">${r.macs} Mac${r.macs > 1 ? "s" : ""}</span><span>${flagPills(r.flags)}</span></li>`).join("")}</ul>` : ""}</div>
    <div class="grid g3 three">
      <div class="card">${cardHead("Processor", "Median share of one core while busy.")}${barList(top("cpu"), r => r.cpu, r => `${f0(r.cpu)}%`, "--cpu", r => `peak ${f0(r.cpumax)}%`)}</div>
      <div class="card">${cardHead("Memory", "Median memory while busy.")}${barList(top("mem"), r => r.mem, r => mb(r.mem), "--mem", r => `most ${mb(r.memmax)}`)}</div>
      <div class="card">${cardHead("Swap", `Data the Mac swapped back in per hour while the app ran${fl ? `; the fleet ${perH(fl.swap_h)}` : ""}.`)}${barList(top("swap_h"), r => r.swap_h, r => perH(r.swap_h), "--bad", r => `reads ${perH(r.pagein_h)} itself`)}</div>
      <div class="card">${cardHead("Graphics", "Average share of the graphics chip while busy.")}${barList(top("gpu"), r => r.gpu, r => `${f0(r.gpu)}%`, "--heat")}</div>
      <div class="card">${cardHead("Network", "Data received and sent per busy hour.")}${barList(top("net_h"), r => r.net_h, r => perH(r.net_h), "--net")}</div>
      <div class="card">${cardHead("Lower scores", `Score while each app was busy, against the fleet's ${f0(base)}.`)}${barList(top("drop").filter(r => r.drop > 1), r => r.drop, r => badge(r.score), "--bad", r => `${f1(r.drop)} under, ${r.macs} Macs`)}</div>
    </div>
    <div class="card">${cardHead("Every app", "Its own use on the left; the Mac while it runs on the right, with the gap to the fleet. Click a column to sort.")}<div id="t"></div></div>`;
  table($("#t"), rows, [
    { key: "name", label: "App", fmt: r => `<b>${esc(r.name)}</b><span class="sub">${r.macs} Mac${r.macs > 1 ? "s" : ""}</span>` },
    { key: "cpu", label: "CPU", num: true, fmt: r => `${f0(r.cpu)}%<span class="sub">peak ${f0(r.cpumax)}%</span>` },
    { key: "mem", label: "Memory", num: true, fmt: r => mb(r.mem) },
    { key: "gpu", label: "GPU", num: true, fmt: r => (r.gpu == null ? "–" : `${f0(r.gpu)}%`) },
    { key: "pagein_h", label: "Disk reads", num: true, fmt: r => perH(r.pagein_h) },
    { key: "net_h", label: "Network", num: true, fmt: r => (r.net_h ? perH(r.net_h) : "–") },
    { key: "swap_h", label: "Mac swap", num: true, fmt: r => `<span class="${fl && r.swap_h >= 2 * fl.swap_h && r.swap_h >= 60 ? "bad" : ""}">${perH(r.swap_h)}</span>` },
    { key: "r_mem", label: "Memory score", num: true, sort: r => resScore(rowParts(r), "mem"), fmt: r => resCell(r, fl, "mem") },
    { key: "r_cpu", label: "Processor score", num: true, sort: r => resScore(rowParts(r), "cpu"), fmt: r => resCell(r, fl, "cpu") },
    { key: "r_net", label: "Network score", num: true, sort: r => resScore(rowParts(r), "net"), fmt: r => resCell(r, fl, "net") },
    { key: "score", label: "Score", num: true, fmt: r => badge(r.score) },
    { key: "nflags", label: "Flags", num: true, sort: r => r.flags.length, fmt: r => flagPills(r.flags) || "–" },
  ], { sort: "nflags", dir: -1 });
}
let appImpactApp = null;
async function appsView() {
  const [j, macs] = await Promise.all([api("apps"), fleet()]);
  const base = fleetScore(macs);
  const apps = j.apps.map(r => { const o = { ...r }; for (const k of Object.keys(o)) if (!["name", "latest"].includes(k)) o[k] = num(o[k]); return o; });
  // Per person per day, from the days each person used the app.
  const days = new Map((j.appdays || []).map(r => [r.name, { macdays: num(r.macdays), reports: num(r.reports), inuse: num(r.inuse) }]));
  for (const a of apps) { const d = days.get(a.name); a.daymin = d && d.macdays ? d.reports * 2 / d.macdays : null; a.dayshare = d && d.inuse ? d.reports / d.inuse * 100 : null; a.daysUsed = d ? d.macdays / Math.max(1, a.macs) : null; }
  const fl = j.fleet && j.fleet[0] ? Object.fromEntries(Object.entries(j.fleet[0]).map(([k, v]) => [k, num(v)])) : null;
  const vers = (j.versions || []).map(r => ({ ...r, macs: num(r.macs), reports: num(r.reports), cpu: num(r.cpu), mem: num(r.mem), gpu: num(r.gpu), score: num(r.score) }));
  const crashes = j.crashes.map(r => ({ ...r, macs: num(r.macs), n: num(r.n) }));
  const tabs = { usage: "By usage", resources: "Impact on Macs", versions: "Versions & changes", crashes: `Crashes` };
  view().innerHTML = pageHead("Apps", `Apps that stood out in a report (1% of a core, 200 MB, or top 3 for graphics, disk reads or network), ${periodText()}. Fleet score: ${f0(base)}.`) +
    `<div class="seg" style="margin-bottom:16px">${Object.entries(tabs).map(([k, v]) => `<button data-t="${k}" class="${k === appsTab ? "on" : ""}">${v}</button>`).join("")}</div><div id="apptab"></div>`;
  view().querySelectorAll("[data-t]").forEach(b => b.onclick = () => { location.hash = `#apps/${b.dataset.t}`; });
  const el = $("#apptab");
  const hrs = m => (m >= 90 ? `${f1(m / 60)} h` : `${f0(m)} min`);
  if (appsTab === "usage") {
    const byMacs = [...apps].sort((a, b) => b.macs - a.macs).slice(0, 12);
    const byTime = [...apps].filter(a => a.daymin != null).sort((a, b) => b.daymin - a.daymin).slice(0, 12);
    el.innerHTML = `<div class="grid g2">
      <div class="card">${cardHead("On the most Macs", `Share of the ${macs.length} Macs reporting.`)}${barList(byMacs, r => r.macs, r => `${r.macs} <span class="muted">${f0(r.macs / Math.max(1, macs.length) * 100)}%</span>`, "--accent")}</div>
      <div class="card">${cardHead("Busy per person per day", "On a day someone uses it: how long it was doing noticeable work, and the share of their time on the Mac.")}${barList(byTime, r => r.daymin, r => hrs(r.daymin), "--cpu", r => `${f0(r.dayshare)}% of their day · ${r.macs} people`)}</div>
    </div><div class="card">${cardHead("Every app", `"Score while running" below the fleet's ${f0(base)} means Macs do worse with it open.`)}<div id="t"></div></div>`;
    table($("#t"), apps, [
      { key: "name", label: "App", fmt: r => `<b>${esc(r.name)}</b>` },
      { key: "macs", label: "Macs", num: true, fmt: r => `${r.macs} <span class="muted">${f0(r.macs / Math.max(1, macs.length) * 100)}%</span>` },
      { key: "daymin", label: "Per person per day", num: true, fmt: r => (r.daymin == null ? "–" : hrs(r.daymin)) },
      { key: "dayshare", label: "Share of their day", num: true, fmt: r => (r.dayshare == null ? "–" : `${f0(r.dayshare)}%`) },
      { key: "daysUsed", label: "Days used", num: true, fmt: r => (r.daysUsed == null ? "–" : `${f1(r.daysUsed)} of ${state.days}`) },
      { key: "versions", label: "Versions", num: true },
      { key: "score", label: "Score while running", num: true, fmt: r => badge(r.score) },
    ], { sort: "macs", dir: -1, click: r => showMacs(r.name, macs.filter(m => m.versions && m.versions[r.name] != null), m => `version ${esc(m.versions[r.name])} ${badge(m.score)}`, `Macs running ${esc(r.name)}, worst first.`) });
  } else if (appsTab === "resources") {
    appImpact(el, apps, fl, base);
  } else if (appsTab === "versions") {
    const byApp = new Map();
    for (const v of vers) { if (!byApp.has(v.name)) byApp.set(v.name, []); byApp.get(v.name).push(v); }
    const crash = new Map(crashes.map(c => [c.name + "|" + c.version, c.n]));
    const list = [...byApp.entries()].map(([name, vs]) => ({ name, vs: vs.sort((a, b) => vcmp(a.version, b.version)), macs: vs.reduce((a, v) => a + v.macs, 0) }))
      .sort((a, b) => (b.vs.length > 1) - (a.vs.length > 1) || b.macs - a.macs);
    if (!vers.length) { el.innerHTML = `<div class="card"><p class="empty">No version data yet for this period.</p></div>`; return; }
    const multi = list.filter(a => a.vs.length > 1).map(a => a.name);
    if (!appImpactApp || !multi.includes(appImpactApp)) appImpactApp = multi[0] || list[0].name;
    el.innerHTML = `<div class="card accent" style="--c:var(--cpu)" id="appimpact"></div><p class="lead" style="margin-top:16px">Apps on more than one version first. Newest version on top. A version scoring or crashing worse than the one before is worth a look.</p><div class="grid g2">${list.map(a => {
      const best = Math.max(...a.vs.map(v => v.macs));
      return `<div class="card">${cardHead(esc(a.name), `${a.vs.length} version${a.vs.length > 1 ? "s" : ""}`, "", "h3")}<div class="scroll"><table class="keep vtable"><thead><tr><th>Version</th><th>Macs</th><th class="num">Crashes</th><th class="num">CPU</th><th class="num">Memory</th><th class="num">Score</th></tr></thead><tbody>
        ${a.vs.slice(0, 8).map(v => { const c = crash.get(a.name + "|" + v.version) || 0; return `<tr><td><b>${esc(v.version || "unknown")}</b></td><td><span class="meter mini"><i style="width:${(v.macs / best * 100).toFixed(0)}%;background:var(--accent)"></i></span>${v.macs}</td><td class="num">${c ? `<span class="bad">${c}</span>` : "0"}</td><td class="num">${f1(v.cpu)}%</td><td class="num">${mb(v.mem)}</td><td class="num">${badge(v.score)}</td></tr>`; }).join("")}
      </tbody></table></div></div>`; }).join("")}</div>`;
    drawImpact($("#appimpact"), appImpactApp, [...multi, ...list.map(a => a.name).filter(n => !multi.includes(n))], a => { appImpactApp = a; }, "Version impact over time");
  } else {
    el.innerHTML = `<div class="card">${cardHead("Crashes", "By app and version.")}<div id="t"></div></div>`;
    table($("#t"), crashes, [
      { key: "name", label: "What crashed", fmt: r => `<b>${esc(r.name)}</b>` }, { key: "version", label: "Version" },
      { key: "macs", label: "Macs", num: true }, { key: "n", label: "Crashes", num: true },
      { key: "last", label: "Last", fmt: r => esc(when(r.last)), sort: r => r.last }, { key: "days", label: "Days", num: true, fmt: r => dayRange(r.days), sort: r => (r.days || "").split(",").filter(Boolean).length },
    ], { sort: "n", dir: -1 });
  }
}

// ---------------- insights: what changed, and where problems cluster ----------------
const AGENTS = /zscaler|crowdstrike|falcon|sentinelone|defender|jamf protect|netskope|cisco secure|globalprotect|tanium|sophos|carbon black|cortex|forcepoint|umbrella|kandji|intune|santa/i;
const DIMS = { models: "Mac model", macos: "macOS version", agents: "App version" };
let insightApp = null, insightDim = "models";
const numRow = r => { const o = { ...r }; for (const k of Object.keys(o)) if (!["value", "app", "version", "h", "first_seen"].includes(k)) o[k] = num(o[k]); return o; };
// Weighted by reports, the way the fleet score is.
const wmean = (rows, k) => avgOf(rows.map(r => r[k]), rows.map(r => r.reports || 0));
const sumParts = rows => Object.fromEntries(CK.map(k => [k, wmean(rows, "p_" + k)]));
function summary(rows) {
  const parts = sumParts(rows);
  return { reports: rows.reduce((a, r) => a + r.reports, 0), score: wmean(rows, "score"), cpu: wmean(rows, "cpu"), mem: wmean(rows, "mem"), watts: wmean(rows, "watts"),
    drain: wmean(rows.filter(r => r.drain != null), "drain"), appcpu: wmean(rows, "appcpu"), appmem: wmean(rows, "appmem"), crashes: rows.reduce((a, r) => a + (r.crashes || 0), 0),
    res: Object.fromEntries(RK.map(k => [k, resScore(parts, k)])) };
}
// The change from the version before to the newest, as a coloured cell. Green: better. Red: worse.
// Grey: too small to matter. Scores are better higher; everything else (processor, memory, battery,
// latency used) is better lower. A measure that is itself a percentage changes by "points", so
// 80% → 82% reads "+2 points", not "+2%". Worked out from the numbers shown, so 82 → 82 is never "+1".
// Big enough to matter: a score moves 2 or more; anything else 5% or more of what it was
// (and, for a percentage, at least a whole point).
function judge(a, b, unit, fmt = f1, goodUp = false) {
  const dp = fmt === f0 ? 0 : 1, rd = v => Math.round(v * 10 ** dp) / 10 ** dp;
  a = rd(a); b = rd(b);
  const d = rd(b - a), pct = a ? d / a * 100 : null, pts = unit === "%";
  const bad = goodUp ? d < 0 : d > 0, big = d !== 0 && (goodUp ? Math.abs(d) >= 2 : Math.abs(pct ?? 100) >= 5 && (!pts || Math.abs(d) >= 1));
  return { a, b, d, pct, pts, bad, big, cls: !big ? "flat" : bad ? "down" : "up" };
}
function changeCell(a, b, unit, fmt = f1, goodUp = false) {
  if (a == null || b == null) return `<td class="num">–</td>`;
  const { d, pct, pts, bad, big, cls } = judge(a, b, unit, fmt, goodUp);
  const size = goodUp ? "" : pts ? ` point${Math.abs(d) === 1 ? "" : "s"}` : unit;
  const rel = !goodUp && !pts && pct != null && Math.abs(pct) >= 1 ? ` (${d >= 0 ? "+" : "−"}${f0(Math.abs(pct))}%)` : "";
  return `<td class="num"><span class="delta ${cls}">${d === 0 ? "no change" : `${d > 0 ? "+" : "−"}${fmt(Math.abs(d))}${size}${rel}, ${!big ? "too small to matter" : bad ? "worse" : "better"}`}</span></td>`;
}
async function insightsView() {
  const [dims] = await Promise.all([api("dims"), fleet()]);
  const agents = dims.agents.map(numRow);
  const apps = [...new Set(agents.map(r => r.app))];
  const verCount = a => agents.filter(r => r.app === a).length;
  if (!insightApp || !apps.includes(insightApp))
    insightApp = apps.filter(a => AGENTS.test(a)).sort((a, b) => verCount(b) - verCount(a))[0] || apps.sort((a, b) => verCount(b) - verCount(a))[0];
  view().innerHTML = pageHead("Insights", `What a change did to the fleet, and where problems cluster. ${periodText().replace(/^t/, "T")}.`) + `
    <div class="card accent" style="--c:var(--accent)" id="impact"></div>
    <div class="card">${cardHead("Where problems cluster", "The fleet cut by hardware, macOS and app version. Red marks a group doing clearly worse than the fleet.",
      `<div class="seg">${Object.entries(DIMS).map(([k, v]) => `<button data-d="${k}" class="${k === insightDim ? "on" : ""}">${v}</button>`).join("")}</div>`)}<div id="dims"></div></div>`;
  view().querySelectorAll("[data-d]").forEach(b => b.onclick = () => { insightDim = b.dataset.d; insightsView(); });
  const pickList = apps.sort((a, b) => (AGENTS.test(b) - AGENTS.test(a)) || a.localeCompare(b));
  drawImpact($("#impact"), insightApp, pickList, a => { insightApp = a; });
  const rows = (insightDim === "agents" ? agents.filter(r => verCount(r.app) > 1 || AGENTS.test(r.app)) : dims[insightDim].map(numRow)).map(r => { const p = sumParts([r]); return { ...r, res: Object.fromEntries(RK.map(k => [k, resScore(p, k)])) }; });
  const fleetS = wmean(dims.models.map(numRow), "score");
  table($("#dims"), rows, [
    { key: "value", label: DIMS[insightDim], fmt: r => `<b>${esc(insightDim === "agents" ? `${r.app} ${r.value}` : r.value || "unknown")}</b>` },
    { key: "macs", label: "Macs", num: true },
    { key: "score", label: "Score", num: true, fmt: r => `${badge(r.score)}${r.score < fleetS - 3 ? ` <span class="down">▼${f0(fleetS - r.score)}</span>` : ""}` },
    ...RK.map(k => ({ key: "r" + k, label: RES[k].name, num: true, sort: r => r.res[k], fmt: r => badge(r.res[k]) })),
    { key: "cpu", label: "CPU", num: true, fmt: r => `${f0(r.cpu)}%` },
    { key: "mem", label: "Memory used", num: true, fmt: r => `${f0(r.mem)}%` },
    { key: "watts", label: "Power", num: true, fmt: r => `${f1(r.watts)} W` },
    { key: "drain", label: "Battery/h", num: true, fmt: r => r.drain == null ? "–" : `${f1(r.drain)}%` },
    { key: "cpm", label: "Crashes per Mac", num: true, sort: r => r.crashes / Math.max(1, r.macs), fmt: r => f1(r.crashes / Math.max(1, r.macs)) },
    { key: "health", label: "Battery health", num: true, fmt: r => r.health == null ? "–" : `${f0(r.health)}%` },
  ], { sort: "score", dir: 1, click: r => {
    const macs = state.fleet || [];
    const ms = insightDim === "models" ? macs.filter(m => `${m.chip} · ${f0(m.memgb)} GB` === r.value || m.chip === r.value || m.model === r.value)
      : insightDim === "macos" ? macs.filter(m => m.macos === r.value) : macs.filter(m => m.versions && m.versions[r.app] === r.value);
    showMacs(insightDim === "agents" ? `${r.app} ${r.value}` : r.value, ms, m => `${causeTag(m.cause)} ${badge(m.score)}`, "The Macs in this group, worst first.");
  } });
}

// ---------------- change impact: one app's versions over time ----------------
// Used on Insights, Apps and Security. Newest version against the one before, over the hours both
// ran (so time of day and workload match), and every measure over time with each version's arrival.
const IMPACT_METRICS = {
  appcpu: { name: "Its processor", unit: "%", fmt: f1 }, appmem: { name: "Its memory", unit: " MB", fmt: f0 },
  appgpu: { name: "Its graphics", unit: "%", fmt: f1 }, apppagein_h: { name: "Its disk reads", unit: " MB/h", fmt: f0 },
  appnet_h: { name: "Its network", unit: " MB/h", fmt: f1 }, cpu: { name: "Mac processor", unit: "%", fmt: f1 },
  mem: { name: "Mac memory", unit: "%", fmt: f0 }, swap_h: { name: "Mac swap", unit: " MB/h", fmt: f0 },
  watts: { name: "Power", unit: " W", fmt: f1 }, lat: { name: "Internet latency", unit: " ms", fmt: f0 },
  score: { name: "Experience", unit: "", fmt: f0 },
};
const impactPick = {};
async function drawImpact(el, app, apps, onPick, title = "Change impact") {
  const key = el.id;
  // The app picker leads the card: choosing the app is the first thing to do here.
  const quick = apps.filter(a => AGENTS.test(a)).slice(0, 6);
  const head = cardHead(title, "Its newest version against the one before, on the Macs running each, and every measure over time with each version's arrival marked.") +
    `<div class="pickbar"><label for="ia-${el.id}">App</label><select id="ia-${el.id}" class="iapp" aria-label="App to compare">${apps.map(a => `<option ${a === app ? "selected" : ""}>${esc(a)}</option>`).join("")}</select>
      ${quick.length ? `<div class="seg quick">${quick.map(a => `<button data-qa="${esc(a)}" class="${a === app ? "on" : ""}">${esc(a)}</button>`).join("")}</div>` : ""}</div>`;
  el.innerHTML = head + `<p class="loading">Loading ${esc(app || "")}…</p>`;
  const go = v => { onPick(v); drawImpact(el, v, apps, onPick, title); };
  const wire = () => { const s = $(".iapp", el); if (s) s.onchange = e => go(e.target.value); el.querySelectorAll("[data-qa]").forEach(b => b.onclick = () => go(b.dataset.qa)); };
  wire();
  if (!app) { el.innerHTML = head + `<p class="empty">No app to compare in this period.</p>`; wire(); return; }
  let imp;
  try { imp = await api("impact", { app }); }
  catch (e) {
    if (!quietErr(e) && el.isConnected) { el.innerHTML = head + `<p class="error">Could not load ${esc(app)}: ${esc(e.message)}</p>`; wire(); }
    return;
  }
  if (!el.isConnected) return;
  const hours = imp.hours.map(numRow);
  const first = Object.fromEntries(imp.first.map(r => [r.version, r.first_seen]));
  const versions = [...new Set(hours.map(r => r.version))].sort(vcmp);
  const newest = versions[0], prev = versions[1];
  const hset = v => new Set(hours.filter(r => r.version === v).map(r => r.h));
  const both = prev ? [...hset(newest)].filter(h => hset(prev).has(h)) : [];
  const same = both.length >= 3;
  const pick = v => hours.filter(r => r.version === v && (!same || both.includes(r.h)));
  const sumX = rows => ({ ...summary(rows), ...Object.fromEntries(["appgpu", "apppagein_h", "appnet_h", "gpu", "swap_h", "lat", "starts"].map(k => [k, wmean(rows.filter(r => r[k] != null), k)])) });
  // Crashes as a rate (each report is 2 minutes), so a version on more Macs is not blamed for more crashes.
  const sumR = rows => { const o = sumX(rows); o.crashrate = o.reports ? o.crashes / (o.reports / 30) * 100 : null; return o; };
  const A = prev ? sumR(pick(prev)) : null, B = newest ? sumR(pick(newest)) : null;
  const all = Object.fromEntries(versions.map(v => [v, sumR(hours.filter(r => r.version === v))]));
  const macsOn = Object.fromEntries(imp.first.map(r => [r.version, num(r.macs)]));
  const m0 = impactPick[key] || "appcpu";
  // The table: the 5 versions on the most Macs, newest first; the newest and the one before always.
  const cols = [...new Set([newest, prev, ...versions.slice().sort((x, y) => (macsOn[y] || 0) - (macsOn[x] || 0))].filter(v => v != null))].slice(0, 5).sort(vcmp);
  const colVal = v => (same && v === newest ? B : same && v === prev ? A : all[v]) || {};
  for (const o of [A, B, ...Object.values(all)]) if (o && o.res) for (const k of RK) o["r_" + k] = o.res[k];
  const ROWS = [["Experience score", "score", "", f0, true], ...RK.map(k => [`${RES[k].name} score`, "r_" + k, "", f0, true]),
    [`${esc(app)}: its own processor`, "appcpu", "%", f1], [`${esc(app)}: its memory`, "appmem", " MB", f0], [`${esc(app)}: its graphics`, "appgpu", "%", f1],
    [`${esc(app)}: its disk reads`, "apppagein_h", " MB/h", f0], [`${esc(app)}: its network data`, "appnet_h", " MB/h", f1],
    ["Mac processor busy", "cpu", "%", f1], ["Mac memory in use (share of its RAM)", "mem", "%", f0], ["Swapped in (memory pushed to disk and back)", "swap_h", " MB/h", f0],
    ["Internet latency", "lat", " ms", f0], ["Power", "watts", " W", f1], ["Battery used per hour", "drain", "%", f1], ["Crashes per 100 hours of use", "crashrate", "", f1]];
  // The verdict names both versions plainly and lists what got worse and what got better, with numbers.
  const nMacs = n => n == null ? "? Macs" : `${n} Mac${n === 1 ? "" : "s"}`;
  const verdictBox = () => {
    if (!A || !B) return "";
    const moved = ROWS.filter(([, k]) => A[k] != null && B[k] != null).map(([label, k, unit, fmt, up]) => ({ label, j: judge(A[k], B[k], unit, fmt, up), unit, fmt }))
      .filter(x => x.j.big);
    const line = x => `<li>${x.label.replace(/ \(.*\)$/, "")}: ${x.fmt(x.j.a)}${x.unit} on the old, ${x.fmt(x.j.b)}${x.unit} on the new</li>`;
    const worse = moved.filter(x => x.j.bad), better = moved.filter(x => !x.j.bad);
    return `<div class="callout ${worse.length ? "bad-call" : "good-call"}">
      <p><b>New version: ${esc(app)} ${esc(newest)}</b> (on ${nMacs(macsOn[newest])}). <b>Old version: ${esc(prev)}</b> (on ${nMacs(macsOn[prev])}).
      ${worse.length ? `The new version is <b>worse on ${worse.length}</b> measure${worse.length === 1 ? "" : "s"} and better on ${better.length}.` : better.length ? `The new version is <b>no worse</b>, and better on ${better.length}.` : "<b>No measurable difference</b> between them."}</p>
      <div class="grid g2 tight">${worse.length ? `<div><b class="down">Worse on the new version</b><ul class="verdict-list">${worse.map(line).join("")}</ul></div>` : ""}${better.length ? `<div><b class="up">Better on the new version</b><ul class="verdict-list">${better.map(line).join("")}</ul></div>` : ""}</div>
      ${(macsOn[newest] || 0) < 3 ? `<p><b>Only ${nMacs(macsOn[newest])} on the new version so far,</b> so these differences may be ${macsOn[newest] === 1 ? "that Mac" : "those Macs"} and what they do, not the version. Wait for more Macs before judging it.</p>` : ""}
      <p class="muted">${same ? `Measured over the ${both.length} hours both versions were running, so time of day and workload match.` : "Measured over each version's whole period."} The full table is below.</p></div>`;
  };
  el.innerHTML = head + (versions.length < 2 ? `<p class="empty">${esc(app)} ran one version (${esc(newest || "–")}) all period. When a new version arrives, this compares the two within hours.</p>` : `
    ${verdictBox()}
    <div class="scroll"><table class="keep vtable">
      <thead><tr><th>Measure</th>${cols.map(v => `<th class="num">${esc(v || "unknown")}<span class="sub">${v === newest ? "new version" : v === prev ? "old version" : "older"}</span></th>`).join("")}<th class="num">Change<span class="sub">old → new</span></th></tr></thead>
      <tbody>
        <tr class="meta"><td>Macs on it</td>${cols.map(v => `<td class="num">${macsOn[v] ?? "–"}</td>`).join("")}<td></td></tr>
        <tr class="meta"><td>First seen</td>${cols.map(v => `<td class="num">${esc(when(first[v]))}</td>`).join("")}<td></td></tr>
        <tr class="meta"><td>Measured over</td>${cols.map(v => `<td class="num">${same && (v === newest || v === prev) ? `the ${both.length} hours both ran` : "its whole period"}</td>`).join("")}<td></td></tr>
        ${ROWS.map(([label, k, unit, fmt, up]) => `<tr><td>${label}<span class="sub">${up ? "higher is better" : "lower is better"}</span></td>${cols.map(v => { const x = colVal(v)[k]; return `<td class="num${v === newest ? " newest" : ""}">${x == null ? "–" : (k === "score" || k.startsWith("r_")) ? badge(x) : fmt(x) + unit}</td>`; }).join("")}${changeCell(A[k], B[k], unit, fmt, up)}</tr>`).join("")}
      </tbody></table></div>
    ${versions.length > cols.length ? `<p class="muted">${versions.length - cols.length} rarer version${versions.length - cols.length === 1 ? "" : "s"} not shown; the 5 on the most Macs are.</p>` : ""}
    <h3 style="margin-top:18px">Rollout</h3><p class="muted">Of the Macs that reported in each hour, the share on ${esc(app)} ${esc(newest)}. A dip is not a downgrade: it means Macs still on an older version were switched on that hour (often first thing in the morning), before they updated.</p><div class="adopt"></div>
    <h3 style="margin-top:18px">Over time, by version</h3>
    <div class="seg" style="margin:6px 0 10px">${Object.entries(IMPACT_METRICS).map(([k, v]) => `<button data-im="${k}" class="${k === m0 ? "on" : ""}">${v.name}</button>`).join("")}</div>
    <div class="vchart"></div>`);
  wire();
  if (versions.length < 2) return;
  const hs = [...new Set(hours.map(r => r.h))].sort(), T = h => new Date(h.replace(" ", "T") + ":00Z");
  lineChart($(".adopt", el), [{ name: newest, color: css("--accent"), unit: "%", points: hs.map(h => { const rs = hours.filter(r => r.h === h); const n = rs.reduce((a, r) => a + r.macs, 0); return [T(h), n ? rs.filter(r => r.version === newest).reduce((a, r) => a + r.macs, 0) / n * 100 : null]; }) }],
    { ...periodAxis(true), utc: true, height: 150, min: 0, max: 100, fmt: f0, gap: 3 * 3600000 });
  const pal = ["--bad", "--cpu", "--mem", "--lan", "--wifi"].map(css);
  const drawM = k => {
    const M = IMPACT_METRICS[k];
    lineChart($(".vchart", el), versions.slice(0, 5).map((v, i) => ({ name: v, color: pal[i], unit: M.unit, points: hours.filter(r => r.version === v).sort((a, b) => a.h.localeCompare(b.h)).map(r => [T(r.h), r[k]]) })),
      { ...periodAxis(true), utc: true, height: 200, min: 0, fmt: M.fmt, gap: 3 * 3600000, extra: t => { const v = versions.find(v => first[v] && Math.abs(new Date(first[v]) - t) < 3600000); return v ? `<div><b>${esc(v)}</b> first seen</div>` : ""; } });
  };
  drawM(m0);
  el.querySelectorAll("[data-im]").forEach(b => b.onclick = () => { impactPick[key] = b.dataset.im; el.querySelectorAll("[data-im]").forEach(x => x.classList.toggle("on", x === b)); drawM(b.dataset.im); });
}

// ---------------- Macs ----------------
// How a Mac was connected in its latest report: Wi-Fi (with signal), cable, or a phone's hotspot, and any VPN.
// The Wi-Fi network's name (SSID) is never sent, by design.
function connCell(r) {
  const on = r.last_seen && Date.now() - new Date(r.last_seen) < 30 * 60000;
  const seen = on ? `<span class="good">Online now</span>` : `<span class="muted">Last seen ${esc(ago(r.last_seen))}</span>`;
  const l = r.link_now, rs = r.rssi_now == null ? null : num(r.rssi_now);
  const what = l === "hotspot" ? `<b class="warn">Phone hotspot</b>` : l === "wifi" ? `<b>Wi-Fi</b> <span class="${rs != null && rs < -70 ? "warn" : ""}">${rs != null ? `${f0(rs)} dBm${rs < -70 ? " weak" : ""}` : ""}</span>` : l === "ethernet" ? `<b>Cable</b>` : l ? `<b>${esc(l)}</b>` : `<span class="muted">Unknown</span>`;
  const extra = [r.vpn_now ? `via ${esc(r.vpn_now)}` : "", num(r.hotspot_pct) >= 10 && l !== "hotspot" ? `hotspot ${f0(num(r.hotspot_pct))}% of the time` : ""].filter(Boolean).join(" · ");
  return `${what}<span class="sub">${seen}${extra ? ` · ${extra}` : ""}</span>`;
}
async function macsView(filter = "") {
  const { macs } = await careData();
  const f = filter.toLowerCase(), squashed = f.replace(/[\s-]/g, "");
  const rows = f ? macs.filter(m => [m.person, m.serial, m.office, m.department, m.model].some(x => String(x || "").toLowerCase().includes(f))
    || (squashed.length >= 4 && String(m.serial || "").toLowerCase().includes(squashed))) : macs;
  view().innerHTML = pageHead(`Investigate a person ${count(rows.length)}`, `Someone says their Mac is slow? Find them here and open their Mac's page for a diagnosis: what is wrong, since when, and what to do.`) +
    `<div class="card caller"><label for="mf">Who is calling?</label>
      ${explain(`Every Mac that reported ${periodText()}, worst score first. Type to narrow it down: the person's name, their Mac's serial number, the <b>support code</b>, an office, a department or a model. Click a row for that Mac's page: its score over time, what slowed it (memory, processor, heat, Wi-Fi, office network, internet, name lookups), the apps and security tools that cost it most, crashes, battery and disk, and a plain-English diagnosis with the next step.`,
        `The support code is for companies that report without names: the person reads it out from System Sentinel's About window (for example "ANON 1A2B 3C4D 5E6F 7A8B"), and you type it here, with or without spaces. Score: 100 is no time lost; the columns show which part held them back, so you know before you call whether it is the Mac, the network or an app.`)}<input id="mf" type="search" autocomplete="off" placeholder="Name, serial, support code, office or model" value="${esc(filter)}"></div><div class="card"><div id="mt"></div></div>`;
  $("#mf").oninput = e => { clearTimeout(macsView.t); macsView.t = setTimeout(() => macsView(e.target.value).then(() => { const i = $("#mf"); i.focus(); i.setSelectionRange(i.value.length, i.value.length); }), 200); };
  table($("#mt"), rows, [
    { key: "person", label: "Person", fmt: r => `<span class="pc">${avatar(r.person)}<span><b>${esc(r.person)}</b><span class="sub">${esc(r.serial)}</span></span></span>` },
    { key: state.by, label: GW() },
    { key: "model", label: "Mac", fmt: r => `${esc(r.chip)}<span class="sub">${f0(r.memgb)} GB · macOS ${esc(r.macos)}</span>`, sort: r => r.memgb },
    { key: "score", label: "Score", num: true, fmt: r => `${badge(r.score)}${r.delta != null && Math.abs(r.delta) >= 3 ? ` <span class="${r.delta > 0 ? "up" : "down"}">${r.delta > 0 ? "▲" : "▼"}${f0(Math.abs(r.delta))}</span>` : ""}` },
    { key: "rnet", label: "Network", num: true, sort: r => r.res.net, fmt: r => badge(r.res.net) },
    { key: "link_now", label: "Connection", sort: r => r.link_now || "", fmt: r => connCell(r) },
    { key: "rmem", label: "Memory", num: true, sort: r => r.res.mem, fmt: r => badge(r.res.mem) },
    { key: "rcpu", label: "Processor", num: true, sort: r => r.res.cpu, fmt: r => badge(r.res.cpu) },
    { key: "free_gb", label: "Free disk", num: true, fmt: r => badge(r.res.disk, `${f0(r.free_gb)} GB`) },
    { key: "fs", label: "Findings", sort: r => r.prio, fmt: r => `<span class="fpills">${r.fs.filter(x => x.sev >= 2).slice(0, 2).map(sevPill).join("") || `<span class="muted">None</span>`}</span>` },
    { key: "battery", label: "Battery", num: true, fmt: r => r.battery == null ? "–" : `<span class="${r.battery < 80 ? "warn" : ""}">${f0(r.battery)}%</span>` },
    { key: "crashes", label: "Crashes", num: true, fmt: r => (r.crashes ? `<span class="bad">${f0(r.crashes)}</span>` : "0") },
    { key: "last_seen", label: "Last seen", fmt: r => esc(ago(r.last_seen)), sort: r => r.last_seen },
  ], { sort: "score", dir: 1, click: openMac });
}

// Small charts, one a folder: its size at each scan, the size now and the change over the period.
function foldTiles(scans, kind, n) {
  const last = scans[scans.length - 1]?.[kind] || {};
  const keys = Object.keys(last).filter(k => num(last[k]) >= 0.05).sort((a, b) => num(last[b]) - num(last[a])).slice(0, n);
  return keys.map(k => {
    const first = scans.find(x => x[kind][k] != null)?.[kind][k];
    const d = scans.length > 1 && first != null ? num(last[k]) - num(first) : null;
    const cls = d == null || Math.abs(d) < 0.5 ? "" : kind === "recoverable" ? (d > 0 ? "warn" : "good") : d >= 5 ? "bad" : d > 0 ? "warn" : "good";
    const chg = d == null ? "" : Math.abs(d) < 0.05 ? "no change" : `${d > 0 ? "+" : "\u2212"}${f1(Math.abs(d))} GB`;
    return `<div class="fold"><div class="fold-head"><span>${esc(folder(k))}</span><b>${f1(num(last[k]))} GB</b>${chg ? `<em class="${cls}">${chg}</em>` : ""}</div><div data-fold="${kind}:${esc(k)}"></div></div>`;
  }).join("");
}

async function macView(serial) {
  const [j, care] = await Promise.all([api("device", { serial }), orElse(careData(), { macs: [], ctx: {} })]);
  const macs = care.macs;
  const i = j.info[0] || {};
  if (!i.last_seen) { view().innerHTML = pageHead(esc(serial), "No reports from this Mac in the period.", `<a href="#macs">All Macs</a>`) + ndMacSlot(); ndFillMac(serial); return; }
  const lc = o => (o ? Object.fromEntries(Object.entries(o).map(([k, v]) => [k.toLowerCase(), v])) : null);
  const dev = lc(JSON.parse(i.device || "{}")), sto = lc(JSON.parse(i.storage || "{}")), scan = lc(i.scan ? JSON.parse(i.scan) : null);
  const diskTotal = num(sto.totalgb) || num(dev.diskgb) || null;
  // Every scan in the period, oldest first: {t, folders: {name: GB}, recoverable: {name: GB}}.
  const scans = (j.scans || []).map(r => ({ t: new Date(r.t), folders: lc(JSON.parse(r.folders || "{}")) || {}, recoverable: lc(JSON.parse(r.recoverable || "{}")) || {} }));
  if (scan && !scans.length) scans.push({ t: new Date(scan.at), folders: scan.folders || {}, recoverable: Object.fromEntries(Object.entries(scan.recoverable || {}).map(([k, v]) => [k, v?.gb])) });
  const me = macs.find(m => m.serial === serial);
  const parts = Object.fromEntries(CK.map(k => [k, num(i["p_" + k])]));
  const score = num(i.score);
  const res = { ...Object.fromEntries(RK.map(k => [k, resScore(parts, k)])), disk: diskScore(num(sto.freegb), num(sto.totalgb) || num(dev.diskgb), num(sto.daysuntilfull)) };
  const tl = j.timeline.map(r => ({ ...r, t: new Date(r.t) }));
  const S = (k, f = num) => tl.map(r => [r.t, f(r[k])]);
  let change = "";
  if (me?.beforeParts) {
    const d = CK.map(k => [k, (parts[k] || 0) - (me.beforeParts[k] || 0)]).sort((a, b) => Math.abs(b[1]) - Math.abs(a[1]))[0];
    if (Math.abs(me.delta) >= 3) change = `${me.delta < 0 ? `Down <b class="down">${f0(-me.delta)}</b>` : `Up <b class="up">${f0(me.delta)}</b>`} on the period before, mostly ${CAUSES[d[0]].name.toLowerCase()} (${d[1] > 0 ? "+" : ""}${f1(d[1])} points lost).`;
    else change = "About the same as the period before.";
  }
  const top = CK.reduce((a, k) => (parts[k] > (parts[a] || 0) ? k : a), CK[0]);
  const bat = i.battery == null ? null : num(i.battery), cycles = i.cycles == null ? null : num(i.cycles);
  // Why it scores what it scores: each part, in plain words, with the numbers behind it.
  const M = me || {}, aw = Math.max(num(M.awake_min) || 0, 1);
  const lostOf = k => RES[k].parts.reduce((a, p) => a + (parts[p] || 0), 0);
  const lname = n => n.toLowerCase().replace("wi-fi", "Wi-Fi").replace("zscaler", "Zscaler");
  const cap = t => t.charAt(0).toUpperCase() + t.slice(1);
  const pts = v => v >= 0.5 ? `Costs <b>${f1(v)}</b> point${f1(v) === "1.0" ? "" : "s"} a report.` : "Costs nothing.";
  const netBits = [], biggestNet = RES.net.parts.reduce((a, p) => ((parts[p] || 0) > (parts[a] || 0) ? p : a), "net");
  if (M.lat != null) netBits.push(`internet round trip <b>${f0(M.lat)} ms</b>${M.loss >= 0.5 ? `, ${f1(M.loss)}% lost` : ""}`);
  if (M.lan != null) netBits.push(`router <b>${f0(M.lan)} ms</b>`);
  if (M.rssi != null) netBits.push(`Wi-Fi <b>${f0(M.rssi)} dBm</b>${M.weak_pct >= 5 ? `, weak ${f0(M.weak_pct)}% of the time` : ""}`);
  if (M.dnsfail) netBits.push(`<b>${f0(M.dnsfail)}</b> failed name lookups`);
  const swapH = M.swapin_mb != null ? M.swapin_mb / (aw / 60) : null, pressPct = M.crit_min != null ? M.crit_min / aw * 100 : null;
  const freePct = diskTotal && sto.freegb != null ? num(sto.freegb) / diskTotal * 100 : null;
  const why = [
    ["Network", res.net, `${lostOf("net") >= 0.5 ? `Mostly ${lname(CAUSES[biggestNet].name)}. ` : ""}${netBits.length ? cap(netBits.join(", ")) + "." : ""} ${pts(lostOf("net"))}`],
    ["Memory", res.mem, `${M.mem_used != null ? `<b>${f0(M.mem_used)}%</b> full on average` : ""}${pressPct != null ? `, under pressure <b>${f0(pressPct)}%</b> of the time` : ""}${swapH != null ? `, <b>${f0(swapH)} MB</b> an hour read back from swap` : ""}${num(dev.memorygb) <= 8 ? ` on only ${f0(dev.memorygb)} GB` : ""}. ${pts(lostOf("mem"))}`],
    ["Processor", res.cpu, `${M.cpu_avg != null ? `<b>${f0(M.cpu_avg)}%</b> busy on average` : ""}${M.cpu_p95 != null ? `, <b>${f0(M.cpu_p95)}%</b> at its busiest` : ""}${M.hot_min >= 1 ? `, hot for <b>${f0(M.hot_min)} min</b>` : ""}. ${pts(lostOf("cpu"))}`],
    ["Storage", res.disk, sto.freegb == null ? "No storage reading yet." : `<b>${f0(sto.freegb)} GB</b> free of ${f0(diskTotal)} GB (${f0(freePct)}%). ${sto.daysuntilfull != null ? `At this rate it is full in <b>${f0(sto.daysuntilfull)} days</b>.` : "Not filling up."}${res.disk >= 85 ? "" : " Under about 10% free, macOS slows down."}`],
    ["Battery", bat == null ? null : bat >= 80 ? 90 : bat >= 70 ? 75 : 50, bat == null ? "No battery reading (a desktop, or not reported yet)." : `Holds <b>${f0(bat)}%</b> of its charge when new${cycles != null ? `, <b>${f0(cycles)}</b> charge cycles` : ""}. ${bat >= 80 ? "Healthy." : bat >= 70 ? "Wearing: plan a battery service." : "Worn out: replace the battery."}`, bat == null ? "–" : `${f0(bat)}%`],
  ];
  const lostAll = CK.map(k => [k, parts[k] || 0]).filter(([, v]) => v >= 0.5).sort((a, b) => b[1] - a[1]);
  const headline = score == null ? "" : lostAll.length
    ? `Out of 100, it loses <b>${f0(100 - score)}</b> points on average: ${lostAll.map(([k, v]) => `${lname(CAUSES[k].name)} <b>${f1(v)}</b>`).join(", ")}.`
    : "Nothing got in the way: it keeps all 100 points.";
  // The facts, each coloured by how it stands.
  const yr = chipYear(dev.chip), age = yr ? new Date().getFullYear() - yr : null;
  const major = v => parseInt(String(v || "").split(".")[0]) || 0;
  const verCmp = (a, b) => { const x = String(a || "").split(".").map(Number), y = String(b || "").split(".").map(Number); for (let k = 0; k < 3; k++) { if ((x[k] || 0) !== (y[k] || 0)) return (x[k] || 0) - (y[k] || 0); } return 0; };
  const newestOS = Math.max(0, ...macs.map(m => major(m.macos))), newestApp = macs.map(m => m.app).filter(Boolean).sort(verCmp).pop();
  const osBehind = newestOS && major(dev.macos) ? newestOS - major(dev.macos) : 0, appOld = newestApp && dev.app && verCmp(dev.app, newestApp) < 0;
  const seenH = (Date.now() - new Date(i.last_seen)) / 3600000;
  const worst = (...c) => c.includes("bad") ? "bad" : c.includes("warn") ? "warn" : "good";
  const facts = [
    [age == null ? "" : age >= 5 ? "bad" : age >= 4 ? "warn" : "good", esc(dev.chip), `${esc(macType(dev.model, dev.chip).name)}${yr ? ` · chip from ${yr}${age >= 4 ? `, ${age} years old` : ""}` : ""}`],
    [num(dev.memorygb) <= 8 ? worst(scoreClass(res.mem), "warn") : scoreClass(res.mem), `${f0(dev.memorygb)} GB memory`, `${f0(dev.diskgb)} GB disk${num(dev.memorygb) <= 8 ? " · little headroom" : ""}`],
    [worst(osBehind >= 2 ? "bad" : osBehind === 1 ? "warn" : "good", appOld ? "warn" : "good"), `macOS ${esc(dev.macos)}${osBehind ? ` · ${osBehind} behind` : ""}`, `System Sentinel ${esc(dev.app)}${appOld ? ` · ${esc(newestApp)} is out` : ""}`],
    [scoreClass(res.disk), `${f0(sto.freegb)} GB free`, sto.daysuntilfull != null ? `full in ${f0(sto.daysuntilfull)} days` : "not filling up"],
    [bat == null ? "" : worst(bat >= 80 ? "good" : bat >= 70 ? "warn" : "bad", cycles >= 1000 ? "warn" : "good"), `Battery ${bat == null ? "–" : f0(bat) + "%"}`, cycles == null ? "" : `${f0(cycles)} cycles${cycles >= 1000 ? " · past Apple's 1,000" : ""}`],
    [seenH < 24 ? "good" : seenH < 24 * 7 ? "warn" : "bad", `Last seen ${esc(ago(i.last_seen))}`, esc(when(i.last_seen))],
  ];
  view().innerHTML = `
    <div class="card"><div class="profile">
      <div class="id">${avatar(i.person, true)}<div><h1>${esc(i.person)}</h1><p>${esc(serial)} · ${esc(i.office)} · ${esc(i.department)}</p></div></div>
      <div class="score-head">${ring(score, 96)}<div><h3>Experience score ${f0(score)}</h3><p>${headline}</p></div></div>
      <button class="pdf-mac" data-pdf="mac">Export to PDF</button>
    </div>
      <div class="score-why">${why.map(([name, sc, txt, label]) => `<div class="${scoreClass(sc)}"><div class="sw-h"><b>${name}</b>${badge(sc, label)}</div><p>${txt}</p></div>`).join("")}</div>
      <div class="facts">${facts.map(([c, b, sub]) => `<div class="${c}"><b>${b}</b>${sub}</div>`).join("")}</div></div>
    ${slowdownCard(j, me, tl)}
    <div class="card timeline">${cardHead("Over time", `Every measurement for ${periodText()}, ${state.days > 2 ? "one point an hour" : "one point every 10 minutes"}. Gaps are when the Mac was asleep or off. Hover any chart for the exact values.`, periodSeg())}
      <div class="tl-kpis">${[["Experience", avgOf(tl.map(r => num(r.score))), f0, ""], ["Processor", avgOf(tl.map(r => num(r.cpu))), f0, "%"], ["Graphics", avgOf(tl.map(r => num(r.gpu))), f0, "%"], ["Memory used", avgOf(tl.map(r => num(r.mem))), f0, "%"],
        ["Storage used", diskTotal ? diskTotal - num(sto.freegb) : null, f0, " GB"], ["Power draw", avgOf(tl.map(r => num(r.watts))), f1, " W"], ["Internet delay", avgOf(tl.map(r => num(r.lat))), f0, " ms"], ["Wi-Fi signal", avgOf(tl.map(r => num(r.rssi))), f0, " dBm"]]
        .map(([l, v, f, u]) => `<div><span>${l}</span><b>${v == null || isNaN(v) ? "–" : f(v) + u}</b><small>${l === "Storage used" ? (diskTotal ? `of ${f0(diskTotal)} GB, ${f0(num(sto.freegb))} GB free` : "now") : l === "Experience" ? "average score" : "average"}</small></div>`).join("")}</div>
      <div class="tl-grid">
        ${[["c-score", "Experience score", "100 means nothing got in the way. Hover for the main cause at each point."],
           ["c-cpu", "Processor", "How busy the processor was: average and peak, in percent."],
           ["c-gpu", "Graphics (GPU)", "How busy the graphics processor was, in percent."],
           ["c-mem", "Memory used", "How full memory was, in percent. Near 100% all the time means it needs more memory."],
           ["c-disk", "Storage", "Space used and free, in GB. A rising used line means the disk is filling up."],
           ["c-bat", "Battery and power", "Battery charge in percent and power draw in watts. A steep fall on battery means a heavy app."],
           ["c-net", "Network delay", "Round trip to the router and to the internet, in milliseconds. A gap between them is the internet path or Zscaler."],
           ["c-wifi", "Wi-Fi signal", "Signal strength in dBm. Closer to 0 is better; under -70 is weak."],
           ["c-swap", "Memory swapping", "MB a report swapped back in from disk. Spikes are when the Mac stalls for lack of memory."]]
          .map(([id, h, t]) => `<div class="tl-chart"><h3>${h}</h3><p>${t}</p><div id="${id}"></div></div>`).join("")}
      </div></div>
    ${diagnosisCard(me, care.ctx, macs, j, tl, serial)}
    ${ndMacSlot()}
    <div class="card">${cardHead(`Why it scores ${f0(score)}`, "Average points lost per 2-minute report, by cause.")}${causeBar(parts)}
      <div class="callout">${parts[top] > 1 ? `<b>${CAUSES[top].name}</b>: ${CAUSES[top].what}` : "Nothing is costing this Mac much."} ${change}</div></div>
    ${macSecurityCard(me)}
    ${macProcessCard(j, me)}
    <div class="card">${cardHead("Apps", "Apps doing noticeable work on this Mac.")}<div id="apps"></div></div>
    <div class="grid g2">
      <div class="card">${cardHead("Crashes", "Apps that crashed, and macOS closing apps for lack of memory.")}<div id="crashes"></div></div>
      <div class="card">${cardHead("Time away", "When reports stopped and why.")}<div id="away"></div></div>
    </div>
    ${scan ? `<div class="card">${cardHead("Storage scan, each folder over time", `${scans.length > 1 ? `${scans.length} scans in ${periodText()}, the latest` : "One scan in this period,"} ${esc(when(scan.at))}${scan.fulldiskaccess ? "" : ", without Full Disk Access, so some folders are missing"}. ${num(scan.localsnapshots) ? `${f0(num(scan.localsnapshots))} local Time Machine snapshots.` : ""}`)}
      ${explain("Each chart is one folder's size at each scan (the Mac scans every few hours). The figure is its size now; the change is since the first scan in the period.", "A folder that keeps growing is what fills the disk: Docker images, Xcode build files and Downloads are the usual ones. The ones that could be cleaned up show what the person could get back today.")}
      <h3>Biggest folders</h3><div class="folds">${foldTiles(scans, "folders", 12)}</div>
      <h3>Could be cleaned up</h3><div class="folds">${foldTiles(scans, "recoverable", 8) || `<p class="empty">Nothing.</p>`}</div></div>` : ""}`;
  wireDiagnosis(); wireSlowdown(); ndFillMac(serial);
  const C = n => css(n);
  const H = 170;
  // Each chart spans the period picked, in real time: gaps are when the Mac was asleep or off.
  const AX = periodAxis(true, state.days, true);
  lineChart($("#c-score"), [{ name: "Score", color: C("--accent"), points: S("score") }], { ...AX, min: 0, max: 100, fmt: f0, height: H,
    extra: t => { const r = tl.find(r => +r.t === t); if (!r) return ""; const c = topCause(r); return c ? `<div>Main cause: ${causeTag(c)}</div>` : ""; } });
  lineChart($("#c-cpu"), [{ name: "Average", color: C("--cpu"), unit: "%", points: S("cpu") }, { name: "Peak", color: C("--heat"), unit: "%", points: S("cpumax") }], { ...AX, min: 0, max: 100, fmt: f0, height: H });
  lineChart($("#c-gpu"), [{ name: "Graphics", color: C("--lan"), unit: "%", points: S("gpu") }], { ...AX, min: 0, max: 100, fmt: f0, height: H });
  lineChart($("#c-mem"), [{ name: "Memory used", color: C("--mem"), unit: "%", points: S("mem") }], { ...AX, min: 0, max: 100, fmt: f0, height: H });
  lineChart($("#c-swap"), [{ name: "Swapped in", color: C("--bad"), unit: " MB", points: S("swapin") }], { ...AX, min: 0, fmt: f0, height: H });
  lineChart($("#c-disk"), [...(diskTotal ? [{ name: "Used", color: C("--heat"), unit: " GB", points: S("free_gb").map(([t, v]) => [t, v == null || isNaN(v) ? null : diskTotal - v]) }] : []),
    { name: "Free", color: C("--good"), unit: " GB", points: S("free_gb") }], { ...AX, min: 0, max: diskTotal || undefined, fmt: f0, height: H });
  view().querySelectorAll("[data-fold]").forEach(el => {
    const [kind, k] = el.dataset.fold.split(":");
    const pts = scans.map(x => [x.t, num(x[kind][k])]).filter(p => p[1] != null && !isNaN(p[1]));
    lineChart(el, [{ name: folder(k), color: C(kind === "folders" ? "--accent" : "--good"), unit: " GB", points: pts }], { ...AX, min: 0, fmt: f0, height: 96, compact: false, gap: 4 * 86400000 });
  });
  lineChart($("#c-bat"), [{ name: "Battery", color: C("--good"), unit: "%", points: S("battery") }, { name: "Power", color: C("--heat"), unit: " W", points: S("watts") }], { ...AX, min: 0, fmt: f0, height: H });
  lineChart($("#c-net"), [{ name: "Internet", color: C("--net"), unit: " ms", points: S("lat") }, { name: "Router", color: C("--lan"), unit: " ms", points: S("lan") }], { ...AX, min: 0, fmt: f0, height: H,
    extra: t => { const r = tl.find(r => +r.t === t); return r ? `<div>${esc(r.link === "wifi" ? "Wi-Fi" : r.link || "")}${r.vpn ? " via " + esc(r.vpn) : ""}${num(r.loss) ? `, ${f1(num(r.loss))}% loss` : ""}</div>` : ""; } });
  lineChart($("#c-wifi"), [{ name: "Signal", color: C("--wifi"), unit: " dBm", points: S("rssi") }], { ...AX, fmt: f0, height: H,
    extra: t => { const r = tl.find(r => +r.t === t); return r && num(r.down) ? `<div>Download ${f0(num(r.down))} Mbps</div>` : ""; } });
  if ($("#c-starts")) lineChart($("#c-starts"), [{ name: "Started a second", color: C("--heat"), unit: "/s", points: S("starts") }, { name: "Kernel", color: C("--cpu"), unit: "%", points: S("kernel") }], { ...AX, min: 0, fmt: f0, height: 170 });
  table($("#apps"), j.apps.map(r => ({ ...r, reports: num(r.reports), cpu: num(r.cpu), cpumax: num(r.cpumax), mem: num(r.mem), pagein: num(r.pagein), score: num(r.score) })), [
    { key: "name", label: "App", fmt: r => `<b>${esc(r.name)}</b><span class="sub">${esc(r.version || "")}</span>` },
    { key: "reports", label: "Time busy", num: true, fmt: r => `${f0(r.reports * 2)} min` },
    { key: "cpu", label: "Processor", num: true, fmt: r => `${f1(r.cpu)}%` }, { key: "cpumax", label: "Peak", num: true, fmt: r => `${f0(r.cpumax)}%` },
    { key: "mem", label: "Memory (most)", num: true, fmt: r => mb(r.mem) },
    { key: "pagein", label: "Disk reads", num: true, fmt: r => mb(r.pagein) },
    { key: "score", label: "Score while running", num: true, fmt: r => badge(r.score) },
  ], { sort: "reports", dir: -1 });
  table($("#crashes"), j.crashes.map(r => ({ ...r, n: num(r.n) })), [
    { key: "name", label: "What", fmt: r => `<b>${esc(r.name)}</b><span class="sub">${esc(r.version)}</span>` }, { key: "n", label: "Times", num: true },
    { key: "last", label: "Last", fmt: r => esc(when(r.last)), sort: r => r.last }], { sort: "n", dir: -1 });
  const reasons = { locked: "Locked", displayOff: "Display off", asleep: "Asleep", otherUser: "Someone else logged in", notRunning: "App not running" };
  table($("#away"), j.away.map(r => ({ ...r, mins: (new Date(r.back) - new Date(r.since)) / 60000 })), [
    { key: "since", label: "From", fmt: r => esc(when(r.since)), sort: r => r.since }, { key: "back", label: "Back", fmt: r => esc(when(r.back)) },
    { key: "mins", label: "For", num: true, fmt: r => r.mins >= 90 ? `${f1(r.mins / 60)} h` : `${f0(r.mins)} min` },
    { key: "reason", label: "Why", fmt: r => esc(reasons[r.reason] || r.reason) }], { sort: "since", dir: -1, limit: 12 });
}

function aboutView() {
  const from = { mem: "Minutes at critical memory pressure, data swapped back in from disk.", cpu: "Processor above 85% (the busiest 5% of the time).", heat: "Minutes the Mac throttled itself hot.",
    wifi: "Wi-Fi signal weaker than -70 dBm.", lan: "Time and loss between the Mac and its router.", net: "Latency beyond the router over 80 ms, packet loss, under 2 Mbps.", dns: "Failed or slow name lookups." };
  const max = { mem: 40, cpu: 20, heat: 10, wifi: 20, lan: 25, net: 35, dns: 15 };
  view().innerHTML = pageHead("How the score works", "Every 2 minutes each Mac in use sends a short report. Each report starts on 100 and loses points for what got in the way, so a low score always says why.") + `
    <div class="card">${cardHead("Causes", "The points each cause can take from one report.")}
      <div class="cause-grid">${CK.map(k => `<div><span class="max">up to ${max[k]}</span>${causeTag(k)}<p><b style="color:var(--text)">Counted from:</b> ${from[k]}</p><p>${CAUSES[k].what}</p></div>`).join("")}</div></div>
    <div class="card">${cardHead("Resource scores", "The overall score split by resource, so you can see which part of the Mac is the problem. The Mac app shows the same scores.")}
      <div class="cause-grid">
        ${RK.map(k => `<div><span class="max">0 at ${RES[k].max} points lost</span><span class="cause"><i style="background:var(${RES[k].color})"></i>${RES[k].name}</span><p>${RES[k].parts.map(p => CAUSES[p].name).join(", ")}. ${RES[k].what}</p></div>`).join("")}
        <div><span class="cause"><i style="background:var(--lan)"></i>Storage</span><p>Free space: 2% free scores 0, 20% or more scores 100. Capped at 50 if the disk will be full within 30 days.</p></div>
        <div><span class="cause"><i style="background:var(--accent)"></i>Overall</span><p>100 minus every point lost. 85 and up is good, 70 to 84 needs a look, under 70 is struggling.</p></div>
      </div></div>
    <div class="card">${cardHead("Privacy")}<p>Nothing is sent while a Mac is locked, asleep, has its display off or someone else is logged in; the next report says where it was. No file names, web addresses, window titles, messages or keystrokes are ever sent.</p></div>`;
}

// ---------------- routing ----------------
async function route(quiet = false) {
  const seq = ++routeSeq;
  DRILL.clear();   // the drill-downs of the page being left: drawn again with the new page
  const h = location.hash.slice(1) || "overview";
  document.querySelectorAll("#tabs a").forEach(a => a.classList.toggle("on", a.getAttribute("href") === "#" + h.split("/")[0] || (h.startsWith("mac/") && a.getAttribute("href") === "#macs")));
  // A group lights up, and names the page, when one of its pages is open.
  document.querySelectorAll("#tabs .tg").forEach(g => {
    const on = g.querySelector(".tg-body a.on"), btn = g.querySelector(".tg-btn");
    g.classList.toggle("on", !!on); g.classList.remove("open"); btn.setAttribute("aria-expanded", "false");
    btn.firstChild.textContent = (btn.dataset.name || (btn.dataset.name = btn.firstChild.textContent.trim())) + (on ? `: ${on.textContent}` : "") + " ";
  });
  if (!quiet) view().innerHTML = loader();
  try {
    if (h === "overview") await overview();
    else if (h === "issues") await issuesView();
    else if (h === "calls") await callsView();
    else if (h === "urgent") await urgentView();
    else if (h === "processes") await processesView();
    else if (h === "security") await securityView();
    else if (h === "power") await powerView();
    else if (h === "hardware") await hardwareView();
    else if (h === "refresh") await refreshView();
    else if (h === "insights") await insightsView();
    else if (h === "heat") await heatView();
    else if (h === "network") await networkView();
    else if (h === "apps" || h.startsWith("apps/")) { const t = h.split("/")[1]; if (["usage", "resources", "versions", "crashes"].includes(t)) appsTab = t; await appsView(); }
    else if (h === "macs") await macsView();
    else if (h === "about") aboutView();
    else if (h.startsWith("mac/")) await macView(h.slice(4));
    else if (h === "netdiag") await netdiagView();
    else if (h === "isp") await ispView();
    else if (h === "people") await peopleView();
    else if (h.startsWith("netdiag/")) await netdiagOne(...h.split("/").slice(1, 3));
    else await overview();
    if (seq !== routeSeq) return;
    polish();
    warmUp();
  } catch (e) {
    if (seq !== routeSeq || quietErr(e)) return;
    view().innerHTML = `<p class="error">Could not load this page: ${esc(e.message)}</p>`;
  }
}

function setWho(name) {
  // The address can be long: show an initial and "Account"; the menu shows the whole address.
  $("#who").innerHTML = `<span class="short" aria-hidden="true">${esc(name.slice(0, 1).toUpperCase())}</span><span class="full">Account</span><span class="caret" aria-hidden="true">▾</span>`;
  $("#who").title = name;
  $("#whofull").innerHTML = `<span>Signed in as</span><b>${esc(name)}</b>`;
}

function alertBar(msg) {
  let b = document.getElementById("bar");
  if (!b) { b = document.createElement("div"); b.id = "bar"; b.className = "alertbar"; document.body.prepend(b); }
  b.textContent = msg; b.hidden = false;
  clearTimeout(alertBar.t); alertBar.t = setTimeout(() => { b.hidden = true; }, 6000);
}

// A promise nobody waited for (a button's redraw, a chart filled in later): say what failed instead of
// failing silently, except for pages left or sessions ended.
addEventListener("unhandledrejection", e => {
  const err = e.reason;
  e.preventDefault();
  if (quietErr(err) || err?.name === "NotAllowedError" || err?.name === "AbortError") return;
  alertBar(`Could not load: ${err?.message || err}`);
});

async function start() {
  try { config = await (await fetch("config.json", { cache: "no-store" })).json(); }
  catch { view().innerHTML = `<p class="error">The console is not set up yet: config.json is missing. Run metrics/setup-aws.sh.</p>`; return; }
  try {
    const d = +localStorage.getItem("days"), b = localStorage.getItem("by");
    if (PERIODS.some(([x]) => x === d)) state.days = d;
    if (b === "office" || b === "department") state.by = b;
  } catch { }
  idb.prune();
  $("#days").value = state.days; $("#by").value = state.by;
  $("#days").onchange = e => setDays(+e.target.value);
  $("#by").onchange = e => { state.by = e.target.value; try { localStorage.setItem("by", state.by); } catch { } route(); };
  $("#search").onchange = e => {
    const v = e.target.value.trim(), code = v.replace(/[\s-]/g, "").toUpperCase();
    const m = /^ANON[0-9A-F]{16}$/.test(code) ? [, code] : v.match(/([A-Z0-9]{6,20})\s*$/);
    if (m) { location.hash = `#mac/${m[1]}`; e.target.value = ""; } else if (v) { macsView(v); }
  };
  $("#passkey").onclick = e => { e.preventDefault(); e.target.closest("details").open = false;
    addPasskey().then(() => alertBar("Passkey added. Next time, sign in with it."), err => err.name === "NotAllowedError" || alertBar(err.message)); };
  $('a[href="#people"]').onclick = e => { e.target.closest("details").open = false; };
  $("#signout").onclick = async e => { e.preventDefault(); e.target.closest("details").open = false; routeSeq++; await auth("logout", {}).catch(() => { }); me = null; state.cache.clear(); await idb.clear(); signInPage(); };
  // Any table cell holding a sentence wraps instead of running past the card, on every page and
  // however the table was drawn. Short cells (names, numbers, pills) keep to one line.
  let wrapQ = 0;
  new MutationObserver(() => { if (!wrapQ) wrapQ = requestAnimationFrame(() => { wrapQ = 0;
    document.querySelectorAll("td:not(.wrap)").forEach(td => { if (td.textContent.trim().length > 48) td.classList.add("wrap"); }); }); })
    .observe(document.body, { childList: true, subtree: true });
  addEventListener("hashchange", () => { if (config.local || (me && !document.body.classList.contains("signed-out"))) route(); });
  if (config.local) { setWho("Local preview"); return route(); }
  try { if (await ensureSignedIn()) signedIn(); } catch (e) { signInPage(e.message); }
}
// After every script has run (estate.js, report.js and netdiag.js load after this one).
if (document.readyState === "loading") addEventListener("DOMContentLoaded", start); else start();
