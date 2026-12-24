"use strict";
// System Sentinel Fleet: estate-wide views added to the console.
//   Urgent Attention (#urgent)    what needs someone now: the last 10 minutes, hour or day
//   Processes        (#processes) short-lived processes: who starts them and what it costs
//   Security         (#security)  security tooling: what each tool costs the Macs running it
// Plus the pieces other views use: the refresh timeline, security on a Mac's page, "Show more"
// for long lists and the small animations. Loaded before app.js; uses its helpers when a view runs.

// ---------------- security tooling: the products we know, and what kind each is ----------------
const SEC_KINDS = {
  edr: { name: "Endpoint protection & antivirus", color: "--bad" },
  dlp: { name: "Data loss prevention", color: "--mem" },
  net: { name: "Web gateway & VPN", color: "--net" },
  mgmt: { name: "Management & compliance", color: "--lan" },
};
// Kept in step with SECURITY_RE in lambda/api/api.py, which picks these apps out of the reports.
const SEC_TOOLS = [
  [/crowdstrike|falcon/i, "CrowdStrike Falcon", "edr"], [/sentinel ?one|sentineld/i, "SentinelOne", "edr"],
  [/defender|wdav/i, "Microsoft Defender", "edr"], [/sophos/i, "Sophos", "edr"], [/trend ?micro/i, "Trend Micro", "edr"],
  [/carbon ?black|cbagent/i, "VMware Carbon Black", "edr"], [/cortex|traps|palo alto/i, "Palo Alto Cortex XDR", "edr"],
  [/jamf ?protect/i, "Jamf Protect", "edr"], [/malwarebytes/i, "Malwarebytes", "edr"], [/bitdefender/i, "Bitdefender", "edr"],
  [/symantec|norton/i, "Symantec", "edr"], [/mcafee|trellix/i, "Trellix (McAfee)", "edr"], [/cylance/i, "Cylance", "edr"],
  [/kaspersky/i, "Kaspersky", "edr"], [/webroot/i, "Webroot", "edr"], [/\beset\b/i, "ESET", "edr"],
  [/fortidlp/i, "FortiDLP", "dlp"], [/forcepoint/i, "Forcepoint DLP", "dlp"], [/digital ?guardian/i, "Digital Guardian", "dlp"],
  [/code42|incydr/i, "Code42 Incydr", "dlp"], [/proofpoint|observeit/i, "Proofpoint ITM", "dlp"], [/teramind/i, "Teramind", "dlp"],
  [/nightfall/i, "Nightfall", "dlp"], [/varonis/i, "Varonis", "dlp"],
  [/zscaler/i, "Zscaler", "net"], [/netskope/i, "Netskope", "net"], [/umbrella/i, "Cisco Umbrella", "net"],
  [/anyconnect|cisco secure/i, "Cisco Secure Client", "net"], [/globalprotect|pangps/i, "Palo Alto GlobalProtect", "net"],
  [/forticlient|fortinet/i, "FortiClient", "net"], [/cloudflare warp/i, "Cloudflare WARP", "net"], [/menlo/i, "Menlo Security", "net"],
  [/tanium/i, "Tanium", "mgmt"], [/qualys/i, "Qualys", "mgmt"], [/rapid7|ir_agent/i, "Rapid7", "mgmt"], [/tenable|nessus/i, "Tenable", "mgmt"],
  [/wazuh/i, "Wazuh", "mgmt"], [/osquery/i, "osquery", "mgmt"], [/elastic (agent|endpoint)/i, "Elastic Agent", "mgmt"],
  [/splunk/i, "Splunk forwarder", "mgmt"], [/absolute/i, "Absolute", "mgmt"], [/beyondtrust/i, "BeyondTrust", "mgmt"],
  [/cyberark/i, "CyberArk EPM", "mgmt"], [/nexthink/i, "Nexthink", "mgmt"], [/santa/i, "Santa", "mgmt"],
  [/little snitch|lulu/i, "Network firewall app", "mgmt"],
];
// The company's own additions (Security page, "Your security tools"), checked before the built-in list.
let SEC_CUSTOM = [];
const secTool = name => {
  const n = (name || "").toLowerCase();
  const c = SEC_CUSTOM.find(t => n.includes(t.match.toLowerCase()));
  if (c) return { product: c.name || c.match, kind: SEC_KINDS[c.kind] ? c.kind : "mgmt", custom: true };
  const t = SEC_TOOLS.find(([re]) => re.test(name || "")); return t ? { product: t[1], kind: t[2] } : { product: name, kind: "mgmt" };
};

// ---------------- Your security tools: the built-in list plus the company's own ----------------
let secDraft = null;   // the list being edited; null when it matches what is saved
const secSame = () => JSON.stringify(secDraft) === JSON.stringify(SEC_CUSTOM);
function secToolsCard() {
  const d = secDraft || SEC_CUSTOM;
  const known = Object.keys(SEC_KINDS).map(k => `<p><b>${SEC_KINDS[k].name}:</b> ${[...new Set(SEC_TOOLS.filter(t => t[2] === k).map(t => t[1]))].map(esc).join(", ")}</p>`).join("");
  return `<div class="card accent" style="--c:var(--lan)" id="sectools">${cardHead(`Your security tools ${count(d.length)}`, "Which programs count as security tools on this page and in each person's diagnosis.")}
    ${explain(`System Sentinel already knows ${new Set(SEC_TOOLS.map(t => t[1])).size} common tools by name. Add your company's own: type part of the program's name as it appears on the Apps or Processes page (for example <b>acme-agent</b> or <b>com.acme.scanner</b>), how to show it, and what kind of tool it is.`, "Then its cost to each Mac is counted here, with the vendor tools, and not blamed on the person.")}
    ${d.length ? `<table class="sectbl"><thead><tr><th>Program name contains</th><th>Shown as</th><th>Kind</th><th></th></tr></thead><tbody>${d.map((t, i) => `<tr><td><b>${esc(t.match)}</b></td><td>${esc(t.name)}</td><td>${kindTag(t.kind)}</td><td><button class="btn" data-secdel="${i}">Remove</button></td></tr>`).join("")}</tbody></table>` : `<p class="empty">None added yet: only the built-in list is used.</p>`}
    <form class="secadd" id="secadd">
      <input id="secm" list="secapps" placeholder="Program name contains" maxlength="60" required>
      <input id="secn" placeholder="Shown as (optional)" maxlength="60">
      <select id="seck">${Object.entries(SEC_KINDS).map(([k, v]) => `<option value="${k}">${esc(v.name)}</option>`).join("")}</select>
      <button class="btn">Add</button><datalist id="secapps"></datalist>
    </form>
    <p class="secmsg" id="secmsg" role="status"></p>
    <div class="secsave"><button class="btn primary" id="secsave" ${secDraft && !secSame() ? "" : "disabled"}>Save</button><button class="btn" id="secrevert" ${secDraft && !secSame() ? "" : "disabled"}>Revert</button>${secDraft && !secSame() ? `<span class="muted">Not saved yet</span>` : ""}</div>
    <details class="secknown"><summary>The built-in list</summary>${known}</details></div>`;
}
function wireSecTools(redraw) {
  const box = $("#sectools"); if (!box) return;
  const msg = t => { $("#secmsg").textContent = t; };
  box.querySelector("#secm").addEventListener("focus", async () => {
    const dl = $("#secapps"); if (dl.children.length) return;
    try { const j = await api("apps"); dl.innerHTML = [...new Set((j.apps || j.usage || []).map(a => a.name))].filter(n => n && !secTool(n).custom && !SEC_TOOLS.some(([re]) => re.test(n))).slice(0, 300).map(n => `<option value="${esc(n)}">`).join(""); } catch { }
  }, { once: true });
  box.querySelector("#secadd").addEventListener("submit", e => {
    e.preventDefault();
    const m = $("#secm").value.trim(), n = $("#secn").value.trim(), k = $("#seck").value;
    if (!/^[A-Za-z0-9 ._+()&-]{2,60}$/.test(m)) return msg("Use 2 to 60 letters, digits, spaces or . _ + ( ) & -");
    const d = [...(secDraft || SEC_CUSTOM)];
    if (d.some(t => t.match.toLowerCase() === m.toLowerCase())) return msg(`"${m}" is already on the list.`);
    d.push({ match: m, name: n || m, kind: k }); secDraft = d; redraw();
  });
  box.querySelectorAll("[data-secdel]").forEach(b => b.addEventListener("click", () => { const d = [...(secDraft || SEC_CUSTOM)]; d.splice(+b.dataset.secdel, 1); secDraft = d; redraw(); }));
  $("#secrevert").addEventListener("click", () => { secDraft = null; redraw(); });
  $("#secsave").addEventListener("click", async () => {
    const b = $("#secsave"); b.disabled = true; msg("Saving…");
    try {
      let r;
      try { r = await fetch("/api/security-tools", { method: "POST", credentials: "same-origin", headers: { "content-type": "application/json", "x-sentinel": "1" }, body: JSON.stringify({ custom: secDraft || [] }) }); }
      catch { throw new Error("could not reach the server. Check the network connection and try again."); }
      const j = answer(r, await r.json().catch(() => null));
      SEC_CUSTOM = Array.isArray(j.custom) ? j.custom : []; secDraft = null;
      for (const k of [...state.cache.keys()]) if (k.startsWith("security?")) state.cache.delete(k);
      await securityView();
      $("#secmsg") && ($("#secmsg").textContent = "Saved. The page now counts them.");
    } catch (e) { if (e.name === "SignedOut") return; msg(`Not saved: ${e.message}`); if (b.isConnected) b.disabled = false; }
  });
}
const kindTag = k => { const x = SEC_KINDS[k] || SEC_KINDS.mgmt; return `<span class="cause"><i style="background:var(${x.color})"></i>${x.name}</span>`; };

// Each Mac's security tools, with what the same tool costs a typical Mac and whether it runs two scanners.
function attachSecurity(macs, sec) {
  if (sec.custom) SEC_CUSTOM = sec.custom;
  const by = new Map(macs.map(m => [m.serial, m]));
  const peer = Object.fromEntries((sec.tools || []).map(t => [t.name, num(t.cpu)]));
  for (const m of macs) { m.security = []; m.sec_cpu = 0; }
  for (const r of sec.macs || []) {
    const m = by.get(r.serial); if (!m) continue;
    const t = secTool(r.name);
    m.security.push({ name: r.name, ...t, version: r.version, cpu: num(r.cpu), cpumax: num(r.cpumax), mem: num(r.mem), reports: num(r.reports), peer: peer[r.name] });
  }
  for (const m of macs) {
    m.security.sort((a, b) => b.cpu - a.cpu);
    m.sec_cpu = m.security.reduce((a, t) => a + (t.cpu || 0), 0);
    const av = m.security.filter(t => t.kind === "edr" && !/jamf protect/i.test(t.name));
    m.sec_double = av.length >= 2;
    if (m.sec_double) av[0].double = true;      // flag the heavier one, once
  }
}

