"use strict";
// System Sentinel Fleet: "Diagnose my network" checks. A person (or their AI assistant, at their
// request) runs a check on their Mac: Light watches each app's connections, Full adds a headers-only
// packet capture. The Mac uploads it to netdiag/SERIAL/STAMP/ and it shows here: a list across the
// fleet, one check in full (what it found, the whole report, downloads), and a card on the Mac's page.
// Loaded after app.js; uses its helpers only when a view runs.

const ND_KIND = { noAnswer: "No answer", reset: "Reset", refused: "Refused", slow: "Slow", retransmits: "Data sent again", dns: "Name lookup failed",
  unreachable: "Unreachable", timeout: "Timed out", lossy: "Packets lost" };
const ND_BAD = new Set(["noAnswer", "reset", "refused", "unreachable", "dns", "timeout"]);
const ndKind = k => ND_KIND[k] || (k ? String(k).replace(/([a-z])([A-Z])/g, "$1 $2").replace(/^./, c => c.toUpperCase()) : "");
const ndKindPill = k => k ? `<span class="pill ${ND_BAD.has(k) ? "bad" : "warn"}">${esc(ndKind(k))}</span>` : `<span class="pill good">Nothing wrong</span>`;
const ndFlavour = f => f === "full" ? "Full" : f === "light" ? "Light" : "–";
const ndSource = s => s === "assistant" ? "AI assistant" : s === "app" ? "The person" : "–";
const ndWho = r => r.person || r.mac_name || r.serial;
const ndHref = r => `#netdiag/${encodeURIComponent(r.serial)}/${encodeURIComponent(r.stamp)}`;
const ndSize = b => b == null ? "" : b >= 1048576 ? `${f1(b / 1048576)} MB` : `${f0(Math.max(1, b / 1024))} KB`;