// ---------------- small UI helpers ----------------
// Long lists show the first few, with a button for the rest: nothing is cut off any more.
function paginate(root = document) {
  root.querySelectorAll("ul.people, ol.starts, ul.flagged, ul.urg-people, ul.incs, ul.list").forEach(list => {
    if (list.dataset.paged) return;
    const items = [...list.children].filter(li => li.tagName === "LI");
    const n = +(list.dataset.n || (list.closest(".watch") ? 5 : 8));
    if (items.length <= n) return;
    list.dataset.paged = "1";
    let shown = n;
    // "Show more" and "Show fewer" sit side by side: fewer appears as soon as anything extra is open.
    const bar = document.createElement("div"); bar.className = "more-bar";
    const btn = document.createElement("button"), less = document.createElement("button");
    btn.className = less.className = "more-btn"; less.textContent = "Show fewer";
    const draw = () => {
      items.forEach((li, i) => { li.hidden = i >= shown; if (i >= n && i < shown) li.classList.add("reveal"); });
      const left = items.length - shown;
      btn.textContent = `Show ${Math.min(left, 10)} more (${left} left)`;
      btn.hidden = left <= 0; less.hidden = shown <= n;
    };
    btn.onclick = () => { shown = Math.min(items.length, shown + 10); draw(); };
    less.onclick = () => { shown = n; draw(); list.scrollIntoView({ block: "nearest", behavior: "smooth" }); };
    bar.append(btn, less); list.after(bar); draw();
  });
}
// Numbers count up when a page opens.
function countUp(root = document) {
  if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  root.querySelectorAll(".kpi .v").forEach(el => {
    const m = el.textContent.trim().match(/^(\d[\d,]*)(.*)$/);
    if (!m) return;
    const end = +m[1].replace(/,/g, ""), rest = m[2];
    if (!end || el.children.length) return;
    const t0 = performance.now(), dur = 600;
    const step = t => { const p = Math.min(1, (t - t0) / dur), e = 1 - Math.pow(1 - p, 3); el.textContent = Math.round(end * e).toLocaleString() + rest; if (p < 1) requestAnimationFrame(step); };
    requestAnimationFrame(step);
  });
}
function polish() { paginate(view()); countUp(view()); }
const pctOf = (n, d) => (d ? n / d * 100 : 0);
// k (the value) is escaped here; l (the label, may hold markup) is escaped by the caller.
const segBtns = (items, on, attr) => `<div class="seg">${items.map(([k, l]) => `<button data-${attr}="${esc(k)}" class="${String(k) === String(on) ? "on" : ""}">${l}</button>`).join("")}</div>`;
const explain = (what, why) => `<div class="explain"><p><b>What this shows:</b> ${what}</p>${why ? `<p><b>Why it matters:</b> ${why}</p>` : ""}</div>`;

// ---------------- Refresh: when each Mac should be replaced ----------------
let dueOn = 0;
function refreshTimeline(macs) {
  const rows = macs.map(m => ({ m, ...replaceIn(m) }));
  const total = macs.length || 1;
  const buckets = DUE.map(d => ({ ...d, ms: rows.filter(r => r.bucket === d.k).sort((a, b) => a.due - b.due || a.m.score - b.m.score) }));
  const later = rows.filter(r => r.bucket == null).length;
  // Running totals: each column is every Mac due by then; the coloured top is what that step adds.
  let cumN = 0;
  const cols = buckets.map(b => {
    const before = cumN; cumN += b.ms.length;
    const pc = pctOf(cumN, total), pb = pctOf(before, total);
    return `<button class="due-col ${dueOn === b.k ? "on" : ""}" data-due="${b.k}" style="--c:var(${b.color})">
      <span class="due-pct">${cumN} <small>Mac${cumN === 1 ? "" : "s"}</small></span><span class="due-sharepct">${f0(pc)}% of the fleet</span>
      <span class="due-bar cum"><i class="add" style="height:${(pc - pb).toFixed(1)}%"></i><i class="prev" style="height:${pb.toFixed(1)}%"></i></span>
      <b>${b.k === 0 ? "Now" : `By ${b.name}`}</b><span class="sub">${b.ms.length ? `+${b.ms.length} in this step` : "none added"}</span></button>`;
  }).join("");
  const stack = buckets.map(b => `<i style="width:${pctOf(b.ms.length, total).toFixed(2)}%;background:var(${b.color})" title="${b.name}: ${b.ms.length} Macs"></i>`).join("") + `<i style="width:${pctOf(later, total).toFixed(2)}%;background:var(--chip)" title="Later: ${later} Macs"></i>`;
  const sel = buckets.find(b => b.k === dueOn) || buckets[0];
  return `<div class="card accent" style="--c:var(--bad)">${cardHead("Replacement timeline", "Running total of Macs to replace: now, and by 1, 3, 6, 12 and 18 months. The coloured top of each column is what that step adds. Click a column for those people.")}
    ${explain("Each Mac's replacement date: five years from its chip's release, brought forward if it already holds its person back (Intel, struggling, short of memory, disk too small).", "Spread the spend: budget each quarter for the Macs falling due, and replace first the ones costing people time today.")}
    <div class="due-stack">${stack}</div>
    <div class="due-legend">${buckets.map(b => `<span class="cause"><i style="background:var(${b.color})"></i>${b.name} ${f0(pctOf(b.ms.length, total))}%</span>`).join("")}<span class="cause"><i style="background:var(--chip)"></i>Later ${f0(pctOf(later, total))}%</span></div>
    <div class="due-cols">${cols}</div>
    <h3 class="due-h" style="color:var(${sel.color})">${sel.name}: ${sel.ms.length} Mac${sel.ms.length === 1 ? "" : "s"} (${f0(pctOf(sel.ms.length, total))}% of the fleet)</h3>
    ${sel.ms.length ? `<ul class="people">${sel.ms.map(r => personRow(r.m, `<span class="muted">${esc(r.why)}</span> ${badge(r.m.score)}`)).join("")}</ul>` : `<p class="empty">Nobody falls due then.</p>`}</div>`;
}

// ---------------- Urgent Attention ----------------
let urgentMin = 60, urgentTimer = null;
async function urgentView() {
  clearInterval(urgentTimer);
  const seq = routeSeq;
  const got = await apiGet(`/api/urgent?${new URLSearchParams({ minutes: urgentMin, days: 1, by: state.by, t: Math.floor(Date.now() / 60000) })}`);
  const j = answer(got.r, got.j);
  if (seq !== routeSeq) throw new Stale();
  state.meta = j.meta || state.meta;
  const usual = new Map((j.usual || []).map(u => [u.serial, { score: num(u.score), slow: num(u.slow_pct), lat: num(u.lat), rate: num(u.start_rate) }]));
  const macs = (j.macs || []).map(x => { const m = { ...x }; for (const k of Object.keys(m)) if (!["serial", "person", "office", "department", "chip", "last_seen", "worst_cause", "starter", "vpn", "link"].includes(k)) m[k] = num(m[k]); m.usual = usual.get(m.serial); m.cause = topCause(m); return m; });
  const items = [], add = (sev, kind, title, what, action, ms, color) => items.push({ sev, kind, title, what, action, ms: ms || [], color });
  const win = { 10: "the last 10 minutes", 60: "the last hour", 1440: "the last day", 10080: "the last week", 43200: "the last month" }[urgentMin] || "the last hour";
  const grp = m => m[state.by] || m.office;
  // A whole office or department slow at once: one cause, so one fix.
  const groups = new Map(); for (const m of macs) { const g = grp(m); if (!groups.has(g)) groups.set(g, []); groups.get(g).push(m); }
  const groupHit = new Set();
  for (const [g, ms] of groups) {
    const slow = ms.filter(m => m.score < 70 || m.slow_pct >= 50);
    if (ms.length >= 3 && slow.length / ms.length >= 0.5) {
      const parts = Object.fromEntries(CK.map(k => [k, avgOf(slow.map(m => m["p_" + k]))]));
      const c = CK.reduce((a, k) => (parts[k] > parts[a] ? k : a), CK[0]);
      add(3, "Office", `${esc(g)}: ${slow.length} of ${ms.length} Macs slow`, `Most of the ${gw()}'s Macs are struggling at the same time, mostly ${CAUSES[c].name.toLowerCase()}. ${CAUSES[c].what}`,
        ["wifi", "lan", "net", "dns"].includes(c) ? `Check the ${gw()}'s network: router, access points, internet line or Zscaler path.` : "Something shared is loading every Mac: a rollout, a scan or a policy. Check what changed.", slow, "--bad");
      slow.forEach(m => groupHit.add(m.serial));
    }
  }
  // The same starter storming on several Macs: a policy or updater gone wrong.
  const storms = macs.filter(m => m.start_rate >= 30 || m.start_peak >= 100);
  const byStarter = new Map(); for (const m of storms) { const s = m.starter || "Unknown"; if (!byStarter.has(s)) byStarter.set(s, []); byStarter.get(s).push(m); }
  for (const [s, ms] of byStarter) {
    if (ms.length >= 3) add(3, "Processes", `${esc(s)} starting processes on ${ms.length} Macs`, `${esc(s)} starts ${f0(avgOf(ms.map(m => m.start_rate)))} processes a second on average on each of these Macs. Starting processes costs the kernel processor time no app shows, and the Mac stalls.`,
      STARTER_REMOTE.test(s) ? `Pause or fix the ${esc(s)} policy, schedule or version through MDM: one fix for all of them.` : "Find what launched it on these Macs; it looks like a shared script or tool.", ms, "--cpu");
  }
  // Apps crashing on several Macs.
  for (const c of j.crashes || []) {
    const n = num(c.macs), k = num(c.n);
    if (OOM.test(c.name)) { if (n >= 2) add(2, "Memory", `macOS closing apps for lack of memory on ${n} Macs`, `${k} out-of-memory closures in ${win}.`, "These Macs need fewer heavy apps open, or more memory.", [], "--mem"); continue; }
    if (n >= 2) add(n >= 3 ? 3 : 2, "Apps", `${esc(c.name)} ${esc(c.version)} crashing on ${n} Macs`, `${k} crashes in ${win}, last ${esc(ago(c.last))}. The same app on several Macs points at the app or its version, not the people.`,
      `Check the vendor's status page; roll back or pause ${esc(c.name)} ${esc(c.version)} through MDM.`, [], "--cpu");
  }
  // Each Mac on its own, unless an office-wide item already covers it.
  const solo = (sev, kind, test, title, what, action, color) => { const ms = macs.filter(m => test(m) && !groupHit.has(m.serial)); if (ms.length) add(sev, kind, title(ms), what, action, ms, color); };
  solo(3, "Experience", m => m.score < 70 && m.usual && m.usual.score >= 80, ms => `${ms.length} Mac${ms.length > 1 ? "s" : ""} much worse than usual`, "Scoring under 70 now against 80 or more over the last week: something just changed for these people.", "Call them: ask what they are doing, and open their page for the cause.", "--bad");
  solo(2, "Experience", m => m.score < 70 && !(m.usual && m.usual.score >= 80), ms => `${ms.length} Mac${ms.length > 1 ? "s" : ""} struggling`, "Scoring under 70, as they often do.", "On the Call list already; a new Mac or more memory is the lasting fix.", "--warn");
  solo(2, "Memory", m => m.crit_min >= 2, ms => `${ms.length} Mac${ms.length > 1 ? "s" : ""} out of memory`, "Memory pressure critical: macOS is swapping hard and may close apps.", "Ask them to close heavy apps (browser tabs, containers, video).", "--mem");
  solo(2, "Processes", m => (m.start_rate >= 30 || m.start_peak >= 100) && !((byStarter.get(m.starter || "Unknown") || []).length >= 3), ms => `${ms.length} Mac${ms.length > 1 ? "s" : ""} in a process storm`, "Starting 30+ processes a second: usually a script, build or agent in a loop.", "Open their page: Processes shows what starts them.", "--cpu");
  solo(3, "Storage", m => m.free_gb != null && m.free_gb < 5, ms => `${ms.length} disk${ms.length > 1 ? "s" : ""} almost full`, "Under 5 GB free: apps fail to save, updates fail, and the Mac slows down.", "Clean up today: their page lists the biggest folders.", "--lan");
  solo(2, "Heat", m => m.hot_min >= 5, ms => `${ms.length} Mac${ms.length > 1 ? "s" : ""} running hot`, "Slowing themselves down to cool off.", "Check the busiest app, and that the vents are clear.", "--heat");
  solo(2, "Network", m => m.loss >= 5 || m.dnsfail >= 3 || m.lat >= 150, ms => `${ms.length} Mac${ms.length > 1 ? "s" : ""} with network trouble`, "Packet loss over 5%, failing name lookups or internet round trips over 150 ms.", "If they share a place, check that network; otherwise Wi-Fi or home router.", "--net");
  solo(1, "Battery", m => m.battery_pct != null && m.battery_pct <= 10, ms => `${ms.length} Mac${ms.length > 1 ? "s" : ""} about to run flat`, "Battery at 10% or less.", "Remind them to plug in before a call.", "--good");
  items.sort((a, b) => b.sev - a.sev || b.ms.length - a.ms.length);
  const hi = items.filter(x => x.sev === 3).length, med = items.filter(x => x.sev === 2).length;
  const affected = new Set(items.flatMap(x => x.ms.map(m => m.serial))).size;
  view().innerHTML = pageHead("Urgent Attention", `What needs someone now, across the estate, in ${win}. Updated ${new Date().toLocaleTimeString(undefined, { timeZone: tz(), hour: "2-digit", minute: "2-digit" })}; refreshes every minute.`,
    segBtns([[10, "10 minutes"], [60, "1 hour"], [1440, "1 day"], [10080, "1 week"], [43200, "1 month"]], urgentMin, "min")) + `
    <div class="grid g4">
      <div class="card kpi tone-bad"><div class="l">High</div><div class="v">${hi}</div><div class="s">Act now: many people, or one badly</div></div>
      <div class="card kpi tone-warn"><div class="l">Medium</div><div class="v">${med}</div><div class="s">Look at today</div></div>
      <div class="card kpi pick" ${drill(`People affected, ${win}`, macs.filter(m => items.some(x => x.ms.includes(m))), m => items.filter(x => x.ms.includes(m)).map(x => `<span class="fpill s${x.sev}">${x.kind}</span>`).join(" "), "Everyone in at least one item below.")}><div class="l">People affected</div><div class="v">${affected}</div><div class="s">of ${macs.length} Macs reporting in ${win}</div></div>
      <div class="card kpi"><div class="l">Fleet score now</div><div class="v ${scoreClass(fleetScore(macs))}">${f0(fleetScore(macs))}</div><div class="s">Average over ${win}</div></div>
    </div>
    ${items.length ? items.map(x => `<div class="card urg s${x.sev}" style="--c:var(${x.color})">
      <div class="urg-head"><span class="sev s${x.sev}">${SEV[x.sev]}</span><span class="urg-kind">${x.kind}</span><h2>${x.title}</h2></div>
      <p>${x.what}</p><p class="fix"><b>Do:</b> ${x.action}</p>
      ${x.ms.length ? `<ul class="urg-people" data-n="6">${x.ms.sort((a, b) => a.score - b.score).map(m => `<li><a href="#mac/${esc(m.serial)}">${avatar(m.person)}<span><b>${esc(m.person)}</b><span class="sub">${esc(grp(m))} · ${badge(m.score)}${m.usual ? ` <span class="muted">usually ${f0(m.usual.score)}</span>` : ""}</span></span></a></li>`).join("")}</ul>` : ""}</div>`).join("")
      : `<div class="card allclear"><h2>All clear</h2><p>Nothing needs attention in ${win}. ${macs.length ? `${macs.length} Macs reported.` : "No Macs reported: it may be night or a weekend."}</p></div>`}`;
  view().querySelectorAll("[data-min]").forEach(b => b.onclick = () => {
    if (b.classList.contains("on") || b.closest(".busy")) return;
    urgentMin = +b.dataset.min;
    // Answer the click at once: the longer windows take a few seconds to add up.
    view().querySelectorAll("[data-min]").forEach(x => x.classList.toggle("on", x === b));
    b.closest(".seg, div").classList.add("busy");
    const h = view().querySelector(".pagehead p, .hero p, p"); if (h) h.textContent = `Adding up ${b.textContent.toLowerCase()} across the estate…`;
    view().querySelectorAll(".card").forEach(c => c.classList.add("stale"));
    urgentView().catch(e => { if (!quietErr(e)) view().innerHTML = `<div class="card error">${esc(e.message)}</div>`; });
  });
  polish();
  // One timer at a time (a redraw clears the last), stopped when the page is left.
  clearInterval(urgentTimer);
  urgentTimer = setInterval(() => { if (location.hash === "#urgent" && !document.hidden) urgentView().catch(() => { }); else clearInterval(urgentTimer); }, 60000);
}

// ---------------- Processes: short-lived process impact ----------------
const BANDS = ["Under 3", "3 to 10", "10 to 30", "30 to 100", "100 or more"];
async function processesView() {
  const [{ macs }, a] = await Promise.all([careData(), api("apps")]);
  const withRate = macs.filter(m => m.start_rate != null);
  if (!withRate.length) { view().innerHTML = pageHead("Processes", "Short-lived processes across the estate.") + `<div class="card"><p class="empty">No process-start data yet. Macs send it from System Sentinel 1.0.15 on.</p></div>`; return; }
  const w = withRate.map(m => m.reports || 0);
  const stormMacs = withRate.filter(stormy).sort((x, y) => (y.storm_pct || 0) - (x.storm_pct || 0));
  const stormShare = avgOf(withRate.map(m => m.storm_pct || 0), w);
  const sc = withRate.filter(m => m.storm_score != null && m.calm_score != null);
  const cost = sc.length ? avgOf(sc.map(m => m.calm_score - m.storm_score)) : null;
  const bands = (a.startbands || []).map(b => ({ band: num(b.band), reports: num(b.reports), macs: num(b.macs), score: num(b.score), kernel: num(b.kernel), maccpu: num(b.maccpu) })).sort((x, y) => x.band - y.band);
  const allRep = bands.reduce((t, b) => t + b.reports, 0) || 1;
  const starters = (a.starters || []).map(s => ({ name: s.name, macs: num(s.macs), reports: num(s.reports), rate: num(s.rate), peak: num(s.peak), kernel: num(s.kernel), maccpu: num(s.maccpu), score: num(s.score), storm: num(s.storm_reports) }));
  view().innerHTML = pageHead("Processes", `Short-lived processes: scripts, helpers, updaters and agents that start, run for a moment and exit, thousands of times. ${periodText().replace(/^t/, "T")}.`) + `
    <div class="grid g4">
      <div class="card kpi"><div class="l">Typical Mac</div><div class="v">${f1(avgOf(withRate.map(m => m.start_rate), w))}<small>/s</small></div><div class="s">New processes a second, averaged over time in use</div></div>
      <div class="card kpi pick ${stormMacs.length ? "tone-warn" : ""}" ${drill("Macs with process storms", stormMacs, m => `${esc((m.starters[0] || {}).name || "")} · ${f0(m.storm_pct)}% of the time`, "30+ new processes a second for 5% of the time or more.")}><div class="l">Macs with storms</div><div class="v">${stormMacs.length}</div><div class="s">${f0(pctOf(stormMacs.length, withRate.length))}% of the fleet: 30+ a second for 5% of the time</div></div>
      <div class="card kpi"><div class="l">Time in a storm</div><div class="v">${f1(stormShare)}<small>%</small></div><div class="s">Of all the fleet's time in use</div></div>
      <div class="card kpi ${cost >= 5 ? "tone-bad" : ""}"><div class="l">What a storm costs</div><div class="v">${cost == null ? "–" : f0(cost)}<small> pts</small></div><div class="s">Score lost while one runs</div></div>
    </div>
    <div class="card accent" style="--c:var(--cpu)">${cardHead("Score as process starts climb", "Every 2-minute report, by how many processes a second started. Bar height is the average score; the label is the share of all reports.")}
      ${explain("Each column groups reports by start rate. The kernel share is processor time spent starting processes, which no app's own usage shows.", "Starting a process costs far more than running one: a Mac starting 100 a second spends a large share of its processor on the kernel, and the person sees beachballs with no app to blame.")}
      <div class="bandchart">${bands.map(b => `<div class="band"><span class="sub">${f0(pctOf(b.reports, allRep))}% of reports</span><span class="bar"><i class="${scoreClass(b.score)}" style="height:${Math.max(4, b.score)}%"></i></span>${badge(b.score)}<b>${BANDS[b.band]}/s</b><span class="sub">kernel ${f0(b.kernel)}% · ${b.macs} Mac${b.macs === 1 ? "" : "s"}</span></div>`).join("")}</div></div>
    <div class="grid g2">
      <div class="card accent" style="--c:var(--heat)">${cardHead(`Who starts them ${count(starters.length)}`, "Across the estate. Rate is the estimated processes a second each starter adds while it is active.")}
        ${explain("The programs that launch the most processes, on how many Macs, and how the Mac scores while they do it.", "A starter on many Macs is one fix (an MDM policy, an updater schedule); one on a single Mac is a conversation with that person.")}
        ${barList(starters.slice(0, 12).map(s => ({ ...s, name: s.name })), s => s.rate * s.macs, s => `${f1(s.rate)}/s`, "--heat", s => `${s.macs} Mac${s.macs === 1 ? "" : "s"} · peak ${f0(s.peak)}/s · ${STARTER_REMOTE.test(s.name) ? "fix remotely" : "ask the person"}`)}</div>
      <div class="card accent" style="--c:var(--bad)">${cardHead(`Macs with the most storms ${count(stormMacs.length)}`, "Share of their time in use starting 30 or more processes a second.")}
        ${explain("People whose Macs keep starting processes: usually a build or sync script, a stuck helper, or an agent in a loop.", "Their Mac stalls in bursts they cannot explain. Fix the starter and the beachballs go.")}
        ${stormMacs.length ? `<ul class="people">${stormMacs.map(m => personRow(m, `<span class="muted">${esc((m.starters[0] || {}).name || "")}</span> ${f0(m.storm_pct)}% · ${f1(m.start_rate)}/s`)).join("")}</ul>` : `<p class="empty">No Mac had a storm in this period.</p>`}</div>
    </div>
    <div class="card">${cardHead("Every starter", "Click a column to sort.")}<div id="t"></div></div>`;
  table($("#t"), starters, [
    { key: "name", label: "Started by", fmt: s => `<b>${esc(s.name)}</b><span class="sub">${STARTER_REMOTE.test(s.name) ? "Agent or updater: fix remotely" : "Run by the person or their tools"}</span>` },
    { key: "macs", label: "Macs", num: true, fmt: s => `${s.macs} <span class="muted">${f0(pctOf(s.macs, macs.length))}%</span>` },
    { key: "rate", label: "Rate", num: true, fmt: s => `${f1(s.rate)}/s` }, { key: "peak", label: "Peak", num: true, fmt: s => `${f0(s.peak)}/s` },
    { key: "kernel", label: "Kernel", num: true, fmt: s => `${f0(s.kernel)}%` }, { key: "maccpu", label: "Mac processor", num: true, fmt: s => `${f0(s.maccpu)}%` },
    { key: "score", label: "Score meanwhile", num: true, fmt: s => badge(s.score) },
    { key: "storm", label: "Storm reports", num: true, fmt: s => f0(s.storm) },
  ], { sort: "macs", dir: -1, click: s => showMacs(`Started by ${s.name}`, macs.filter(m => (m.starters || []).some(x => x.name === s.name)), m => { const x = m.starters.find(x => x.name === s.name); return `${f1(x.rate)}/s`; }, "Macs where it starts processes, fastest first.") });
  polish();
}