// A link that downloads the report or the capture: asked for when clicked, so it is never stale
// (the API signs it for 5 minutes; answers kept in the browser would outlive it).
async function ndDownload(btn) {
  const { serial, stamp, file } = btn.dataset;
  const was = btn.textContent;
  btn.disabled = true; btn.textContent = "Preparing…";
  try {
    const { r, j: body } = await getJSON(`/api/netdiag-file?${new URLSearchParams({ serial, stamp, file })}`);
    const j = answer(r, body);
    // Only an https link (the API signs one on S3) is followed: never a javascript: or data: URL.
    if (typeof j.url !== "string" || !/^https:\/\//i.test(j.url)) throw new Error(httpMessage(0));
    const a = document.createElement("a");
    a.href = j.url; a.rel = "noopener"; a.download = j.file || "";
    document.body.appendChild(a); a.click(); a.remove();
  } catch (e) { if (e.name !== "SignedOut") alertBar(`Could not download: ${e.message}`); }
  finally { btn.disabled = false; btn.textContent = was; }
}
document.addEventListener("click", e => { const b = e.target.closest("button[data-nd-file]"); if (b) ndDownload(b); });

const ndCols = (withWho = true) => [
  { key: "at", label: "When", fmt: r => `<b>${esc(when(r.at))}</b><span class="sub">${esc(ago(r.at))}</span>`, sort: r => r.at },
  ...(withWho ? [{ key: "person", label: "Person", sort: r => ndWho(r).toLowerCase(),
    fmt: r => `<span class="pc">${avatar(ndWho(r))}<span><b>${esc(ndWho(r))}</b><span class="sub">${esc(r.person && r.mac_name ? `${r.mac_name} · ${r.serial}` : r.serial)}</span></span></span>` }] : []),
  { key: "headline", label: "What it found", fmt: r => `<div class="nd-wrap">${esc(r.headline || "No headline in this check.")}${r.network ? `<span class="sub">${esc(r.network)}</span>` : ""}</div>` },
  { key: "flavour", label: "Check", fmt: r => `<b>${ndFlavour(r.flavour)}</b><span class="sub">run by ${esc(ndSource(r.source).replace(/^The person$/, "the person"))}</span><span class="sub">${r.has_capture ? "with packet capture" : r.flavour === "full" ? "capture missing" : "connections only"}${r.seconds ? ` · ${r.seconds >= 60 ? `${f1(r.seconds / 60)} min` : `${f0(r.seconds)} s`}` : ""}</span>` },
  { key: "worst", label: "Worst problem", sort: r => (r.worst ? (ND_BAD.has(r.worst) ? 0 : 1) : 2) * 1e6 - (r.troubles || 0),
    fmt: r => r.troubles == null ? "–" : `${ndKindPill(r.worst)}${r.troubles ? `<span class="sub">${f0(r.troubles)} connection${r.troubles === 1 ? "" : "s"} in trouble</span>` : ""}` },
  { key: "flagged", label: "Worth a look", sort: r => r.contacts ? -(r.contacts.serious * 1000 + r.contacts.flagged) : 1, fmt: r => ndFlagCell(r.contacts) },
];

// "Who this Mac talked to" (System Sentinel 1.0.30 or later): every public address the check saw,
// its country and network (DB-IP Lite on the Mac), and any on a threat list, a Tor relay or in a
// watched country. Matched on the Mac: the addresses were never sent anywhere to be checked.
const ND_LIST = { botnet: "Botnet server (abuse.ch)", drop: "Spamhaus DROP", compromised: "Compromised host (Emerging Threats)",
  organisation: "Your organisation's list", tor: "Tor relay", watched: "Watched country" };
const ND_SHORT = { botnet: "Botnet server", drop: "Spamhaus DROP", compromised: "Compromised host", organisation: "Your list", tor: "Tor relay", watched: "Watched country" };
const ND_COLOR = { normal: "#16a34a", watched: "#eab308", tor: "#9333ea", threat: "#dc2626" };
const ndConcernKind = x => (x.lists || []).some(k => k !== "tor") ? "threat" : (x.lists || []).includes("tor") ? "tor" : "watched";
const ndBytes = b => !b ? "none" : b >= 1073741824 ? `${f1(b / 1073741824)} GB` : b >= 1048576 ? `${f0(b / 1048576)} MB` : b >= 1024 ? `${f0(b / 1024)} KB` : `${f0(b)} bytes`;
function ndFlagCell(c) {
  if (!c) return `<span class="sub" title="Checks from System Sentinel 1.0.30 or later list who the Mac talked to.">not in this version</span>`;
  if (!c.flagged) return `<span class="pill good">Nothing</span>`;
  return `<span class="pill ${c.serious ? "bad" : "warn"}">${f0(c.flagged)} address${c.flagged === 1 ? "" : "es"}</span><span class="sub">${esc(c.kinds.map(k => ND_SHORT[k] || k).join(", "))}</span>`;
}

let ndWorld = null;
async function ndWorldMap() {
  if (!ndWorld) ndWorld = fetch("world.json", { cache: "force-cache" }).then(r => r.ok ? r.json() : null).catch(() => null);
  return ndWorld;
}

// The map as SVG: land from Natural Earth (public domain), a circle per country as big as the data.
function ndMapSVG(world, c) {
  const W = 1000, N = 84, S = -58, H = W * (N - S) / 360;
  const pt = (lon, lat) => [((lon + 180) / 360 * W).toFixed(1), ((N - lat) / (N - S) * H).toFixed(1)];
  const land = (world.land || []).map(ring => "M" + ring.map(p => pt(p[0], p[1]).join(",")).join("L") + "Z").join("");
  const concerns = (c.concerns || []).filter(x => x && typeof x === "object");
  const kindOf = code => {
    const ks = concerns.filter(x => x.country === code).map(ndConcernKind);
    return ks.includes("threat") ? "threat" : ks.includes("tor") ? "tor" : ks.length ? "watched" : null;
  };
  const countries = (c.countries || []).filter(x => x && x.code && world.places && world.places[x.code]);
  const max = Math.max(1, ...countries.map(x => num(x.bytes)));
  const dots = countries.map(x => {
    const k = kindOf(x.code) || (x.watched ? "watched" : "normal");
    const r = Math.max(5, Math.sqrt(num(x.bytes) / max) * 34);
    const [cx, cy] = pt(...world.places[x.code]);
    return { r, svg: `<circle cx="${cx}" cy="${cy}" r="${r.toFixed(1)}" fill="${ND_COLOR[k]}" fill-opacity="${k === "normal" ? 0.45 : 0.7}" stroke="${ND_COLOR[k]}" stroke-width="2"><title>${esc(x.name || x.code)}: ${esc(ndBytes(num(x.bytes)))} · ${f0(num(x.addresses))} address${num(x.addresses) === 1 ? "" : "es"}${k !== "normal" ? ` · ${esc(k === "threat" ? "on a threat list" : k === "tor" ? "Tor relay" : "watched country")}` : ""}</title></circle>` };
  }).sort((a, b) => b.r - a.r).map(d => d.svg).join("");
  const [ex, ey] = pt(0, 0);
  return `<svg class="nd-map" viewBox="0 0 ${W} ${H.toFixed(0)}" role="img" aria-label="World map of the countries this Mac talked to">
    <rect width="${W}" height="${H.toFixed(0)}" fill="#b9d7e3"/>
    <path d="M0 ${ey}H${W}M${ex} 0V${H.toFixed(0)}" stroke="#fff" stroke-opacity=".7" stroke-width="1.2"/>
    <path d="${land}" fill="#f3f1ea" stroke="#cfcabd" stroke-width=".8"/>${dots}</svg>`;
}

function ndContactsCard(c) {
  if (!c || typeof c !== "object") return `<div class="card">${cardHead("Who this Mac talked to")}<p class="empty">This check came from a version of System Sentinel before 1.0.30, which did not record it.</p></div>`;
  const concerns = (c.concerns || []).filter(x => x && typeof x === "object");
  const kinds = { normal: 0, watched: 0, tor: 0, threat: 0 };
  concerns.forEach(x => kinds[ndConcernKind(x)]++);
  const chip = (k, label, n) => `<span class="nd-chip${n || k === "normal" ? "" : " dim"}"><i style="background:${ND_COLOR[k]}"></i><b>${label}</b> ${k === "normal" ? `${f0(num(c.addresses))} addresses` : n ? f0(n) : "none"}</span>`;
  return `<div class="card">${cardHead(`Who this Mac talked to ${count(concerns.length)}`,
      `${f0(num(c.addresses))} public addresses in ${f0(num(c.countries_count))} countries and ${f0(num(c.networks_count))} networks during the check. Country and owner from DB-IP Lite; matched against public threat lists on the Mac, so the addresses were never sent anywhere to be checked.`)}
    <div class="nd-chips">${chip("normal", "All traffic", 0)}${chip("watched", "Watched country", kinds.watched)}${chip("tor", "Tor relay", kinds.tor)}${chip("threat", "On a threat list", kinds.threat)}</div>
    <div id="nd-map"><p class="empty">Drawing the map…</p></div>
    <p class="sub nd-note">Bigger circle: more data to that country. Point at a circle for its figures.</p>
    ${concerns.length ? `<h3 class="nd-h3">Worth a look ${count(concerns.length)}</h3><div id="nd-conc"></div>
      <p class="sub nd-note">A match is a lead, not proof: Tor is used by privacy tools as well as malware, and cloud addresses change hands. Ask the person what the app was doing, and check it with your EDR.</p>`
      : `<div class="callout good-callout"><b>Nothing worth a look:</b> no address on a threat list, no Tor relay, no country on the watch list.</div>`}
    <div class="nd-two"><div><h3 class="nd-h3">Countries</h3><div id="nd-cty"></div></div><div><h3 class="nd-h3">Networks (AS numbers)</h3><div id="nd-asn"></div></div></div></div>`;
}

function ndFillContacts(c) {
  if (!c || typeof c !== "object") return;
  ndWorldMap().then(w => { const el = $("#nd-map"); if (el) el.innerHTML = w ? ndMapSVG(w, c) : `<p class="empty">The map could not be loaded.</p>`; });
  const arr = v => Array.isArray(v) ? v.filter(x => x && typeof x === "object") : [];
  if ($("#nd-conc")) table($("#nd-conc"), arr(c.concerns).map(x => ({ ...x, b: num(x.bytes) })), [
    { key: "ip", label: "Address", fmt: r => `<b>${esc(r.ip || "–")}</b><span class="sub">${esc((r.ports || []).map(p => `port ${p}`).join(", "))}</span>` },
    { key: "reasons", label: "Why", sort: r => (r.serious ? 0 : 1), fmt: r => (r.reasons || []).map(x => `<span class="pill ${r.serious ? "bad" : "warn"}">${esc(x)}</span>`).join(" ") || "–" },
    { key: "processes", label: "App", fmt: r => esc((r.processes || []).join(", ") || "–") },
    { key: "network", label: "Where", fmt: r => `${esc(r.country || "–")}<span class="sub">${r.asn ? `AS${esc(r.asn)} ` : ""}${esc(r.network || "")}</span>` },
    { key: "b", label: "Data", num: true, nobar: true, fmt: r => ndBytes(r.b) },
  ], { sort: "reasons", dir: 1, keep: false });
  table($("#nd-cty"), arr(c.countries).map(x => ({ ...x, b: num(x.bytes) })), [
    { key: "name", label: "Country", fmt: r => `${esc(r.name || r.code || "Unknown")}${r.watched ? ` <span class="pill warn">watched</span>` : ""}` },
    { key: "b", label: "Data", num: true, nobar: true, fmt: r => ndBytes(r.b) },
    { key: "addresses", label: "Addresses", num: true, nobar: true, fmt: r => f0(num(r.addresses)) },
  ], { sort: "b", dir: -1, keep: false, limit: 10 });
  table($("#nd-asn"), arr(c.networks).map(x => ({ ...x, b: num(x.bytes) })), [
    { key: "asn", label: "Network", fmt: r => `<b${r.flagged ? ' class="bad"' : ""}>${r.asn ? `AS${esc(r.asn)}` : "Unknown"}</b><span class="sub">${esc(r.name || "")}${r.country ? ` · ${esc(r.country)}` : ""}</span>` },
    { key: "b", label: "Data", num: true, nobar: true, fmt: r => ndBytes(r.b) },
    { key: "addresses", label: "Addresses", num: true, nobar: true, fmt: r => f0(num(r.addresses)) },
  ], { sort: "b", dir: -1, keep: false, limit: 10 });
}

async function netdiagView(filter = "") {
  const j = await api("netdiag", { range: state.days });
  const all = j.checks || [];
  const f = filter.toLowerCase();
  const rows = f ? all.filter(r => [r.person, r.mac_name, r.serial, r.headline, r.network].some(x => String(x || "").toLowerCase().includes(f))) : all;
  const macs = new Set(all.map(r => r.serial)).size, full = all.filter(r => r.has_capture).length, asst = all.filter(r => r.source === "assistant").length;
  const cut = j.meta && j.meta.total > j.meta.shown ? ` The newest ${f0(j.meta.shown)} of ${f0(j.meta.total)} are listed.` : "";
  view().innerHTML = pageHead(`Network diagnostics ${count(all.length)}`,
    `Checks people ran with <b>Diagnose my network</b> in System Sentinel, in ${periodText()}, newest first.${cut}`) +
    `<div class="card">${explain(`Each row is one check from one Mac: which app's connections were in trouble, to where, and how (no answer, reset, slow, data sent again). A <b>Light</b> check watches each app's connections and needs no admin rights. A <b>Full</b> check also records packet headers (never their contents) for a closer look, and can be downloaded for Wireshark. <b>Run by</b> says whether the person ran it, or their AI assistant did on their request. <b>Worth a look</b> counts addresses the Mac talked to that are on a public threat list, are Tor relays or are in a watched country (System Sentinel 1.0.30 or later, matched on the Mac). Click a row for the whole check.`,
      "When someone says \"Teams keeps dropping\" or \"the VPN is slow\", this is what their Mac saw at that moment: the app, the server and the kind of failure, so the call starts with evidence instead of questions.")}
      <div class="nd-kpis facts">
        <div><b>${f0(all.length)} check${all.length === 1 ? "" : "s"}</b>from ${f0(macs)} Mac${macs === 1 ? "" : "s"}</div>
        <div><b>${f0(all.filter(r => r.troubles).length)} found trouble</b>${f0(all.filter(r => r.troubles === 0).length)} found nothing wrong</div>
        <div><b>${f0(full)} with a packet capture</b>Full checks, downloadable</div>
        <div><b>${f0(asst)} by an AI assistant</b>${f0(all.length - asst)} run by the person</div>
        <div class="${all.some(r => r.contacts && r.contacts.serious) ? "bad" : all.some(r => r.contacts && r.contacts.flagged) ? "warn" : ""}"><b>${f0(all.filter(r => r.contacts && r.contacts.flagged).length)} talked to a flagged address</b>a threat list, Tor or a watched country</div>
      </div>
      <div class="nd-filter"><label for="ndf">Find a check</label><input id="ndf" type="search" autocomplete="off" placeholder="Name, serial, app or network" value="${esc(filter)}"></div>
      <div id="ndt"></div></div>`;
  $("#ndf").oninput = e => { clearTimeout(netdiagView.t); netdiagView.t = setTimeout(() => netdiagView(e.target.value).then(() => { const i = $("#ndf"); i.focus(); i.setSelectionRange(i.value.length, i.value.length); }), 200); };
  table($("#ndt"), rows, ndCols(), { sort: "at", dir: -1, click: r => { location.hash = ndHref(r); } });
}

function ndTroubleRows(troubles) {
  return troubles.map(t => ({ ...t, n: num(t.connections), when: t.from || "" }));
}

async function netdiagOne(serial, stamp) {
  serial = decodeURIComponent(serial || ""); stamp = decodeURIComponent(stamp || "");
  let j;
  try { j = await api("netdiag-one", { serial, stamp }); }
  catch (e) {
    if (quietErr(e)) throw e;
    view().innerHTML = pageHead("Network check", esc(e.message), `<a class="btn" href="#netdiag">All network checks</a>`);
    return;
  }
  const d = j.summary || {}, link = (d.link && typeof d.link === "object") ? d.link : {};
  const told = Array.isArray(d.troubles);   // false: the check said nothing about connections
  const troubles = (told ? d.troubles : []).filter(t => t && typeof t === "object");
  const cap = d.capture && typeof d.capture === "object" ? d.capture : null;
  const arr = v => Array.isArray(v) ? v : [];
  const dl = (file, label) => `<button class="btn" data-nd-file="1" data-file="${file}" data-serial="${esc(serial)}" data-stamp="${esc(stamp)}">${label}</button>`;
  const buttons = [j.has_report ? dl("report", "Download report") : "", j.has_capture ? dl("capture", `Download capture (.pcapng${j.capture_bytes ? `, ${ndSize(j.capture_bytes)}` : ""})`) : "",
    `<a class="btn" href="#netdiag">All checks</a>`].join("");
  const fact = (b, sub, c = "") => `<div class="${c}"><b>${b}</b>${sub}</div>`;
  const dur = num(d.seconds);
  const facts = [
    fact(esc(link.network || "Network not named"), link.vpn ? `VPN or proxy: ${esc(link.vpn)}` : "no VPN seen"),
    fact(`Interface ${esc(link.interface || "–")}`, `address ${esc(link.address || "–")}`),
    fact(`Router ${esc(link.gateway || "–")}`, `name servers ${esc(arr(link.dns).join(", ") || "–")}`),
    fact(`${ndFlavour(d.flavour)} check`, `${dur ? (dur >= 90 ? `${f1(dur / 60)} min` : `${f0(dur)} s`) : "–"}, ${esc(when(d.started || j.at))} to ${esc(d.ended ? new Date(d.ended).toLocaleTimeString(undefined, { timeZone: tz(), hour: "2-digit", minute: "2-digit" }) : "–")}`),
    fact(esc(ndSource(d.source)), d.source === "assistant" ? "ran it on the person's request" : d.source === "app" ? "ran it from System Sentinel" : "not recorded"),
    fact(esc(d.os ? `macOS ${String(d.os).replace(/^Version\s*/, "")}` : "macOS –"), `System Sentinel ${esc(d.app_version || "–")}`),
  ];
  const who = ndWho(j);
  view().innerHTML = pageHead(`Network check: ${esc(who)}`,
    `${esc(when(j.at))} · ${esc(j.mac_name || "")}${j.mac_name ? " · " : ""}<a href="#mac/${esc(serial)}">${esc(serial)}</a>`, `<div class="nd-actions">${buttons}</div>`) + `
    <div class="card"><div class="nd-headline ${troubles.length ? "warn" : ""}">${troubles.length ? ndKindPill(troubles[0].worst) : told ? ndKindPill(null) : ""}<p>${esc(d.headline || "This check has no headline.")}</p></div>
      <div class="facts">${facts.join("")}</div></div>
    <div class="card">${cardHead(`Connections in trouble ${count(troubles.length)}`, "Each app connection that failed or struggled during the check: which app, to which server, and how.")}${troubles.length ? `<div id="ndtr"></div>` : `<p>${told ? "None: every app's connections answered normally during the check." : "This check did not list any connections."}</p>`}</div>
    ${ndContactsCard(d.contacts)}
    <div class="card">${cardHead("Packet capture", cap ? `${f0(num(cap.packets))} packet headers over ${f1(num(cap.seconds))} s. Contents are never recorded.` : "")}
      ${cap ? `${arr(cap.flows).length ? `<ul class="nd-flows">${arr(cap.flows).map(x => `<li><b>${esc(x.process || "Unknown app")}</b> to ${esc(x.host || "–")}${x.port ? `:${esc(x.port)}` : ""}<ul>${arr(x.lines).map(l => `<li>${esc(l)}</li>`).join("")}</ul></li>`).join("")}</ul>` : `<p>The packets showed nothing wrong with any connection.</p>`}
        <h3 class="nd-h3">Failed name lookups ${count(arr(cap.dns_failures).length)}</h3>${arr(cap.dns_failures).length ? `<div id="nddns"></div>` : `<p>Every name lookup in the capture was answered.</p>`}`
        : `<div class="callout">${esc(j.capture_expected && !j.has_capture ? "The Mac made a packet capture, but it has not arrived (the upload may have failed)." : d.capture_note || "No packet capture in this check.")}</div>`}</div>
    <div class="card">${cardHead("The whole report", "Exactly what the person's Mac wrote, as they see it in System Sentinel.", j.has_report ? dl("report", "Download report") : "")}
      ${j.report != null ? `<pre class="nd-report">${esc(j.report)}</pre>` : `<p class="empty">The report did not arrive with this check.</p>`}</div>`;
  if ($("#ndtr")) table($("#ndtr"), ndTroubleRows(troubles), [
    { key: "process", label: "App", fmt: r => `<b>${esc(r.process || "Unknown")}</b><span class="sub">${r.pid ? `process ${esc(r.pid)}` : ""}</span>` },
    { key: "host", label: "To", fmt: r => `<b>${esc(r.name || r.host || "–")}</b><span class="sub">${esc(r.host || "")}${r.port ? `:${esc(r.port)}` : ""}${r.owner ? ` · ${esc(r.owner)}` : ""}</span>` },
    { key: "worst", label: "Problem", sort: r => (ND_BAD.has(r.worst) ? 0 : 1), fmt: r => arr(r.kinds).length ? arr(r.kinds).map(ndKindPill).join(" ") : ndKindPill(r.worst) },
    { key: "n", label: "Connections", num: true, nobar: true, fmt: r => f0(r.n) },
    { key: "when", label: "When", fmt: r => r.from ? `${esc(new Date(r.from).toLocaleTimeString(undefined, { timeZone: tz(), hour: "2-digit", minute: "2-digit", second: "2-digit" }))}${r.to ? ` to ${esc(new Date(r.to).toLocaleTimeString(undefined, { timeZone: tz(), hour: "2-digit", minute: "2-digit", second: "2-digit" }))}` : ""}` : "–" },
    { key: "lines", label: "What happened", fmt: r => `<div class="nd-wrap">${arr(r.lines).map(l => esc(l)).join("<br>") || "–"}</div>` },
  ], { sort: "worst", dir: 1, keep: false });
  ndFillContacts(d.contacts);
  if ($("#nddns")) table($("#nddns"), arr(cap.dns_failures), [
    { key: "name", label: "Name", fmt: r => `<b>${esc(r.name || "–")}</b>` },
    { key: "rcode", label: "Answer", fmt: r => esc(r.rcode || "–") },
    { key: "process", label: "App", fmt: r => esc(r.process || "–") },
  ], { sort: "name" });
}

// On a Mac's page: its checks, newest first. Filled in after the page draws, so a slow or failed
// answer never holds up the rest of the page.
const ndMacSlot = () => `<div class="card" id="nd-mac">${cardHead("Network checks", "Checks this Mac ran with Diagnose my network, the last 90 days.")}<p class="empty">Looking…</p></div>`;
async function ndFillMac(serial) {
  const el = $("#nd-mac");
  if (!el) return;
  try {
    const j = await api("netdiag", { serial, range: 90 });
    if (!document.body.contains(el)) return;
    const rows = j.checks || [];
    el.innerHTML = cardHead(`Network checks ${count(rows.length)}`, "Checks this Mac ran with Diagnose my network, the last 90 days. Click one for the whole check and its downloads.") +
      (rows.length ? `<div id="nd-mac-t"></div>` : `<p class="empty">None. People run one from System Sentinel: Diagnose my network.</p>`);
    if (rows.length) table($("#nd-mac-t"), rows, ndCols(false), { sort: "at", dir: -1, limit: 5, click: r => { location.hash = ndHref(r); } });
  } catch (e) {
    if (!quietErr(e) && document.body.contains(el)) el.innerHTML = cardHead("Network checks") + `<p class="error nd-err">Could not load them: ${esc(e.message)}</p>`;
  }
}