// ---------------- Security tooling ----------------
let secImpactApp = null;
// Fetch the other ranges in the background once a page has drawn, so the range buttons answer at once.
function prefetch(path, list) {
  setTimeout(() => list.reduce((p, params) => p.then(() => api(path, params).catch(() => {})), Promise.resolve()), 400);
}
// Any range or window button: show the choice straight away while the numbers load.
document.addEventListener("click", e => {
  const b = e.target.closest("[data-pr],[data-hmo]");
  if (!b || b.classList.contains("on")) return;
  b.parentElement.querySelectorAll("button").forEach(x => x.classList.toggle("on", x === b));
  b.parentElement.classList.add("busy");
  b.closest(".card, .pagehead, header")?.querySelectorAll(".card, .stack-chart, svg").forEach(c => c.classList.add("stale"));
}, true);
// One scale for every tool, in share of one core, so rows can be compared.
const SEC_HEAT = [[0, "#bbf7d0", "Under 2%"], [2, "#fde68a", "2–5%"], [5, "#fbbf24", "5–10%"], [10, "#f97316", "10–20%"], [20, "#dc2626", "20% or more"]];
const secHeat = v => SEC_HEAT.reduce((c, [lo, col]) => v >= lo ? col : c, SEC_HEAT[0][1]);
let secMonths = 12, secVerTool = null;
async function securityView() {
  const [{ macs }, sec, net] = await Promise.all([careData(), api("security"), orElse(api("network"), { paths: [] })]);
  SEC_CUSTOM = sec.custom || [];
  const total = macs.length || 1;
  const tools = (sec.tools || []).map(t => ({ ...t, ...secTool(t.name), macs: num(t.macs), reports: num(t.reports), versions: num(t.versions), cpu: num(t.cpu), cpu95: num(t.cpu95), cpumax: num(t.cpumax), mem: num(t.mem), pagein_h: num(t.pagein_h), net_h: num(t.net_h), score: num(t.score), maccpu: num(t.maccpu) }));
  const redrawTools = () => { $("#sectools").outerHTML = secToolsCard(); wireSecTools(redrawTools); };
  if (!tools.length) { view().innerHTML = pageHead("Security", "Security tooling across the estate.") + `<div class="card"><p class="empty">No known security tools were seen in this period.</p></div>` + secToolsCard(); wireSecTools(redrawTools); return; }
  // With and without: the same fleet, the Macs running a tool against the ones that don't.
  for (const t of tools) {
    const on = macs.filter(m => (m.security || []).some(x => x.name === t.name)), off = macs.filter(m => !(m.security || []).some(x => x.name === t.name));
    t.with = fleetScore(on); t.without = off.length >= 3 ? fleetScore(off) : null;
    t.withCpu = avgOf(on.map(m => m.cpu_p95)); t.withoutCpu = off.length >= 3 ? avgOf(off.map(m => m.cpu_p95)) : null;
  }
  const loaded = macs.filter(m => m.security && m.security.length);
  const avgLoad = avgOf(loaded.map(m => m.sec_cpu));
  const heavy = loaded.filter(m => m.sec_cpu >= 20).sort((a, b) => b.sec_cpu - a.sec_cpu);
  const doubles = loaded.filter(m => m.sec_double);
  const kinds = Object.keys(SEC_KINDS).map(k => ({ k, tools: tools.filter(t => t.kind === k) })).filter(x => x.tools.length);
  // When each tool works: processor by hour of day.
  const hours = (sec.hours || []).map(h => ({ h: num(h.h), name: h.name, cpu: num(h.cpu) }));
  const heatRows = tools.slice(0, 10).map(t => { const hs = Array.from({ length: 24 }, (_, i) => (hours.find(x => x.h === i && x.name === t.name) || {}).cpu ?? null); return { t, hs, max: Math.max(1, ...hs.filter(v => v != null)) }; });
  // Versions: is the newest version heavier than the one before?
  const vers = (sec.versions || []).map(v => ({ name: v.name, version: v.version, macs: num(v.macs), cpu: num(v.cpu), mem: num(v.mem), score: num(v.score), first: v.first }));
  const verRows = tools.map(t => { const vs = vers.filter(v => v.name === t.name).sort((a, b) => (vlt(a.version, b.version) ? 1 : -1)); return { t, vs }; }).filter(x => x.vs.length > 1);
  // Gateway paths: what the secure web gateway adds to each round trip.
  const paths = new Map();
  for (const r of net.paths || []) { if (r.link === "hotspot") continue; const p = r.path, mn = num(r.minutes); const o = paths.get(p) || { p, min: 0, lat: 0, down: 0 }; o.min += mn; o.lat += num(r.lat) * mn; o.down += num(r.down) * mn; paths.set(p, o); }
  const pathRows = [...paths.values()].map(o => ({ p: o.p, lat: o.lat / o.min, down: o.down / o.min, share: o.min })).sort((a, b) => b.share - a.share);
  const allMin = pathRows.reduce((t, r) => t + r.share, 0) || 1;
  const direct = pathRows.find(r => r.p === "Direct");
  view().innerHTML = pageHead("Security", `Security tooling across the estate: endpoint protection, DLP, web gateways and compliance agents, and what each costs the Macs running it. ${periodText().replace(/^t/, "T")}.`) + `
    <div class="grid g4">
      <div class="card kpi"><div class="l">Tools found</div><div class="v">${tools.length}</div><div class="s">${kinds.map(k => `${k.tools.length} ${SEC_KINDS[k.k].name.toLowerCase()}`).join(" · ")}</div></div>
      <div class="card kpi"><div class="l">Security load per Mac</div><div class="v">${f0(avgLoad)}<small>%</small></div><div class="s">Of one processor core, all security tools together</div></div>
      <div class="card kpi pick ${heavy.length ? "tone-warn" : ""}" ${drill("Heavy security load", heavy, m => `${f0(m.sec_cpu)}% · ${esc(m.security[0].product)}`, "Security tools together use 20% or more of a core.")}><div class="l">Heavy Macs</div><div class="v">${heavy.length}</div><div class="s">Security tools use 20%+ of a core (${f0(pctOf(heavy.length, total))}% of the fleet)</div></div>
      <div class="card kpi pick ${doubles.length ? "tone-bad" : ""}" ${drill("Two scanners", doubles, m => m.security.filter(t => t.kind === "edr").map(t => esc(t.product)).join(" + "), "Two antivirus or EDR products on one Mac.")}><div class="l">Two scanners</div><div class="v">${doubles.length}</div><div class="s">Macs running two antivirus or EDR products</div></div>
    </div>
    <div class="card accent" style="--c:var(--bad)">${cardHead("What each tool costs", "Processor (share of one core, average while running) and memory per Mac, against the fleet without it.")}
      ${explain("Every known security product seen on the Macs, grouped by kind. 'Score with / without' compares the Macs running the tool with those that don't.", "Security tools run on every Mac all day: a few percent each adds up across the estate, and a misconfigured policy (scanning build folders, two scanners) can cost people real time.")}
      ${kinds.map(k => `<h3 class="kind-h" style="--c:var(${SEC_KINDS[k.k].color})">${SEC_KINDS[k.k].name}</h3><div class="sec-rows">${k.tools.map(t => `<div class="sec-row pickrow" ${drill(`${t.product}`, macs.filter(m => (m.security || []).some(x => x.name === t.name)), m => { const x = m.security.find(x => x.name === t.name); return `${esc(x.version || "")} · <b>${f1(x.cpu)}%</b> ${mb(x.mem)}`; }, `Every Mac running ${esc(t.product)}, with its version and what it uses there.`)}>
        <span><b>${esc(t.product)}</b><span class="sub">${t.product !== t.name ? esc(t.name) + " · " : ""}${t.macs} Macs (${f0(pctOf(t.macs, total))}%) · ${t.versions} version${t.versions === 1 ? "" : "s"}, newest ${esc(t.latest)}</span></span>
        <span class="sec-meter" title="Processor"><span class="meter"><i style="width:${Math.min(100, t.cpu * 4).toFixed(0)}%;background:var(${t.cpu >= 10 ? "--bad" : t.cpu >= 5 ? "--warn" : "--good"})"></i></span><b>${f1(t.cpu)}%</b><span class="sub">peak ${f0(t.cpu95)}%</span></span>
        <span><b>${mb(t.mem)}</b><span class="sub">memory</span></span>
        <span>${badge(t.with)}${t.without != null ? `<span class="sub">without: ${f0(t.without)}${t.without - t.with >= 2 ? ` <span class="bad">(-${f0(t.without - t.with)})</span>` : ""}</span>` : `<span class="sub">on nearly every Mac</span>`}</span>
      </div>`).join("")}</div>`).join("")}</div>
    <div class="grid g2">
      <div class="card accent" style="--c:var(--heat)">${cardHead("When they work", "How hard each tool works at each hour of the day, on one scale for all tools: share of one processor core, averaged over the Macs running it.")}
        ${explain("Each row is a tool, each square an hour (Johannesburg time). Grey: the Macs were off or asleep. Green to red: how much processor the tool took then. The figure on the right is its busiest hour.", "Red squares in working hours are scans or agents slowing people down while they work. Move scheduled scans to lunch or after hours.")}
        <div class="heat-legend">${SEC_HEAT.map(([lo, c, l]) => `<span><i style="background:${c}"></i>${l}</span>`).join("")}<span><i style="background:var(--line-2)"></i>Off or asleep</span></div>
        <div class="sec-heat"><span></span>${Array.from({ length: 24 }, (_, i) => `<span class="hh">${i % 3 === 0 ? String(i).padStart(2, "0") : ""}</span>`).join("")}<span class="hh">Busiest</span>
        ${heatRows.map(r => { const pk = r.hs.reduce((b, v, i) => (v ?? -1) > (r.hs[b] ?? -1) ? i : b, 0);
          return `<span class="hn">${esc(r.t.product)}</span>${r.hs.map((v, i) => `<i title="${esc(r.t.product)} ${String(i).padStart(2, "0")}:00 · ${v == null ? "Macs off or asleep" : f1(v) + "% of a core"}" style="background:${v == null ? "var(--line-2)" : secHeat(v)}"></i>`).join("")}<span class="hp"><b>${f0(r.hs[pk] ?? 0)}%</b> at ${String(pk).padStart(2, "0")}:00</span>`; }).join("")}</div></div>
      <div class="card accent" style="--c:var(--net)">${cardHead("Through the web gateway", "Internet round trip and download by path, hotspots left out.")}
        ${explain("Time on each path (direct, or through a gateway such as Zscaler or Netskope) and how fast the internet is on it.", "Every web request goes through the gateway. Extra milliseconds per request add up to slower calls, pages and syncs.")}
        <div class="sec-rows">${pathRows.map(r => `<div class="sec-row paths"><span><b>${esc(r.p)}</b><span class="sub">${f0(pctOf(r.share, allMin))}% of the fleet's time</span></span>
          <span><b>${f0(r.lat)} ms</b><span class="sub">${direct && r.p !== "Direct" ? (Math.round(r.lat - direct.lat) === 0 ? "same as direct" : `${r.lat > direct.lat ? "+" : "−"}${f0(Math.abs(r.lat - direct.lat))} ms on direct`) : "round trip"}</span></span><span><b>${f1(r.down)} Mbps</b><span class="sub">download</span></span></div>`).join("")}</div></div>
    </div>
    <div class="grid g2">
      <div class="card accent" style="--c:var(--bad)">${cardHead(`Two scanners on one Mac ${count(doubles.length)}`, "Two antivirus or EDR products check each other's every file.")}
        ${explain("Macs where more than one endpoint protection product is running.", "Two scanners double the cost of every file opened and process started, and fight over the same files. Keep one.")}
        ${doubles.length ? `<ul class="people">${doubles.map(m => personRow(m, `<span class="muted">${m.security.filter(t => t.kind === "edr").map(t => esc(t.product)).join(" + ")}</span> ${f0(m.sec_cpu)}%`)).join("")}</ul>` : `<p class="empty">None: every Mac runs one scanner.</p>`}</div>
      <div class="card accent" style="--c:var(--warn)">${cardHead(`Heaviest security load ${count(heavy.length)}`, "All security tools together, share of one core.")}
        ${explain("People whose Macs spend the most on security tooling.", "Often a policy that scans developer folders, or an agent stuck re-scanning. Fixing the policy gives them back processor time.")}
        ${heavy.length ? `<ul class="people">${heavy.map(m => personRow(m, `<span class="muted">${esc(m.security[0].product)} ${f0(m.security[0].cpu)}%</span> ${f0(m.sec_cpu)}%`)).join("")}</ul>` : `<p class="empty">No Mac spends 20% of a core on security tools.</p>`}</div>
    </div>
    ${verRows.length ? `<div class="card accent" style="--c:var(--lan)">${cardHead("Versions", "Newest first. A newer version that costs clearly more than the one before is marked.")}
      ${explain("Each tool's versions in use, with what they cost.", "Security agents update themselves. A heavy new version shows up here before people call.")}
      <div class="grid g2">${verRows.map(({ t, vs }) => `<div><h3>${esc(t.product)}</h3><ul class="list">${vs.map((v, i) => { const prev = vs[i + 1]; const worse = prev && v.cpu > prev.cpu * 1.3 && v.cpu - prev.cpu >= 2; return `<li><span><b>${esc(v.version || "unknown")}</b> <span class="muted">${v.macs} Mac${v.macs === 1 ? "" : "s"}</span>${worse ? ` <span class="fpill s3">+${f0(v.cpu - prev.cpu)}% processor</span>` : ""}</span><b>${f1(v.cpu)}% · ${badge(v.score)}</b></li>`; }).join("")}</ul></div>`).join("")}</div></div>` : ""}
    <div class="card accent" style="--c:var(--mem)">${cardHead("Versions over time", "Share of Macs on each version of a tool, each period. Shows how fast updates reach the fleet, and who is left behind.",
      segBtns([[1, "1 month"], [3, "3 months"], [6, "6 months"], [12, "12 months"], [24, "24 months"]], secMonths, "svm"))}
      <div class="pickbar">${segBtns(tools.map(t => [t.name, esc(t.product)]), secVerTool && tools.some(t => t.name === secVerTool) ? secVerTool : tools[0].name, "svt")}</div>
      <div id="sec-vt"><p class="empty">Loading…</p></div></div>
    <div class="card accent" style="--c:var(--accent)" id="secimpact"></div>
    <div class="card">${cardHead("Every tool", "Click a column to sort.")}<div id="t"></div></div>
    ${secToolsCard()}`;
  wireSecTools(redrawTools);
  if (!secVerTool || !tools.some(t => t.name === secVerTool)) secVerTool = tools[0].name;
  const drawVT = () => api("trends", { months: secMonths }).then(tr => { const el = $("#sec-vt"); if (el) versionBars(el, (tr.sec || []).filter(r => r.name === secVerTool).map(r => ({ t: r.t, v: r.version || "unknown", macs: num(r.macs) }))); })
    .catch(e => { if (quietErr(e)) throw e; const el = $("#sec-vt"); if (el) el.innerHTML = `<p class="empty">Could not load: ${esc(e.message)}</p>`; });
  view().querySelectorAll("[data-svt]").forEach(b => b.onclick = () => { secVerTool = b.dataset.svt; b.parentElement.querySelectorAll("button").forEach(x => x.classList.toggle("on", x === b)); drawVT(); });
  view().querySelectorAll("[data-svm]").forEach(b => b.onclick = () => { secMonths = +b.dataset.svm; b.parentElement.querySelectorAll("button").forEach(x => x.classList.toggle("on", x === b)); drawVT(); });
  await drawVT();
  const multiV = tools.filter(t => t.versions > 1).map(t => t.name);
  if (!secImpactApp || !tools.some(t => t.name === secImpactApp)) secImpactApp = multiV[0] || tools[0].name;
  drawImpact($("#secimpact"), secImpactApp, [...multiV, ...tools.map(t => t.name).filter(n => !multiV.includes(n))], a => { secImpactApp = a; }, "Security tool versions over time");
  table($("#t"), tools, [
    { key: "product", label: "Tool", fmt: t => `<b>${esc(t.product)}</b><span class="sub">${SEC_KINDS[t.kind].name}</span>` },
    { key: "macs", label: "Macs", num: true, fmt: t => `${t.macs} <span class="muted">${f0(pctOf(t.macs, total))}%</span>` },
    { key: "cpu", label: "Processor", num: true, fmt: t => `${f1(t.cpu)}%` }, { key: "cpu95", label: "Busiest 5%", num: true, fmt: t => `${f0(t.cpu95)}%` },
    { key: "mem", label: "Memory", num: true, fmt: t => mb(t.mem) }, { key: "pagein_h", label: "Disk reads", num: true, fmt: t => perH(t.pagein_h) },
    { key: "net_h", label: "Network", num: true, fmt: t => perH(t.net_h) }, { key: "with", label: "Score with", num: true, fmt: t => badge(t.with) },
    { key: "without", label: "Without", num: true, fmt: t => t.without == null ? "–" : badge(t.without) },
  ], { sort: "macs", dir: -1, click: t => showMacs(t.product, macs.filter(m => (m.security || []).some(x => x.name === t.name)), m => { const x = m.security.find(x => x.name === t.name); return `${esc(x.version || "")} · <b>${f1(x.cpu)}%</b>`; }, `Every Mac running ${esc(t.product)}.`) });
  polish();
}

// On a person's page: their security tools in detail, and their process starts.
function macSecurityCard(me) {
  if (!me || !me.security || !me.security.length) return "";
  return `<div class="card accent" style="--c:var(--bad)">${cardHead(`Security tooling ${count(me.security.length)}`, `All together ${f0(me.sec_cpu)}% of one processor core while running. Compared with the same tool on a typical Mac.`)}
    ${me.sec_double ? `<div class="callout bad-call"><b>Two scanners:</b> ${me.security.filter(t => t.kind === "edr" && !/jamf protect/i.test(t.name)).map(t => esc(t.product)).join(" and ")} both check every file. Keep one.</div>` : ""}
    <div class="sec-rows">${me.security.map(t => { const x = t.peer ? t.cpu / t.peer : 1; return `<div class="sec-row">
      <span><b>${esc(t.product)}</b><span class="sub">${SEC_KINDS[t.kind].name} · ${esc(t.version || "")}</span></span>
      <span class="sec-meter"><span class="meter"><i style="width:${Math.min(100, t.cpu * 4).toFixed(0)}%;background:var(${t.cpu >= 10 || x >= 2 ? "--bad" : t.cpu >= 5 ? "--warn" : "--good"})"></i></span><b>${f1(t.cpu)}%</b><span class="sub">peak ${f0(t.cpumax)}%</span></span>
      <span><b>${mb(t.mem)}</b><span class="sub">memory</span></span>
      <span>${t.peer != null ? `<b class="${x >= 2 ? "bad" : ""}">${x >= 1.5 ? `${f1(x)}× typical` : "typical"}</b><span class="sub">fleet ${f1(t.peer)}%</span>` : ""}</span></div>`; }).join("")}</div></div>`;
}
function macProcessCard(j, me) {
  const st = (j.starters || []).map(s => ({ name: s.name, rate: num(s.rate), peak: num(s.peak), reports: num(s.reports) }));
  if (!st.length && !(me && me.start_rate)) return "";
  return `<div class="card accent" style="--c:var(--cpu)">${cardHead("Processes started", me && me.start_rate != null ? `${f1(me.start_rate)} new processes a second on average; 30+ a second ${f0(me.storm_pct)}% of the time. Kernel ${f0(me.kernel)}% of the processor.` : "New processes a second, and what started them.")}
    <div class="grid g2"><div id="c-starts"></div><div>${barList(st, s => s.rate, s => `${f1(s.rate)}/s`, "--heat", s => `peak ${f0(s.peak)}/s · ${STARTER_REMOTE.test(s.name) ? "fix remotely" : "ask the person"}`)}</div></div></div>`;
}

// ---------------- charts: stacked columns ----------------
// buckets: [{ t: label, parts: { key: value } }]; keys: [{ k, name, color }]. Hover a column for the numbers.
function stackBars(el, buckets, keys, opts = {}) {
  if (!buckets.length) { el.innerHTML = `<p class="empty">No data for this range.</p>`; return; }
  const tot = b => keys.reduce((a, k) => a + (b.parts[k.k] || 0), 0);
  const fmt = opts.fmt || f0, every = Math.ceil(buckets.length / 12);
  // A y axis with round steps, so the height of a column reads as a number.
  const top = opts.pct ? 100 : Math.max(...buckets.map(tot)) || 1;
  const mag = 10 ** Math.floor(Math.log10(top / 4)), step = [1, 2, 2.5, 5, 10].map(x => x * mag).find(x => x * 4 >= top);
  const max = opts.pct ? 100 : step * Math.ceil(top / step);
  const ticks = Array.from({ length: Math.round(max / step) + 1 }, (_, i) => i * step);
  const yl = v => opts.pct ? `${f0(v)}%` : `${fmt(v)}${opts.unit || ""}`;
  el.innerHTML = `<div class="sc-wrap"><div class="sc-y">${ticks.map(v => `<span style="bottom:${(v / max * 100).toFixed(2)}%">${yl(v)}</span>`).join("")}</div>
    <div class="stack-chart" style="--n:${buckets.length}">${ticks.map(v => `<b class="sc-grid" style="bottom:calc(20px + ${(v / max).toFixed(4)} * (100% - 20px))"></b>`).join("")}${buckets.map((b, i) => {
    const T = tot(b) || 1;
    return `<div class="sc-col" data-i="${i}"><div class="sc-bar" style="height:${(opts.pct ? 100 : tot(b) / max * 100).toFixed(1)}%">${keys.map(k => { const v = b.parts[k.k] || 0; return v ? `<i style="flex:${(opts.pct ? v / T * 100 : v).toFixed(3)};background:${k.color}"></i>` : ""; }).join("")}</div><span class="sc-x">${i % every === 0 ? esc(b.label || b.t) : ""}</span></div>`;
  }).join("")}</div></div><div class="legend">${keys.map(k => `<span class="cause"><i style="background:${k.color}"></i>${esc(k.name)}</span>`).join("")}</div>`;
  el.querySelectorAll(".sc-col").forEach(c => {
    c.onmousemove = e => { const b = buckets[+c.dataset.i], T = tot(b) || 1;
      showTip(e, `<b>${esc(b.label || b.t)}</b>${keys.filter(k => b.parts[k.k]).map(k => `<div><span class="cause"><i style="background:${k.color}"></i>${esc(k.name)}</span>: <b style="display:inline">${fmt(b.parts[k.k])}${opts.unit || ""}</b> <span class="muted">${f0(b.parts[k.k] / T * 100)}%</span></div>`).join("")}<div>Total <b style="display:inline">${fmt(tot(b))}${opts.unit || ""}</b></div>`); };
    c.onmouseleave = hideTip;
  });
}
const PALETTE = ["--cpu", "--mem", "--net", "--heat", "--wifi", "--lan", "--good", "--bad", "--dns", "--warn", "--accent"];
const pal = i => css(PALETTE[i % PALETTE.length]);

// ---------------- Power Management ----------------
let powerRange = 30, powerBy = "gen";
const kwh = wh => wh / 1000;
const fmtE = wh => (wh >= 1e6 ? `${f1(wh / 1e6)} MWh` : wh >= 1000 ? `${f1(wh / 1000)} kWh` : `${f0(wh)} Wh`);
async function powerView() {
  const r = await api("power", { range: powerRange });
  const series = (r.series || []).map(x => ({ t: x.t, macs: num(x.macs), wh: num(x.wh), watts: num(x.watts), aw: num(x.aw), bat: num(x.bat) })).sort((a, b) => a.t.localeCompare(b.t));
  const gens = (r.gens || []).map(x => ({ t: x.t, gen: x.gen, macs: num(x.macs), wh: num(x.wh), watts: num(x.watts) }));
  const groups = (r.groups || []).map(x => ({ ...x, macs: num(x.macs), wh: num(x.wh), watts: num(x.watts), aw: num(x.aw) }));
  const macs = (r.macs || []).map(x => ({ ...x, wh: num(x.wh), watts: num(x.watts), aw: num(x.aw), days: num(x.days) }));
  let tariff = 3, co2 = 0.95;
  try { tariff = +(localStorage.getItem("tariff") || 3); co2 = +(localStorage.getItem("co2") || 0.95); } catch { }
  const total = series.reduce((a, x) => a + x.wh, 0);
  const nMacs = macs.length || 1;
  const perMacDay = avgOf(macs.map(m => m.wh / Math.max(1, m.days)));
  const avgW = avgOf(series.map(x => x.watts), series.map(x => x.aw));
  const hourly = powerRange <= 2, weekly = powerRange > 90;
  const unitT = hourly ? "hour" : weekly ? "week" : "day";
  const T = t => new Date((t.length === 13 ? t.replace(" ", "T") + ":00" : t + "T12:00") + ":00Z");
  const yearWh = perMacDay != null ? perMacDay * 230 * nMacs : null;    // about 230 working days a year
  const keyOf = { gen: "Mac generation", office: "Office", department: "Department" };
  const share = {}; for (const g of groups) { const k = powerBy === "gen" ? g.gen : g[powerBy]; share[k] = share[k] || { wh: 0, aw: 0, macs: new Set() }; share[k].wh += g.wh; share[k].aw += g.aw; }
  const byGroup = Object.entries(share).map(([k, v]) => ({ name: k, wh: v.wh, w: v.aw ? v.wh * 60 / v.aw : null })).sort((a, b) => b.wh - a.wh);
  view().innerHTML = pageHead("Power Management", `Energy the fleet's Macs used while in use, from the power each Mac reports every 2 minutes. Asleep and switched-off time is not counted. Times in ${esc(tz())}.`,
    segBtns([...PERIODS, [182, "6 months"], [365, "12 months"]], powerRange, "pr")) + `
    <div class="grid g4">
      <div class="card kpi tone-accent"><div class="l">Fleet total</div><div class="v">${fmtE(total)}</div><div class="s">${nMacs} Macs over ${powerRange === 1 ? "the last 24 hours" : `the last ${powerRange} days`}</div></div>
      <div class="card kpi"><div class="l">Per Mac a day</div><div class="v">${fmtE(perMacDay || 0)}</div><div class="s">Average on the days each Mac was used</div></div>
      <div class="card kpi"><div class="l">Average draw</div><div class="v">${f1(avgW)}<small> W</small></div><div class="s">While in use</div></div>
      <div class="card kpi"><div class="l">A year at this rate</div><div class="v">${yearWh == null ? "–" : f0(kwh(yearWh))}<small> kWh</small></div><div class="s">≈ ${f0(kwh(yearWh || 0) * tariff)} at <input id="tariff" class="mini-in" type="number" step="0.1" min="0" value="${tariff}" aria-label="Price per kWh"> a kWh · ${f0(kwh(yearWh || 0) * co2)} kg CO₂ at <input id="co2" class="mini-in" type="number" step="0.05" min="0" value="${co2}" aria-label="kg CO2 per kWh"> kg/kWh</div></div>
    </div>
    <div class="card accent" style="--c:var(--heat)">${cardHead(`Fleet energy per ${unitT}`, `Total energy all Macs used each ${unitT}, split by ${keyOf.gen.toLowerCase()}.`)}
      ${explain("The height of each column is the whole fleet's energy that " + unitT + "; colours show which Mac generations used it.", "Older Intel Macs use several times the power of Apple silicon for the same work: replacing them cuts the bill and the heat.")}
      <div id="p-total"></div></div>
    <div class="grid g2">
      <div class="card accent" style="--c:var(--cpu)">${cardHead(`Average per Mac per ${unitT}`, "Energy per Mac reporting, and the average draw while in use.")}<div id="p-avg"></div></div>
      <div class="card accent" style="--c:var(--mem)">${cardHead("Who uses it", "Share of the energy in this range.", segBtns(Object.entries(keyOf), powerBy, "pb"))}
        ${barList(byGroup, x => x.wh, x => fmtE(x.wh), "--heat", x => `${f1(x.w)} W while in use · ${f0(total ? x.wh / total * 100 : 0)}%`)}</div>
    </div>
    <div class="card accent" style="--c:var(--bad)">${cardHead(`Most energy ${count(macs.length)}`, "Macs that used the most in this range. Heavy draw on a light job points at a runaway app or an old Mac.")}<div id="t"></div></div>`;
  view().querySelectorAll("[data-pr]").forEach(b => b.onclick = () => { powerRange = +b.dataset.pr; route(); });
  prefetch("power", [1, 7, 30, 90, 182, 365].map(range => ({ range })));
  view().querySelectorAll("[data-pb]").forEach(b => b.onclick = () => { powerBy = b.dataset.pb; route(); });
  const saveIn = (id, key) => { const i = $("#" + id); if (i) i.onchange = () => { try { localStorage.setItem(key, i.value); } catch { } route(); }; };
  saveIn("tariff", "tariff"); saveIn("co2", "co2");
  const gkeys = [...new Set(gens.map(g => g.gen))].sort((a, b) => (a === "Intel" ? -1 : b === "Intel" ? 1 : a.localeCompare(b))).map((g, i) => ({ k: g, name: g, color: g === "Intel" ? css("--bad") : pal(i) }));
  const ts = series.map(x => x.t);
  stackBars($("#p-total"), ts.map(t => ({ t, label: hourly ? t.slice(11) + ":00" : new Date(t.slice(0, 10) + "T12:00:00Z").toLocaleDateString(undefined, { weekday: powerRange <= 31 ? "short" : undefined, day: "numeric", month: "short", timeZone: "UTC" }), parts: Object.fromEntries(gens.filter(g => g.t === t).map(g => [g.gen, g.wh])) })), gkeys, { fmt: v => fmtE(v), unit: "" });
  lineChart($("#p-avg"), [{ name: "Per Mac", color: css("--cpu"), unit: " Wh", points: series.map(x => [T(x.t), x.wh / Math.max(1, x.macs)]) },
    { name: "Average draw", color: css("--heat"), unit: " W", points: series.map(x => [T(x.t), x.watts]) }], { ...periodAxis(hourly, powerRange), min: 0, fmt: f0, utc: true, gap: (weekly ? 8 : hourly ? 0.2 : 4) * 86400000 });
  table($("#t"), macs, [
    { key: "person", label: "Person", fmt: m => `<a href="#mac/${esc(m.serial)}"><b>${esc(m.person)}</b></a><span class="sub">${esc(m.office)} · ${esc(m.gen)}</span>` },
    { key: "wh", label: "Energy", num: true, fmt: m => fmtE(m.wh) },
    { key: "perday", label: "Per day used", num: true, sort: m => m.wh / Math.max(1, m.days), fmt: m => fmtE(m.wh / Math.max(1, m.days)) },
    { key: "watts", label: "Average draw", num: true, fmt: m => `<span class="${m.watts >= 20 ? "bad" : m.watts >= 12 ? "warn" : ""}">${f1(m.watts)} W</span>` },
    { key: "aw", label: "Time in use", num: true, fmt: m => hrsOf(m.aw / Math.max(1, m.days)) + "/day" },
    { key: "days", label: "Days used", num: true },
  ], { sort: "wh", dir: -1 });
}

// ---------------- Mac types: model and chip, performance over time, make-up over 24 months ----------------
// Model identifiers to the names people use. Unknown ones fall back on the identifier's family.
const MODEL_NAMES = {
  "MacBookAir10,1": "MacBook Air 13\"", "Mac14,2": "MacBook Air 13\"", "Mac14,15": "MacBook Air 15\"", "Mac15,12": "MacBook Air 13\"", "Mac15,13": "MacBook Air 15\"",
  "Mac16,12": "MacBook Air 13\"", "Mac16,13": "MacBook Air 15\"",
  "MacBookPro17,1": "MacBook Pro 13\"", "MacBookPro18,1": "MacBook Pro 16\"", "MacBookPro18,2": "MacBook Pro 16\"", "MacBookPro18,3": "MacBook Pro 14\"", "MacBookPro18,4": "MacBook Pro 14\"",
  "Mac14,7": "MacBook Pro 13\"", "Mac14,5": "MacBook Pro 14\"", "Mac14,9": "MacBook Pro 14\"", "Mac14,6": "MacBook Pro 16\"", "Mac14,10": "MacBook Pro 16\"",
  "Mac15,3": "MacBook Pro 14\"", "Mac15,6": "MacBook Pro 14\"", "Mac15,8": "MacBook Pro 14\"", "Mac15,10": "MacBook Pro 14\"", "Mac15,7": "MacBook Pro 16\"", "Mac15,9": "MacBook Pro 16\"", "Mac15,11": "MacBook Pro 16\"",
  "Mac16,1": "MacBook Pro 14\"", "Mac16,6": "MacBook Pro 14\"", "Mac16,8": "MacBook Pro 14\"", "Mac16,5": "MacBook Pro 16\"", "Mac16,7": "MacBook Pro 16\"",
  "MacBookPro15,1": "MacBook Pro 15\"", "MacBookPro15,2": "MacBook Pro 13\"", "MacBookPro16,1": "MacBook Pro 16\"", "MacBookPro16,2": "MacBook Pro 13\"", "MacBookPro16,3": "MacBook Pro 13\"",
  "Mac14,3": "Mac mini", "Mac14,12": "Mac mini", "Mac16,10": "Mac mini", "Mac16,11": "Mac mini", "Mac13,1": "Mac Studio", "Mac13,2": "Mac Studio", "Mac14,13": "Mac Studio", "Mac14,14": "Mac Studio",
  "Mac15,4": "iMac", "Mac15,5": "iMac", "Mac16,2": "iMac", "Mac16,3": "iMac", "iMac21,1": "iMac", "iMac21,2": "iMac",
};
// "MacBook Pro 16\" · Intel Core i7" instead of "MacBookPro16,2".
function macName(model, chip) { const t = macType(model, chip); return t.chip ? `${t.name} · ${t.chip}` : t.name; }
function macType(model, chip) {
  const name = /^(Apple )?A\d+/.test(chip || "") ? "MacBook Neo" : MODEL_NAMES[model] || (/MacBookAir/.test(model) ? "MacBook Air" : /MacBookPro/.test(model) ? "MacBook Pro" : /iMac/.test(model) ? "iMac" : /Macmini/.test(model) ? "Mac mini" : /MacPro/.test(model) ? "Mac Pro" : model || "Unknown");
  const family = name.replace(/ \d+"$/, "");
  const c = String(chip || "").replace(/^Apple /, "");
  return { family, name, chip: c, sub: `${family} ${c}` };
}
let hwMonths = 12, hwMetric = "score", hwLevel = "sub", hwMix = "family";
const HW_METRICS = { score: ["Experience", "", f0], cpu: ["Processor", "%", f0], mem: ["Memory used", "%", f0], swap_h: ["Swap", " MB/h", f0], watts: ["Power", " W", f1], gpu: ["Graphics", "%", f0], starts: ["Process starts", "/s", f1] };
async function hardwareView() {
  const [{ macs }, h, tr] = await Promise.all([careData(), api("hardware", { months: hwMonths }), orElse(api("trends", { months: hwMonths }), {})]);
  const perf = (h.perf || []).map(r => ({ ...r, ...macType(r.model, r.chip), memgb: num(r.memgb), macs: num(r.macs), reports: num(r.reports), score: num(r.score), cpu: num(r.cpu), mem: num(r.mem), swap_h: num(r.swap_h), watts: num(r.watts), gpu: num(r.gpu), starts: num(r.starts) }));
  const mix = (h.mix || []).map(r => ({ ...r, ...macType(r.model, r.chip), memgb: num(r.memgb), macs: num(r.macs) }));
  for (const m of macs) Object.assign(m, { type: macType(m.model, m.chip) });
  // Family, then chip, then memory: MacBook Air › M2 › 8 GB.
  const stat = ms => ({ n: ms.length, score: fleetScore(ms), mem: avgOf(ms.map(m => m.res.mem)), cpu: avgOf(ms.map(m => m.res.cpu)), net: avgOf(ms.map(m => m.res.net)),
    cpuUse: avgOf(ms.map(m => m.cpu_avg)), memUse: avgOf(ms.map(m => m.mem_used)), slow: avgOf(ms.map(m => m.slow_pct)), crashes: avgOf(ms.map(m => appCrashes(m).n)),
    battery: avgOf(ms.map(m => m.battery)), age: avgOf(ms.map(m => macAge(m))), due: ms.filter(m => (replaceIn(m).bucket ?? 99) <= 3).length });
  // Newest chip first: M3 Max, M3 Pro, M3, M2 … M1, then Intel.
  const chipRank = c => { const g = /M(\d+)/.exec(c); return g ? +g[1] * 10 + (/Ultra/.test(c) ? 3 : /Max/.test(c) ? 2 : /Pro/.test(c) ? 1 : 0) : /i9/.test(c) ? -1 : /i7/.test(c) ? -2 : -3; };
  const group = (ms, key) => { const g = new Map(); for (const m of ms) { const k = key(m); if (!g.has(k)) g.set(k, []); g.get(k).push(m); } return g; };
  const famRows = [...group(macs, m => m.type.family).entries()].map(([f, ms]) => ({
    f, ms, s: stat(ms),
    chips: [...group(ms, m => m.type.sub.replace(f + " ", "")).entries()].map(([c, cms]) => ({
      c, ms: cms, s: stat(cms), mems: [...group(cms, m => f0(m.memgb)).entries()].map(([g, gms]) => ({ g: +g, ms: gms, s: stat(gms) })).sort((a, b) => b.g - a.g),
    })).sort((a, b) => chipRank(b.c) - chipRank(a.c)),
  })).sort((a, b) => b.s.n - a.s.n);
  for (const f of famRows) f.subs = f.chips.flatMap(c => c.mems);
  // Every variant (size and chip), most common first: MacBook Air 15" M2.
  const variants = [...group(macs, m => `${m.type.name} ${m.type.chip}`.trim()).entries()].map(([k, ms]) => ({ k, ms })).sort((a, b) => b.ms.length - a.ms.length || a.k.localeCompare(b.k));
  const best = Math.max(...famRows.flatMap(f => f.subs.map(x => x.s.score)));
  const row = (label, s, cls, ms, title) => `<tr class="${cls} pickrow" ${drill(title, ms, m => `${causeTag(m.cause)} ${badge(m.score)}`, "Every Mac of this type, worst first.")}><td>${label}</td><td class="num">${s.n} <span class="muted">${f0(s.n / Math.max(1, macs.length) * 100)}%</span></td>
    <td class="num">${badge(s.score)}${s.score < best - 4 ? ` <span class="down">▼${f0(best - s.score)}</span>` : ""}</td><td class="num">${badge(s.mem)}</td><td class="num">${badge(s.cpu)}</td><td class="num">${badge(s.net)}</td>
    <td class="num">${f0(s.cpuUse)}%</td><td class="num">${f0(s.memUse)}%</td><td class="num">${f0(s.slow)}%</td><td class="num">${f1(s.crashes)}</td><td class="num">${s.battery == null ? "–" : f0(s.battery) + "%"}</td><td class="num">${s.age == null ? "–" : f1(s.age) + " y"}</td><td class="num">${s.due ? `<span class="fpill s3">${s.due}</span>` : "0"}</td></tr>`;
  view().innerHTML = pageHead("Mac types", `Every kind of Mac in the fleet: how each model, chip and memory copes, ${periodText()}, and how the fleet's make-up changes over time.`) + `
    <p class="hint">Types are worked out from the model each Mac reports, so there is nothing to add or set up: a new kind of Mac appears here with its first report.</p>
    <div class="grid g4">${variants.map((v, i) => `<div class="card kpi accent pick" style="--c:${pal(i)}" ${drill(v.k, v.ms, m => `${f0(m.memgb)} GB ${badge(m.score)}`, `Every ${esc(v.k)} in the fleet.`)}><div class="l">${esc(v.k)}</div><div class="v">${v.ms.length}</div><div class="s">${f0(v.ms.length / Math.max(1, macs.length) * 100)}% of the fleet · score ${badge(fleetScore(v.ms))}</div>
      <div class="kpi-split">${[...new Set(v.ms.map(m => m.memgb))].sort((a, b) => a - b).map(g => `<span>${f0(g)} GB <b>${v.ms.filter(m => m.memgb === g).length}</b></span>`).join("")}</div><div class="s"><u>Show who</u></div></div>`).join("")}</div>
    <div class="card accent" style="--c:var(--cpu)">${cardHead("By type and chip", "Each family, then each chip in it, newest first, then each memory size. ▼ marks a type clearly behind the best. Click ▾ to fold a family.")}
      ${explain("Score and resource scores per kind of Mac, with what they use, how often they are slow, crashes per Mac, battery health, age and how many are due for replacement within 3 months.", "Compare like with like: a MacBook Air M3 against an M2 tells you whether the newer chip is worth it for that work, and which types to stop buying.")}
      <div class="scroll"><table class="keep hwtable"><thead><tr><th>Type</th><th class="num">Macs</th><th class="num">Score</th><th class="num">Memory</th><th class="num">Processor</th><th class="num">Network</th><th class="num">CPU used</th><th class="num">Memory used</th><th class="num">Slow</th><th class="num">Crashes/Mac</th><th class="num">Battery</th><th class="num">Age</th><th class="num">Due ≤3 mo</th></tr></thead>
      <tbody>${famRows.map((f, i) => row(`<button class="fold" data-fam="${i}" aria-label="Fold">▾</button><b>${esc(f.f)}</b> <span class="muted">${f.subs.length} variant${f.subs.length === 1 ? "" : "s"}</span>`, f.s, "fam", f.ms, f.f)
        + f.chips.map(c => c.mems.length > 1
          ? row(`<span class="chipname">${esc(c.c)}</span> <span class="muted">${c.mems.length} memory sizes</span>`, c.s, `hwchip f${i}`, c.ms, `${f.f} ${c.c}`)
            + c.mems.map(x => row(`<span class="subtype">${f0(x.g)} GB</span>`, x.s, `hwsub hwmem f${i}`, x.ms, `${f.f} ${c.c} · ${f0(x.g)} GB`)).join("")
          : row(`<span class="chipname">${esc(c.c)}</span> <span class="subtype">· ${f0(c.mems[0].g)} GB</span>`, c.s, `hwchip f${i}`, c.ms, `${f.f} ${c.c} · ${f0(c.mems[0].g)} GB`)).join("")).join("")}</tbody></table></div></div>
    <div class="card accent" style="--c:var(--heat)">${cardHead("Performance over time", `Each type's daily average, ${periodText()}. Choose the measure, and whether to compare families or chips within them.`)}
      <div class="pickbar">${segBtns(Object.entries(HW_METRICS).map(([k, v]) => [k, v[0]]), hwMetric, "hm")}${segBtns([["family", "Families"], ["sub", "Type + chip"]], hwLevel, "hl")}</div>
      <div id="hw-perf"></div></div>
    <div class="card accent" style="--c:var(--mem)">${cardHead("Fleet make-up over time", "Macs seen each period, by type. Watch Intel shrink and newer chips arrive.",
      segBtns([[1, "1 month"], [3, "3 months"], [6, "6 months"], [12, "12 months"], [24, "24 months"]], hwMonths, "hmo"))}
      <div class="pickbar">${segBtns([["family", "Family"], ["sub", "Type + chip"], ["chip", "Chip"], ["mem", "Memory"]], hwMix, "hx")}<label class="pct-toggle"><input type="checkbox" id="hwpct" ${hwPct ? "checked" : ""}> Show as % of the fleet</label></div>
      <div id="hw-mix"></div></div>
    <div class="card accent" style="--c:var(--lan)">${cardHead("macOS over time", "Macs on each macOS version, each period. Watch a new version arrive and the old ones drain away.",
      segBtns([[1, "1 month"], [3, "3 months"], [6, "6 months"], [12, "12 months"], [24, "24 months"]], hwMonths, "hmo"))}
      ${explain("Every Mac that reported in each day, week or month, by the macOS it was on then.", "Macs left behind on an old version miss security fixes. A long tail here is a job for MDM, or Macs too old to take the update.")}
      <div class="pickbar">${segBtns([["major", "Major version"], ["full", "Exact version"]], osLevel, "osl")}<label class="pct-toggle"><input type="checkbox" id="ospct" ${osPct ? "checked" : ""}> Show as % of the fleet</label></div>
      <div id="hw-os"></div></div>`;
  view().querySelectorAll("[data-osl]").forEach(b => b.onclick = () => { osLevel = b.dataset.osl; hardwareView().then(polish); });
  $("#ospct").onchange = e => { osPct = e.target.checked; hardwareView().then(polish); };
  versionBars($("#hw-os"), (tr.os || []).map(r => ({ t: r.t, v: osLevel === "major" ? `macOS ${major(r.macos)}` : `macOS ${r.macos}`, macs: num(r.macs) })), { pct: osPct, top: osLevel === "major" ? 8 : 10 });
  view().querySelectorAll("[data-fam]").forEach(b => b.onclick = () => { const on = b.textContent === "▾"; b.textContent = on ? "▸" : "▾"; view().querySelectorAll(`tr.f${b.dataset.fam}`).forEach(tr => { tr.hidden = on; }); });
  view().querySelectorAll("[data-hm]").forEach(b => b.onclick = () => { hwMetric = b.dataset.hm; hardwareView().then(polish); });
  view().querySelectorAll("[data-hl]").forEach(b => b.onclick = () => { hwLevel = b.dataset.hl; hardwareView().then(polish); });
  view().querySelectorAll("[data-hmo]").forEach(b => b.onclick = () => { hwMonths = +b.dataset.hmo; hardwareView().then(polish); });
  prefetch("hardware", [1, 3, 6, 12, 24].map(months => ({ months })));
  view().querySelectorAll("[data-hx]").forEach(b => b.onclick = () => { hwMix = b.dataset.hx; hardwareView().then(polish); });
  $("#hwpct").onchange = e => { hwPct = e.target.checked; hardwareView().then(polish); };
  // Over time: weighted by reports, top 8 groups by Macs.
  const gk = r => (hwLevel === "family" ? r.family : r.sub);
  const groupsP = new Map(); for (const r of perf) { const k = gk(r); if (!groupsP.has(k)) groupsP.set(k, new Map()); const t = groupsP.get(k); if (!t.has(r.t)) t.set(r.t, []); t.get(r.t).push(r); }
  const size = k => Math.max(...[...groupsP.get(k).values()].map(rs => rs.reduce((a, r) => a + r.macs, 0)));
  const top = [...groupsP.keys()].sort((a, b) => size(b) - size(a)).slice(0, 8);
  const M = HW_METRICS[hwMetric];
  const T = t => new Date((t.length === 13 ? t.replace(" ", "T") + ":00" : t + "T12:00") + ":00Z");
  lineChart($("#hw-perf"), top.map((k, i) => ({ name: k, color: /Intel/.test(k) ? css("--bad") : pal(i), unit: M[1], points: [...groupsP.get(k).entries()].sort((a, b) => a[0].localeCompare(b[0])).map(([t, rs]) => [T(t), wmean(rs, hwMetric)]) })),
    { ...periodAxis(state.days <= 2), min: hwMetric === "score" ? 50 : 0, max: hwMetric === "score" ? 100 : undefined, fmt: M[2], utc: true, height: 240, gap: 4 * 86400000 });
  // Make-up over time.
  const mk = r => (hwMix === "family" ? r.family : hwMix === "sub" ? r.sub : hwMix === "chip" ? (/Intel/.test(r.chip) ? "Intel" : (r.chip.match(/M\d+/) || [r.chip])[0]) : `${f0(r.memgb)} GB`);
  const tsM = [...new Set(mix.map(r => r.t))].sort();
  const keysM = [...new Set(mix.map(mk))].sort((a, b) => (/Intel/.test(a) ? -1 : /Intel/.test(b) ? 1 : a.localeCompare(b, undefined, { numeric: true })));
  stackBars($("#hw-mix"), tsM.map(t => { const parts = {}; for (const r of mix.filter(r => r.t === t)) parts[mk(r)] = (parts[mk(r)] || 0) + r.macs; return { t, label: t.length === 7 ? t : t.slice(5), parts }; }),
    keysM.map((k, i) => ({ k, name: k, color: /Intel/.test(k) ? css("--bad") : pal(i) })), { pct: hwPct, unit: " Macs" });
}
let hwPct = false, osPct = true, osLevel = "major";

// Versions over time as stacked columns: [{ t, v, macs }] → one column per period, oldest version at the
// bottom. Past `top` versions, the oldest are put together as "Older".
function versionBars(el, rows, { pct = true, top = 8 } = {}) {
  const ts = [...new Set(rows.map(r => r.t))].sort();
  let vs = [...new Set(rows.map(r => r.v))].sort((a, b) => (vlt(a.replace(/^\D+/, ""), b.replace(/^\D+/, "")) ? -1 : 1));
  const older = vs.length > top ? new Set(vs.slice(0, vs.length - top + 1)) : new Set();
  const key = v => (older.has(v) ? "Older" : v);
  vs = [...(older.size ? ["Older"] : []), ...vs.filter(v => !older.has(v))];
  const keys = vs.map((v, i) => ({ k: v, name: v, color: v === "Older" ? css("--muted") : pal(vs.length - 1 - i) }));
  stackBars(el, ts.map(t => { const parts = {}; for (const r of rows) if (r.t === t) parts[key(r.v)] = (parts[key(r.v)] || 0) + r.macs; return { t, label: t.length === 7 ? t : t.slice(5), parts }; }),
    keys, { pct, unit: " Macs" });
}

// ---------------- loading: a pulsing mark, rotating messages and placeholder cards ----------------
const LOAD_MSGS = ["Reading the fleet's reports…", "Adding up every Mac…", "Working out the scores…", "Looking for what changed…", "Nearly there…"];
function loader() {
  clearInterval(loader.t);
  let i = 0;
  loader.t = setInterval(() => { const el = document.getElementById("loadmsg"); if (!el) return clearInterval(loader.t); i = (i + 1) % LOAD_MSGS.length; el.classList.remove("fade"); void el.offsetWidth; el.classList.add("fade"); el.textContent = LOAD_MSGS[i]; }, 1600);
  return `<div class="loader" role="status" aria-live="polite"><div class="pulse"><span></span><span></span><span></span><i></i></div><p id="loadmsg" class="fade">${LOAD_MSGS[0]}</p></div>
    <div class="grid g4 skel">${"<div class='card'><b></b><b></b><b></b></div>".repeat(4)}</div><div class="grid g2 skel">${"<div class='card tall'><b></b><b></b><b></b><b></b></div>".repeat(2)}</div>`;
}

// ---------------- Overview: what stands out, in plain words ----------------
function insightTiles(macs, parts, ctx) {
  // `of` says what the big figure counts: a share of the fleet, of points lost, or Macs.
  const out = [], add = (color, big, of, title, text, href, ms, val) => out.push({ color, big, of, title, text, href, ms, val });
  const n = macs.length || 1, lost = CK.reduce((a, k) => a + (parts[k] || 0), 0) || 1;
  const top = CK.reduce((a, k) => (parts[k] > parts[a] ? k : a), CK[0]);
  if (parts[top] > 0.3) add(`--${top}`, `${f0(parts[top] / lost * 100)}%`, "of the points lost", `${CAUSES[top].name} is the biggest drag`, `Of every point the fleet lost this period, this share was ${CAUSES[top].name.toLowerCase()}. ${CAUSES[top].what}`, "#issues");
  const grp = new Map(); for (const m of macs) { const g = m[state.by] || m.office; if (!grp.has(g)) grp.set(g, []); grp.get(g).push(m); }
  const gs = [...grp.entries()].filter(([, ms]) => ms.length >= 3).map(([g, ms]) => ({ g, s: fleetScore(ms), n: ms.length })).sort((a, b) => a.s - b.s);
  if (gs.length >= 2 && gs[gs.length - 1].s - gs[0].s >= 2) add("--net", `−${f0(gs[gs.length - 1].s - gs[0].s)}`, "points", `${gs[0].g} trails`, `${esc(gs[0].g)} scores ${f0(gs[0].s)} against ${f0(gs[gs.length - 1].s)} in ${esc(gs[gs.length - 1].g)}, ${gs[0].n} Macs.`, "#heat");
  const gens = new Map(); for (const m of macs) { const g = chipGen(m.chip); if (!gens.has(g)) gens.set(g, []); gens.get(g).push(m); }
  const gl = [...gens.entries()].filter(([, ms]) => ms.length >= 2).map(([g, ms]) => ({ g, s: fleetScore(ms), n: ms.length })).sort((a, b) => a.s - b.s);
  if (gl.length >= 2 && gl[gl.length - 1].s - gl[0].s >= 3) add("--cpu", `−${f0(gl[gl.length - 1].s - gl[0].s)}`, "points", `${gl[0].g} Macs fall behind`, `${gl[0].n} ${gl[0].g} Macs score ${f0(gl[0].s)}; ${gl[gl.length - 1].g} scores ${f0(gl[gl.length - 1].s)}. That gap is the case for the refresh.`, "#hardware");
  const starved = macs.filter(m => m.memgb <= 8 && m.res.mem < 85);
  if (starved.length) add("--mem", `${f0(starved.length / n * 100)}%`, `of the fleet: ${starved.length} of ${macs.length} Macs`, "Short of memory", `${starved.length} Macs with 8 GB are swapping to disk. 16 GB would fix most of it.`, "#refresh", starved, m => `memory ${badge(m.res.mem)}`);
  const due = macs.filter(m => (replaceIn(m).bucket ?? 99) === 0);
  if (due.length) add("--bad", `${f0(due.length / n * 100)}%`, `of the fleet: ${due.length} of ${macs.length} Macs`, "Due for replacement now", `${due.length} Macs already hold their people back. ${macs.filter(m => (replaceIn(m).bucket ?? 99) <= 12).length} by twelve months.`, "#refresh", due, m => `<span class="muted">${esc(replaceIn(m).why)}</span>`);
  for (const a of [...(ctx.crashWide || [])].slice(0, 1)) { const k = macs.filter(m => (m.crashBy || {})[a] >= 3).length; add("--heat", `${k}`, k === 1 ? "Mac" : "Macs", `${a} crashing fleet-wide`, `Each crashed 3+ times this period. Fix once: update or roll back through MDM.`, "#apps/crashes", macs.filter(m => (m.crashBy || {})[a] >= 3), m => `${esc(a)} ${f0(m.crashBy[a])}×`); }
  const dbl = macs.filter(m => m.sec_double);
  if (dbl.length) add("--bad", `${dbl.length}`, "Macs with two virus scanners", `They check each other's every file. ${f0(avgOf(dbl.map(m => m.sec_cpu)))}% of a core on security tools on those Macs.`, "#security", dbl, m => `${m.security.filter(t => t.kind === "edr").map(t => esc(t.product)).join(" + ")}`);
  const st = macs.filter(m => typeof stormy === "function" && stormy(m));
  if (st.length) add("--wifi", `${st.length}`, st.length === 1 ? "Mac" : "Macs", "In process storms", `Something keeps starting processes: ${esc(((st[0].starters || [])[0] || {}).name || "a script or agent")} and others.`, "#processes", st, m => `${esc(((m.starters || [])[0] || {}).name || "")} ${f1(m.start_rate)}/s`);
  if (!out.length) return "";
  return `<div class="card insights" style="--c:var(--accent)">${cardHead("What stands out", "The few things worth knowing about the fleet this period, worked out from every Mac's reports. Click one to see the detail.")}
    <div class="tiles">${out.slice(0, 8).map(t => t.ms ? `<div class="tile" ${drill(t.title, t.ms, t.val, t.text, [t.href, "Open the full view"])} style="--c:var(${t.color})"><span class="big">${esc(t.big)}<em class="of">${esc(t.of)}</em></span><b>${esc(t.title)}</b><span>${t.text} <u>Show who</u></span></div>`
      : `<a class="tile" href="${t.href}" style="--c:var(${t.color})"><span class="big">${esc(t.big)}<em class="of">${esc(t.of)}</em></span><b>${esc(t.title)}</b><span>${t.text}</span></a>`).join("")}</div></div>`;
}

// ---------------- drill-down: every summary number opens the Macs behind it ----------------
const DRILL = new Map();
let drillN = 0;
// Returns attributes for a clickable KPI: data-drill plus a role, so the number opens its list.
function drill(title, ms, val, why, page) {
  if (!ms || !ms.length) return `data-empty="1"`;      // nothing behind it: no click, no "Show who"
  const id = "d" + (++drillN);
  DRILL.set(id, { title, ms, val, why, page });
  return `data-drill="${id}" role="button" tabindex="0" title="Show the ${ms.length} Mac${ms.length === 1 ? "" : "s"}"`;
}
function openDrill(id) {
  const d = DRILL.get(id); if (!d) return;
  let dr = document.getElementById("drawer");
  if (!dr) { dr = document.createElement("div"); dr.id = "drawer"; document.body.appendChild(dr); }
  const rows = [...d.ms].sort((a, b) => (a.score ?? 100) - (b.score ?? 100));
  dr.innerHTML = `<div class="dr-back"></div><aside class="dr-panel" role="dialog" aria-label="${esc(d.title)}">
    <div class="dr-head"><div><h2>${esc(d.title)} ${count(rows.length)}</h2>${d.why ? `<p>${d.why}</p>` : ""}</div><button class="dr-x" aria-label="Close">×</button></div>
    <div class="dr-actions">${d.page ? `<a class="btn" href="${d.page[0]}">${esc(d.page[1])} →</a>` : ""}<button class="btn" id="dr-csv">Export CSV</button></div>
    ${rows.length ? `<ul class="people dr-list">${rows.map(m => personRow(m, d.val ? d.val(m) : badge(m.score))).join("")}</ul>` : `<p class="empty">No Macs.</p>`}</aside>`;
  requestAnimationFrame(() => dr.classList.add("open"));
  const close = () => { dr.classList.remove("open"); setTimeout(() => { dr.innerHTML = ""; }, 250); };
  dr.querySelector(".dr-back").onclick = close; dr.querySelector(".dr-x").onclick = close;
  dr.querySelectorAll("a").forEach(a => a.addEventListener("click", close));
  dr.querySelector("#dr-csv").onclick = () => csvDownload(`${d.title.toLowerCase().replace(/[^a-z0-9]+/g, "-")}-${new Date().toISOString().slice(0, 10)}.csv`,
    [["Person", "Serial", "Office", "Department", "Mac", "Chip", "Memory GB", "Score", "Detail"], ...rows.map(m => [m.person, m.serial, m.office, m.department, m.model, m.chip, m.memgb, f0(m.score), d.val ? String(d.val(m)).replace(/<[^>]+>/g, "") : ""])]);
  dr.querySelector(".dr-x").focus();
}
document.addEventListener("click", e => { const t = e.target.closest("[data-drill]"); if (t && !e.target.closest("a")) { e.preventDefault(); openDrill(t.dataset.drill); } });
document.addEventListener("keydown", e => {
  if (e.key === "Escape") { const dr = document.getElementById("drawer"); if (dr && dr.classList.contains("open")) dr.querySelector(".dr-x").click(); }
  if ((e.key === "Enter" || e.key === " ") && e.target.matches && e.target.matches("[data-drill]")) { e.preventDefault(); openDrill(e.target.dataset.drill); }
});

function showMacs(title, ms, val, why, page) { const a = drill(title, ms, val, why, page); openDrill(a.match(/data-drill="(\w+)"/)[1]); }
