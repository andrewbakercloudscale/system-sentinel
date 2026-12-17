// System Sentinel Fleet: the service desk's views.
//   Call list  (#calls)   the proactive team's worklist: who to call, why, and what to do.
//   Inventory and ordering (#refresh) hardware and orders: what to replace, upgrade, repair or hand to someone else.
//   People     (#macs)    help a caller: find them fast; their page opens with a diagnosis.
// Loaded before app.js and uses its helpers (esc, f0, badge, api, fleet, table...) only when a
// view runs. Every finding comes from findings() below, so the call list, the refresh plan and a
// person's diagnosis always agree.

// ---------------- context: what "current" and "normal" mean in this fleet ----------------
// Chip generation to the year it came out: a Mac is at least that old.
const CHIP_YEAR = [[/Intel/i, 2019], [/\bM1\b/, 2020], [/\bM2\b/, 2022], [/\bM3\b/, 2023], [/\bM4\b/, 2024], [/\bM5\b/, 2025], [/\bA18\b/, 2026]];
const chipYear = chip => (CHIP_YEAR.find(([re]) => re.test(chip || "")) || [null, null])[1];
const chipGen = chip => (/Intel/i.test(chip || "") ? "Intel" : /\bA\d+/.test(chip || "") ? "A18 Pro (Neo)" : ((chip || "").match(/\bM\d\b/) || ["Other"])[0]);
const macAge = m => { const y = chipYear(m.chip); return y == null ? null : Math.max(0, new Date().getFullYear() - y); };
const vparts = v => String(v || "").split(/[^0-9]+/).filter(Boolean).map(Number);
const vlt = (a, b) => { const x = vparts(a), y = vparts(b); for (let i = 0; i < Math.max(x.length, y.length); i++) { const d = (x[i] || 0) - (y[i] || 0); if (d) return d < 0; } return false; };
const major = v => vparts(v)[0] || 0;
const perHour = (v, m) => (m.awake_min > 0 ? v / (m.awake_min / 60) : 0);

// Extra per-Mac rows from /api/fleet, onto the Macs fleet() already built.
function attachExtras(macs, j) {
  const by = new Map(macs.map(m => [m.serial, m]));
  for (const r of j.hogs || []) { const m = by.get(r.serial); if (m) Object.assign(m, { cpu_app: r.cpu_app, app_cpu: num(r.cpu), mem_app: r.mem_app, app_mem: num(r.mem) }); }
  for (const r of j.appver || []) { const m = by.get(r.serial); if (m) m.versions = Object.fromEntries(String(r.apps || "").split("|").filter(Boolean).map(x => { const i = x.lastIndexOf("="); return [x.slice(0, i), x.slice(i + 1)]; })); }
  for (const m of macs) { m.crashBy = {}; m.fda = m.fda == null ? null : String(m.fda) === "true"; }
  for (const r of j.crashapps || []) { const m = by.get(r.serial); if (m) m.crashBy[r.name] = num(r.n); }
  for (const m of macs) m.starters = [];
  for (const r of j.starters || []) { const m = by.get(r.serial); if (m) m.starters.push({ name: r.name, rate: num(r.rate), reports: num(r.reports) }); }
  for (const m of macs) m.starters.sort((a, b) => b.rate - a.rate);
}

// Short-lived processes. A Mac starts 1-5 processes a second doing nothing special; 10+ is busy,
// 30+ a storm that costs the kernel (processor time no app shows) and makes the Mac stall.
// Starters the team fixes remotely (updaters, agents, MDM, indexing) versus ones a person runs.
const STARTER_REMOTE = /update|agent|jamf|intune|kandji|mosyle|zscaler|crowdstrike|falcon|sentinelone|defender|netskope|indexing|spotlight|mdm|munki|backup/i;
const stormy = m => (m.storm_pct || 0) >= 5 || (m.start_rate || 0) >= 10;

// Replacement timeline: when each Mac should be replaced, in months from now. Five years is the
// working life; a Mac that already holds its person back is due now, one starting to strain soon.
const LIFE_MONTHS = 60;
const DUE = [{ k: 0, name: "Now", color: "--bad" }, { k: 1, name: "1 month", color: "--due1" }, { k: 3, name: "3 months", color: "--warn" },
  { k: 6, name: "6 months", color: "--due6" }, { k: 12, name: "12 months", color: "--due12" }, { k: 18, name: "18 months", color: "--good" }];
function replaceIn(m) {
  // Every reason carries the month it points to; the earliest decides the bucket and is named first,
  // so the reason always matches the column the Mac sits in.
  const y = chipYear(m.chip), rs = [], gen = chipGen(m.chip);
  const add = (due, text) => rs.push({ due, text });
  const age = y == null ? 99 : LIFE_MONTHS - ((new Date().getFullYear() - y) * 12 + new Date().getMonth() - 5);   // out mid-year
  if (gen === "Intel") add(0, "Intel: replace with Apple silicon");
  else if (age <= 0) add(0, `${gen}, past 5 years`);
  else if (age <= 18) add(age, `${gen}, 5 years old in ${f0(age)} months`);
  const weak = RK.reduce((a, k) => ((m.res[k] ?? 100) < (m.res[a] ?? 100) ? k : a), RK[0]);
  if (m.score < 70) add(0, `struggling now (score ${f0(m.score)}, ${RES[weak].name.toLowerCase()} ${f0(m.res[weak])})`);
  else if (m.memgb <= 8 && m.res.mem < 70) add(0, `${f0(m.memgb)} GB and short of memory now (memory ${f0(m.res.mem)})`);
  else if (m.score < 80 || m.res.mem < 80) add(3, `starting to strain (score ${f0(m.score)}, ${RES[weak].name.toLowerCase()} ${f0(m.res[weak])})`);
  else if (m.memgb <= 8 && m.res.mem < 90) add(6, `${f0(m.memgb)} GB, memory filling up (memory ${f0(m.res.mem)})`);
  if (m.total_gb && m.total_gb <= 256 && m.free_gb / m.total_gb < 0.15) add(12, `${f0(m.total_gb)} GB disk, under 15% free`);
  rs.sort((a, b) => a.due - b.due);
  const due = rs.length ? rs[0].due : 99, b = DUE.find(d => due <= d.k);
  const why = rs.length ? rs[0].text + (rs.length > 1 ? `. Also: ${rs.slice(1).map(r => r.text).join("; ")}` : "") : "";
  return { due, bucket: b ? b.k : null, why };
}

// The fleet's yardsticks: the newest macOS and app versions most Macs could be on.
const OOM = /Out of memory|Jetsam/i;
function careContext(macs) {
  const share = (vals, minShare) => {   // newest value held by at least minShare of those with one
    const c = new Map(); for (const v of vals) if (v) c.set(v, (c.get(v) || 0) + 1);
    const n = vals.filter(Boolean).length;
    return [...c.entries()].filter(([, k]) => k / n >= minShare).map(([v]) => v).sort((a, b) => (vlt(a, b) ? 1 : -1))[0] || null;
  };
  const apps = {};
  for (const m of macs) for (const [a, v] of Object.entries(m.versions || {})) (apps[a] = apps[a] || []).push(v);
  const current = Object.fromEntries(Object.entries(apps).filter(([, vs]) => vs.length >= 5).map(([a, vs]) => [a, share(vs, 0.25)]));
  const macosNew = share(macs.map(m => m.macos), 0.2);
  // An app crashing on many Macs is a fleet problem: fix it once (update, roll back), don't call each person.
  const crashMacs = {};
  for (const m of macs) for (const [a, n] of Object.entries(m.crashBy || {})) if (n >= 3 && !OOM.test(a)) crashMacs[a] = (crashMacs[a] || 0) + 1;
  const crashWide = new Set(Object.entries(crashMacs).filter(([, k]) => k >= Math.max(3, macs.length * 0.1)).map(([a]) => a));
  // The same starter storming on many Macs is one fix (a policy, an updater), not many calls.
  const stormMacs = {};
  for (const m of macs) for (const x of m.starters || []) if (x.rate >= 5) stormMacs[x.name] = (stormMacs[x.name] || 0) + 1;
  const stormWide = new Set(Object.entries(stormMacs).filter(([, k]) => k >= Math.max(3, macs.length * 0.1)).map(([a]) => a));
  return { current, macosNew, macosMajor: major(macosNew), crashWide, stormWide, appNew: share(macs.map(m => m.app), 0.3), score: fleetScore(macs), macs };
}

// ---------------- findings: one list of what is wrong with a Mac, with what to do ----------------
const CATS = {
  experience: { name: "Experience", color: "--bad" },
  hardware: { name: "Hardware", color: "--mem" },
  config: { name: "Configuration", color: "--lan" },
  network: { name: "Network", color: "--net" },
  apps: { name: "Apps", color: "--cpu" },
};
const SEV = { 3: "High", 2: "Medium", 1: "Low" };
// f(cat, sev, title, evidence, action, ask): ask is what to check with the person on a call.
function findings(m, ctx) {
  const out = [], f = (cat, sev, title, why, action, ask, remote) => out.push({ cat, sev, title, why, action, ask, remote });
  const age = macAge(m), gen = chipGen(m.chip), swapH = perHour(m.swapin_mb || 0, m);
  const workDays = Math.max(1, Math.min(state.days, (m.awake_min || 0) / 60 / 8));   // 8-hour days in use
  const oom = Object.entries(m.crashBy || {}).filter(([a]) => OOM.test(a)).reduce((t, [, n]) => t + n, 0);
  const oomTxt = oom >= 2 * workDays ? ` macOS closed apps for lack of memory ${f0(oom)} times.` : "";
  // Experience
  if (m.score < 70) {
    // Name what is struggling, not just that it is.
    const c = m.cause || (typeof topCause === "function" ? topCause(m) : null), cz = c && CAUSES[c];
    f("experience", 3, cz ? `Struggling: ${cz.name.toLowerCase()}` : "Struggling", `Average score ${f0(m.score)}; slow ${f0(m.slow_pct)}% of the time in use${cz ? `, mostly ${cz.name.toLowerCase()} (${f1(m["p_" + c] || 0)} points lost on average). ${cz.what}` : "."}`,
      "Call: the causes below say where to start.", cz ? `Ask what they were doing when it was slow: ${cz.name.toLowerCase()} points at what to check.` : "Ask what feels slow and when it started.");
  }
  else if (m.slow_pct >= 10) f("experience", 2, "Often slow", `Slow (score under 70) ${f0(m.slow_pct)}% of the time in use.`, "Call: check the causes below.", "Ask when it is slowest: mornings, calls, builds?");
  if (m.delta != null && m.delta <= -8) f("experience", 2, "Got worse", `Down ${f0(-m.delta)} points on the period before.`, "Look at What changed on their page.", "Ask if anything changed: an update, a new app, working from somewhere else.");
  // Hardware
  if (gen === "Intel") f("hardware", m.res.cpu < 80 || m.score < 80 ? 3 : 2, "Intel Mac: replace", `${esc(macType(m.model, m.chip).name)} with ${esc(m.chip)}, ${age}+ years old. Apple silicon does the same work at a fraction of the power.`, "Replace with an Apple silicon Mac.", null);
  else if (age != null && age >= 5) f("hardware", 2, "Due for refresh", `${gen} generation, about ${age} years old.`, "Add to the next refresh round.", null);
  if (m.memgb <= 8 && (m.res.mem < 80 || swapH > 60 || oomTxt)) f("hardware", m.res.mem < 70 ? 3 : 2, `${f0(m.memgb)} GB is not enough`, `Memory score ${f0(m.res.mem)}; swaps ${mb(swapH)} an hour back from disk.${oomTxt}`, "Upgrade to 16 GB or more, or hand them a Mac with memory to spare.", "Ask which apps they keep open together.");
  else if (m.res.mem < 70 || oomTxt) f("hardware", 2, "Short of memory", `${f0(m.memgb)} GB; memory score ${f0(m.res.mem)}; swaps ${mb(swapH)} an hour.${oomTxt}`, m.mem_app ? `See if ${esc(m.mem_app)} can be tamed first; otherwise more memory.` : "More memory, or fewer heavy apps at once.", "Ask which apps they keep open together.");
  if (m.memgb >= 32 && m.mem_used < 40 && m.res.mem >= 95) f("hardware", 1, "Over-specified", `${f0(m.memgb)} GB, using ${f0(m.mem_used)}% on average.`, "Candidate to swap with someone short of memory (see Refresh).", null);
  if (m.battery != null && m.battery < 80) f("hardware", m.battery < 70 ? 3 : 2, "Battery worn", `Health ${f0(m.battery)}%${m.cycles ? `, ${f0(m.cycles)} cycles` : ""}.`, "Book a battery service.", "Ask how long it lasts off the charger.");
  else if (m.cycles >= 1000) f("hardware", 1, "Battery near end of life", `${f0(m.cycles)} cycles.`, "Plan a battery service.", null);
  if (m.total_gb && m.total_gb <= 256 && m.free_gb / m.total_gb < 0.15) f("hardware", 2, "Disk too small", `${f0(m.total_gb)} GB disk, ${f0(m.free_gb)} GB free.`, "Bigger disk at refresh; clean up now.", null);
  // Configuration
  if (m.total_gb && (m.free_gb / m.total_gb < 0.1 || (m.days_full != null && m.days_full < 30)))
    f("config", m.free_gb / m.total_gb < 0.05 || m.days_full < 7 ? 3 : 2, "Disk nearly full", `${f0(m.free_gb)} GB free${m.days_full != null ? `, full in about ${f0(m.days_full)} days` : ""}.`, "Clean up: their page lists the biggest folders and what can go.", "Ask about big downloads, videos or old projects.");
  if (m.uptime >= 14 * 24) f("config", m.uptime >= 30 * 24 ? 2 : 1, "Not restarted", `Up ${f0(m.uptime / 24)} days without a restart; updates and memory leaks wait for one.`, "Ask them to restart today.", "Ask them to restart before anything else.");
  if (ctx.macosMajor && major(m.macos) && major(m.macos) < ctx.macosMajor) {
    const behind = ctx.macosMajor - major(m.macos);
    f("config", behind >= 2 ? 3 : 2, `macOS ${major(m.macos)}: ${behind} behind`, `On macOS ${esc(m.macos)}; most of the fleet is on ${esc(ctx.macosNew)}.${gen === "Intel" && behind >= 2 ? " This Intel Mac may not take the newest." : ""}`, gen === "Intel" && behind >= 2 ? "Replace: it will soon miss security updates." : "Push the macOS update through MDM.", null);
  } else if (ctx.macosNew && m.macos && vlt(m.macos, ctx.macosNew)) f("config", 1, "macOS update waiting", `On ${esc(m.macos)}; the fleet is on ${esc(ctx.macosNew)}.`, "Install the update (MDM or Software Update).", null);
  if (m.hot_min >= 20) f("config", 2, "Running hot", `${f0(m.hot_min)} minutes slowed down by heat.`, "Check vents, the surface it sits on, and the busiest app.", "Ask if it sits on a bed or a lap, or in the sun.");
  if (m.fda === false) f("config", 1, "No Full Disk Access", "System Sentinel cannot see every folder, so storage advice is partial.", "Deploy the Full Disk Access profile (PPPC) through MDM.", null);
  if (ctx.appNew && m.app && vlt(m.app, ctx.appNew)) f("config", 1, "System Sentinel out of date", `Version ${esc(m.app)}; the fleet is on ${esc(ctx.appNew)}.`, "Update it (it updates itself unless MDM blocks it).", null);
  const old = Object.entries(m.versions || {}).filter(([a, v]) => ctx.current[a] && vlt(v, ctx.current[a]) && major(v) < major(ctx.current[a]) + (a === "System Sentinel" ? 0 : 1));
  if (old.length) f("config", old.length >= 2 ? 2 : 1, `${old.length} app${old.length > 1 ? "s" : ""} out of date`, old.slice(0, 3).map(([a, v]) => `${esc(a)} ${esc(v)} (fleet ${esc(ctx.current[a])})`).join("; ") + ".", "Update through MDM or the app's own updater.", null);
  // Network
  if (m.weak_pct >= 30 || m.rssi < -70) f("network", m.weak_pct >= 60 ? 3 : 2, "Weak Wi-Fi", `Signal under -70 dBm ${f0(m.weak_pct)}% of the time (average ${f0(m.rssi)} dBm).`, "At home: move closer to the router or add a mesh point. In an office: check access point coverage there.", "Ask where they sit, and whether it is worse at home or in the office.");
  if (m.hotspot_pct >= 20) f("network", 1, "Often on a phone hotspot", `${f0(m.hotspot_pct)}% of the time.`, "Check their home internet; offer a 4G/5G router if they work on the road.", "Ask why they use the hotspot.");
  if (m.lat > 80 || m.loss > 2) f("network", m.loss > 5 || m.lat > 150 ? 3 : 2, "Slow internet path", `Median ${f0(m.lat)} ms to the internet, ${f1(m.loss)}% loss${m.vpn_pct >= 50 ? ", through Zscaler most of the time" : ""}.`, m.lan > 20 ? "Their local network is slow too: start with Wi-Fi or the router." : "The path beyond their router: provider, or the Zscaler node they use.", "Ask if video calls freeze or web pages stall.");
  if (m.dnsfail >= 5) f("network", 2, "Name lookups failing", `${f0(m.dnsfail)} failed DNS lookups.`, "Check the DNS servers on that network or the VPN's DNS settings.", null);
  if (m.res.net < 70 && !out.some(x => x.cat === "network")) f("network", 2, "Network trouble", `Network score ${f0(m.res.net)}.`, "Open their page: the network chart shows when.", "Ask where they were when it was slow.");
  // Apps
  // Real app crashes only (out-of-memory closures count as memory, above), per 8-hour day in use.
  // Medium: 2+ a day and 5+ in all. High: 5+ a day, or one app 3+ a day. Fleet-wide crashers are fixed once, remotely.
  const crashes = Object.entries(m.crashBy || {}).filter(([a]) => !OOM.test(a)).sort((a, b) => b[1] - a[1]);
  const mine = crashes.filter(([a]) => !ctx.crashWide.has(a)), wide = crashes.filter(([a, n]) => ctx.crashWide.has(a) && n >= 3);
  const nMine = mine.reduce((t, [, n]) => t + n, 0);
  if (nMine >= 5 && nMine >= 2 * workDays)
    f("apps", nMine >= 5 * workDays || (mine[0] && mine[0][1] >= 3 * workDays) ? 3 : 2, mine.length === 1 || mine[0][1] >= nMine * 0.6 ? `${esc(mine[0][0])} keeps crashing` : "Apps crashing",
      `${mine.slice(0, 3).map(([a, n]) => `${esc(a)} ${n}×`).join(", ")} over ${f0(workDays)} working day${workDays >= 1.5 ? "s" : ""}.`,
      `Update or reinstall ${esc(mine[0][0])}; check its version is current and reset its settings.`, "Ask what they were doing when it crashed.");
  if (wide.length) f("apps", 2, `${esc(wide[0][0])} crashing fleet-wide`, `${wide.map(([a, n]) => `${esc(a)} ${n}×`).join(", ")}; the same app crashes on many Macs.`,
    `Fix once for everyone: update or roll back ${esc(wide[0][0])} through MDM.`, null, true);
  if (stormy(m)) {
    const top = (m.starters || [])[0], who = top ? top.name : "Something";
    const sev = (m.storm_pct || 0) >= 20 || (m.storm_score != null && m.storm_score < 70) ? 3 : 2;
    const wideS = !!(top && ctx.stormWide && ctx.stormWide.has(who)), remote = wideS || STARTER_REMOTE.test(who);
    const cost = m.storm_score != null && m.calm_score != null && m.calm_score - m.storm_score >= 3 ? ` Score ${f0(m.storm_score)} during storms against ${f0(m.calm_score)} otherwise.` : "";
    f("apps", sev, `Process storm: ${esc(who)}`,
      `${f1(m.start_rate)} new processes a second on average, 30+ a second ${f0(m.storm_pct)}% of the time; the kernel spends ${f0(m.kernel)}% of the processor starting them.${cost} ${(m.starters || []).slice(0, 3).map(x => `${esc(x.name)} ${f1(x.rate)}/s`).join(", ")}.`,
      wideS ? `Fix once for everyone: ${esc(who)} storms on many Macs. Check its MDM policy, schedule or version.`
        : remote ? `Check ${esc(who)}'s configuration or version through MDM; it should not keep starting processes.`
        : /home folder|Shell command/i.test(who) ? "A script or tool of theirs loops: find it with them and fix or schedule it." : `Find out why ${esc(who)} keeps starting processes; update or restart it.`,
      remote ? null : "Ask what scripts, builds or tools they leave running.", remote);
  }
  // Security tooling that costs this Mac clearly more than it costs the rest of the fleet.
  for (const t of m.security || []) if (t.cpu >= 10 || (t.peer != null && t.cpu >= t.peer * 2 && t.cpu >= 5))
    f("apps", t.cpu >= 20 ? 3 : 2, `${esc(t.name)} heavy here`, `${f0(t.cpu)}% of a core while running${t.peer != null ? `; ${f0(t.peer)}% on a typical Mac` : ""}.${t.double ? " Two virus scanners on one Mac check each other's files." : ""}`,
      t.double ? "Remove the second scanner (keep one endpoint protection product)." : `Check ${esc(t.name)}'s policy and version for this Mac; exclude build and cache folders if allowed.`, null, true);
  if (m.app_cpu >= 50) f("apps", m.app_cpu >= 80 ? 2 : 1, `${esc(m.cpu_app)} hogs the processor`, `${f0(m.app_cpu)}% of a core on average while it runs.`, `Check ${esc(m.cpu_app)}'s settings, version or what it is doing; restart it.`, `Ask if ${esc(m.cpu_app)} needs to stay open.`);
  if (m.app_mem >= 4096 && m.memgb <= 16) f("apps", 2, `${esc(m.mem_app)} uses ${mb(m.app_mem)}`, `On a ${f0(m.memgb)} GB Mac.`, `Trim ${esc(m.mem_app)} (tabs, projects, containers) or add memory.`, null);
  // Who acts: a call to the person, a fix the team can push remotely, or a hardware plan.
  for (const x of out) x.how = x.remote ? "remote" : x.cat === "hardware" ? "plan" : x.cat === "config" && !/Disk nearly full|Running hot/.test(x.title) ? "remote" : "call";
  return out.sort((a, b) => b.sev - a.sev);
}
const HOW = { call: "Call", remote: "Fix remotely", plan: "Plan hardware" };
// One number to sort by: how much the person suffers, then what a call could fix, then the rest.
const priority = (m, fs) => Math.max(0, 100 - m.score) * 1.5 + (m.slow_pct || 0) * 2
  + fs.reduce((a, x) => a + (x.how === "call" ? { 3: 8, 2: 3, 1: 1 } : { 3: 2, 2: 1, 1: 0 })[x.sev], 0);
// Worth a call: a high finding a call can fix, a poor experience, or two medium call findings.
const needsCall = (m, fs) => m.score < 80 || (m.slow_pct || 0) >= 8 || fs.some(x => x.how === "call" && x.sev >= 3)
  || (m.score < 90 && fs.filter(x => x.how === "call" && x.sev >= 2).length >= 2);
const sevPill = x => `<span class="fpill s${x.sev} ${x.how}" title="${esc(x.why.replace(/<[^>]+>/g, ""))}"><i style="background:var(${CATS[x.cat].color})"></i>${x.title}</span>`;

// Real app crashes on a Mac (out-of-memory closures left out): how many, and the app crashing most.
const appCrashes = m => { const c = Object.entries(m.crashBy || {}).filter(([a]) => !OOM.test(a)).sort((a, b) => b[1] - a[1]);
  return { n: c.reduce((t, [, n]) => t + n, 0), top: c[0] ? c[0][0] : "", topN: c[0] ? c[0][1] : 0 }; };

// The hardware plan, one action per Mac so the lists add up: replace first; otherwise a Mac with
// more memory (Apple silicon memory cannot be upgraded, so this is also a new Mac); otherwise a
// battery service. "all" is every Mac in one of the three: the Overview's "Needs new hardware".
function hardwarePlan(macs) {
  const has = (m, re, min = 2) => m.fs.some(x => x.cat === "hardware" && x.sev >= min && re.test(x.title));
  const replace = macs.filter(m => has(m, /Intel|refresh/));
  const memory = macs.filter(m => !replace.includes(m) && has(m, /not enough|Short of memory/));
  const battery = macs.filter(m => !replace.includes(m) && !memory.includes(m) && has(m, /Battery/, 1));
  return { replace, memory, battery, all: [...replace, ...memory, ...battery] };
}

async function careData() {
  const [macs, sec] = await Promise.all([fleet(), orElse(api("security"), null)]);
  // Findings are worked out once per answer from the server, not on every page.
  if (macs._care && macs._careSec === sec) return macs._care;
  if (sec) attachSecurity(macs, sec);
  const ctx = careContext(macs);
  for (const m of macs) { m.fs = findings(m, ctx); m.prio = priority(m, m.fs); }
  macs._careSec = sec; macs._care = { macs, ctx };
  return macs._care;
}

// Text that starts with = + - @ (or a tab or return) is a formula to Excel and Sheets: an app or Mac
// name from a report could otherwise run one on the desk's PC. A leading ' keeps it text; plain
// numbers (including negative ones) are left alone.
const unent = s => s.replace(/&(amp|lt|gt|quot|#39);/g, (_, e) => ({ amp: "&", lt: "<", gt: ">", quot: '"', "#39": "'" }[e]));
function csvDownload(name, rows) {
  const q = v => {
    let s = unent(String(v ?? "").replace(/<[^>]+>/g, ""));
    if (/^[=+\-@\t\r]/.test(s) && !/^-?\d+(\.\d+)?$/.test(s)) s = "'" + s;
    return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  };
  const text = rows.map(r => r.map(q).join(",")).join("\r\n");
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob([text], { type: "text/csv" }));
  a.download = name; document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 10000);
}

// ---------------- Call list: the proactive team's worklist ----------------
let callHow = "call", callCat = "all";
async function callsView() {
  const { macs } = await careData();
  const lists = {
    call: macs.filter(m => needsCall(m, m.fs)),
    remote: macs.filter(m => m.fs.some(x => x.how === "remote" && x.sev >= 1)),
    plan: macs.filter(m => m.fs.some(x => x.how === "plan" && x.sev >= 2)),
  };
  const subs = { call: "Struggling, or a problem a conversation can fix", remote: "Updates, restarts and settings to push through MDM", plan: "Replace, upgrade or repair: see Refresh" };
  const scope = m => m.fs.filter(x => (callHow === "call" ? true : x.how === callHow) && (callCat === "all" || x.cat === callCat));
  const rows = lists[callHow].filter(m => scope(m).length).sort((a, b) => b.prio - a.prio);
  const catN = c => lists[callHow].filter(m => m.fs.some(x => x.cat === c && (callHow === "call" || x.how === callHow))).length;
  const kpi = k => `<button class="card kpi pick ${callHow === k ? "on" : ""}" data-h="${k}"><div class="l">${HOW[k]}</div><div class="v">${lists[k].length}</div><div class="s">${subs[k]}</div></button>`;
  const toCall = [...lists.call].sort((a, b) => b.prio - a.prio);
  view().innerHTML = pageHead("Call list", `The proactive team's worklist, ${periodText()}: who to call, what to fix remotely, and what hardware to plan. Click a person for their diagnosis.`,
    `<button class="btn" id="csv">Export CSV</button>`) + `
    <div class="grid g3">${["call", "remote", "plan"].map(kpi).join("")}</div>
    <div class="grid g2 calltop">
      <div class="card">${cardHead("Who to call", "Each dot is one person: how often their Mac was slow (across) against their average score (up is worse). Call the people in the shaded top-right corner first: slow most often, with the lowest scores.")}<div id="wtc"></div></div>
      <div class="card">${cardHead("Start with these", "Who suffers most, then what a call could fix.")}
        <ol class="starts" data-n="6">${toCall.map(m => `<li><a href="#mac/${esc(m.serial)}">${avatar(m.person)}<span class="who"><b>${esc(m.person)}</b><span>${m.fs.filter(x => x.how === "call").slice(0, 2).map(x => x.title).join(" · ") || m.fs.slice(0, 2).map(x => x.title).join(" · ")}</span></span>${badge(m.score)}</a></li>`).join("") || `<li class="empty">Nobody needs a call in this period.</li>`}</ol></div>
    </div>
    <div class="card">${cardHead(`${HOW[callHow]} ${count(rows.length)}`, callHow === "call" ? "Hover a finding for the evidence. Remote fixes and hardware for the same people are listed too." : callHow === "remote" ? "No call needed: push these through MDM. Export the list for the change." : "Hardware to budget for. Refresh has the plan by generation and memory.")}
      <div class="seg" style="margin:4px 0 12px"><button data-c="all" class="${callCat === "all" ? "on" : ""}">All</button>${Object.entries(CATS).map(([k, c]) => catN(k) ? `<button data-c="${k}" class="${callCat === k ? "on" : ""}">${c.name} ${catN(k)}</button>` : "").join("")}</div><div id="t"></div></div>`;
  view().querySelectorAll("[data-h]").forEach(b => b.onclick = () => { callHow = b.dataset.h; callCat = "all"; callsView(); });
  view().querySelectorAll(".seg [data-c]").forEach(b => b.onclick = () => { callCat = b.dataset.c; callsView(); });
  whoToCall($("#wtc"), macs);
  table($("#t"), rows, [
    { key: "person", label: "Person", fmt: m => `<span class="pc">${avatar(m.person)}<span><b>${esc(m.person)}</b><span class="sub">${esc(m[state.by] || m.office)}</span></span></span>` },
    { key: "model", label: "Mac", fmt: m => `${esc(chipGen(m.chip))} · ${f0(m.memgb)} GB<span class="sub">macOS ${esc(m.macos)}</span>` },
    { key: "score", label: "Score", num: true, fmt: m => badge(m.score) },
    { key: "fs", label: "Why", sort: m => scope(m).length, fmt: m => `<span class="fpills">${scope(m).slice(0, 4).map(sevPill).join("")}${scope(m).length > 4 ? `<span class="muted">+${scope(m).length - 4}</span>` : ""}</span>` },
    { key: "next", label: "Next step", sort: m => scope(m)[0]?.action, fmt: m => esc((scope(m)[0]?.action || "").replace(/<[^>]+>/g, "")) },
    { key: "prio", label: "Priority", num: true, fmt: m => f0(m.prio) },
  ], { sort: callHow === "call" ? "prio" : "fs", dir: -1, click: m => { location.hash = `#mac/${m.serial}`; } });
  $("#csv").onclick = () => csvDownload(`${callHow}-list-${new Date().toISOString().slice(0, 10)}.csv`, [
    ["Person", "Serial", "Office", "Department", "Mac", "Chip", "Memory GB", "macOS", "Score", "Priority", "Findings", "Next steps"],
    ...rows.map(m => [m.person, m.serial, m.office, m.department, m.model, m.chip, m.memgb, m.macos, f0(m.score), f0(m.prio),
      scope(m).map(x => `${SEV[x.sev]}: ${x.title}`).join("; "), scope(m).map(x => x.action).join(" | ")])]);
}

// ---------------- Refresh: replace, upgrade, repair, reallocate ----------------
async function refreshView() {
  const [{ macs }, jn] = await Promise.all([careData(), orElse(api("joiners"), { first: [] })]);
  const first = jn.first || [];
  const { replace, memory, battery } = hardwarePlan(macs);
  const spare = macs.filter(m => m.fs.some(x => /Over-specified/.test(x.title))).sort((a, b) => b.memgb - a.memgb);
  // Pair the most over-specced with the most memory-starved.
  const starved = [...memory].sort((a, b) => a.res.mem - b.res.mem);
  const pairs = spare.slice(0, starved.length).map((s, i) => [s, starved[i]]);
  const groupBy = (key, order) => {
    const g = new Map(); for (const m of macs) { const k = key(m); if (!g.has(k)) g.set(k, []); g.get(k).push(m); }
    return [...g.entries()].map(([k, ms]) => ({ k, ms, n: ms.length, score: fleetScore(ms), cpu: avgOf(ms.map(m => m.res.cpu)), mem: avgOf(ms.map(m => m.res.mem)), slow: avgOf(ms.map(m => m.slow_pct)) }))
      .sort((a, b) => order.indexOf(a.k) - order.indexOf(b.k));
  };
  const gens = groupBy(m => chipGen(m.chip), ["Intel", "M1", "M2", "M3", "M4", "M5", "Other"]);
  const mems = groupBy(m => `${f0(m.memgb)} GB`, ["8 GB", "16 GB", "18 GB", "24 GB", "32 GB", "36 GB", "48 GB", "64 GB", "96 GB", "128 GB"]);
  const best = Math.max(...gens.map(g => g.score));
  const worst = gens.reduce((a, g) => (g.score < a.score ? g : a), gens[0] || { score: 0 });
  const genRows = rows => `<div class="gens">${rows.map(g => `<div class="gen pickrow" ${drill(`${g.k} Macs`, g.ms, m => `${causeTag(m.cause)} ${badge(m.score)}`, `Every ${g.k} Mac, worst first.`)}><b>${esc(g.k)}</b><span class="muted">${g.n} Mac${g.n > 1 ? "s" : ""}</span>
    <div class="meter"><i style="width:${f0(g.score)}%;background:var(--${g.score >= 85 ? "good" : g.score >= 70 ? "warn" : "bad"})"></i></div>${badge(g.score)}
    <span class="sub">processor ${f0(g.cpu)} · memory ${f0(g.mem)} · slow ${f0(g.slow)}% of the time</span></div>`).join("")}</div>`;
  const kpi = (label, ms, sub) => `<div class="card kpi pick" ${drill(label, ms, m => m.fs.filter(x => x.cat === "hardware").map(sevPill).join(" ") || badge(m.score), sub)}><div class="l">${label}</div><div class="v ${ms.length ? "" : "good"}">${ms.length}</div><div class="s">${sub}. <u>Show who</u></div></div>`;
  const list = (ms, val) => ms.length ? `<ul class="people">${ms.map(m => personRow(m, val(m))).join("")}</ul>` : `<p class="empty">None.</p>`;
  view().innerHTML = pageHead("Inventory and ordering", `What to order and when, for replacements and new joiners; and what to replace, upgrade, repair or hand on, from how each Mac copes with its person's work, ${periodText()}.`, `<button class="btn" id="csv">Export CSV</button>`) + `
    <div class="grid g4">${kpi("Replace", replace, "Intel, or 5+ years old")}${kpi("New Mac, more memory", memory, "Swapping and under pressure; memory can't be added")}${kpi("Battery service", battery, "Worn or near end of life")}${kpi("Over-specified", spare, "32 GB+ and barely used: could go to someone else")}</div>
    <div class="callout recon"><b>${replace.length + memory.length + battery.length} Macs need hardware</b> = ${replace.length} to replace + ${memory.length} for a Mac with more memory + ${battery.length} for a battery service. Each Mac is counted once, in its first list: a Mac being replaced is not also counted for memory or battery.</div>
    ${forecastCard(macs, first)}
    ${refreshTimeline(macs)}
    <div class="grid g2">
      <div class="card">${cardHead("Experience by Mac generation", "Average score and resource scores for each chip generation.")}${genRows(gens)}
        ${gens.length > 1 && best - worst.score >= 3 ? `<div class="callout"><b>${esc(worst.k)}</b> Macs score ${f0(worst.score)}, ${f0(best - worst.score)} points under the best generation. That gap is the case for the refresh.</div>` : ""}</div>
      <div class="card">${cardHead("Experience by memory", "Too little memory shows as a lower memory score and more slow time.")}${genRows(mems)}</div>
    </div>
    <div class="grid g3">
      <div class="card">${cardHead(`Replace ${count(replace.length)}`, "Oldest and worst first.", "", "h3")}${list(replace.sort((a, b) => a.score - b.score), m => `${esc(chipGen(m.chip))} ${badge(m.score)}`)}</div>
      <div class="card">${cardHead(`New Mac with more memory ${count(memory.length)}`, "Memory in Apple silicon Macs cannot be upgraded: replace with at least double.", "", "h3")}${list(memory.sort((a, b) => a.res.mem - b.res.mem), m => `${f0(m.memgb)} GB → ${f0(Math.max(16, m.memgb * 2))} GB ${badge(m.res.mem)}`)}</div>
      <div class="card">${cardHead(`Battery service ${count(battery.length)}`, "Health under 80%, or 1,000+ cycles.", "", "h3")}${list(battery.sort((a, b) => (a.battery ?? 100) - (b.battery ?? 100)), m => `${m.battery == null ? "–" : f0(m.battery) + "%"} · ${f0(m.cycles)} cycles`)}</div>
    </div>
    <div class="card">${cardHead(`Swap instead of buy ${count(pairs.length)}`, "Over-specified Macs that could go to someone starved of memory, before buying new ones.")}
      ${pairs.length ? `<div class="pairs">${pairs.map(([s, n]) => `<div class="pair"><a href="#mac/${esc(s.serial)}">${avatar(s.person)}<span><b>${esc(s.person)}</b><span class="sub">${f0(s.memgb)} GB, uses ${f0(s.mem_used)}%</span></span></a><span class="arrow">⇄</span><a href="#mac/${esc(n.serial)}">${avatar(n.person)}<span><b>${esc(n.person)}</b><span class="sub">${f0(n.memgb)} GB, memory score ${f0(n.res.mem)}</span></span></a></div>`).join("")}</div>` : `<p class="empty">No over-specced Mac to hand on in this period.</p>`}</div>`;
  view().querySelectorAll("[data-due]").forEach(b => b.onclick = () => { dueOn = +b.dataset.due; refreshView().then(polish); });
  wireForecast(macs, () => { const y = scrollY; refreshView().then(() => { polish(); scrollTo(0, y); }); }, first);
  $("#csv").onclick = () => csvDownload(`refresh-${new Date().toISOString().slice(0, 10)}.csv`, [
    ["Action", "Person", "Serial", "Office", "Mac", "Chip", "Memory GB", "Score", "Memory score", "Battery %", "Cycles", "Why", "Replace in (months)", "Replacement reason"],
    ...[["Replace", replace], ["More memory", memory], ["Battery service", battery], ["Over-specified", spare]].flatMap(([a, ms]) => ms.map(m =>
      [a, m.person, m.serial, m.office, m.model, m.chip, m.memgb, f0(m.score), f0(m.res.mem), m.battery ?? "", m.cycles ?? "",
        m.fs.filter(x => x.cat === "hardware").map(x => x.title).join("; "), (r => r.bucket ?? "later")(replaceIn(m)), replaceIn(m).why]))]);
}

// ---------------- Help a caller: the diagnosis at the top of a person's page ----------------
const ASK = {
  experience: ["What feels slow, and since when?", "Is it slow all the time, or at certain times (calls, builds, mornings)?"],
  hardware: ["Which apps do you keep open together?", "How long does the battery last off the charger?"],
  config: ["When did you last restart?", "Have you seen update prompts you skipped?"],
  network: ["Are you at home, in an office or on a hotspot?", "Do video calls freeze, or do web pages stall?", "Is it worse in one room or one office?"],
  apps: ["What were you doing when it crashed or froze?", "Does closing one app make it better?"],
};
// Score before and after a moment, from the timeline (up to a day either side).
function beforeAfter(tl, t) {
  const at = +new Date(t), day = 86400000;
  const pick = (a, b) => tl.filter(r => +r.t >= a && +r.t < b && num(r.score) != null);
  const w = rs => avgOf(rs.map(r => num(r.score)), rs.map(r => num(r.reports) || 1));
  const b = pick(at - day, at), a = pick(at, at + day);
  return b.length && a.length ? { before: w(b), after: w(a) } : null;
}
function versionChanges(changes, tl) {
  const by = new Map();
  for (const c of changes || []) { if (!by.has(c.name)) by.set(c.name, []); by.get(c.name).push(c); }
  const out = [];
  for (const [name, vs] of by) {
    if (vs.length < 2) continue;
    vs.sort((a, b) => a.first.localeCompare(b.first));
    for (let i = 1; i < vs.length; i++) out.push({ name, from: vs[i - 1].version, to: vs[i].version, at: vs[i].first, os: vs[i].kind === "os", ...(beforeAfter(tl, vs[i].first) || {}) });
  }
  return out.sort((a, b) => b.at.localeCompare(a.at));
}
// Peers: Macs with the same chip and memory. Is it this Mac, or every Mac like it?
function peerCompare(me, macs) {
  const peers = macs.filter(m => m.serial !== me.serial && m.chip === me.chip && m.memgb === me.memgb);
  if (peers.length < 2) return null;
  const avg = k => avgOf(peers.map(m => (k === "score" ? m.score : m.res[k])));
  return { n: peers.length, score: avg("score"), mem: avg("mem"), cpu: avg("cpu"), net: avg("net"), disk: avg("disk") };
}
function diagnosisCard(me, ctx, macs, j, tl, serial) {
  if (!me) return "";
  const fs = findings(me, ctx);
  const last = tl.filter(r => num(r.score) != null).slice(-1)[0];
  const online = Date.now() - new Date(me.last_seen) < 10 * 60000;
  const peer = peerCompare(me, macs);
  const changes = versionChanges(j.changes, tl).slice(0, 6);
  const cats = [...new Set(fs.map(x => x.cat))];
  // Specific questions first; a general one only when it covers a new topic.
  const topic = q => (q.match(/crash|open together|restart|charger|video call|slow|home|update|hotspot|changed/i) || [q])[0].toLowerCase();
  const seen = new Set(), asks = [];
  for (const q of [...fs.map(x => x.ask).filter(Boolean), ...cats.flatMap(c => ASK[c])]) if (!seen.has(topic(q)) && asks.length < 5) { seen.add(topic(q)); asks.push(q); }
  const cmp = (label, mine, theirs) => { const d = mine - theirs; return `<div class="cmp"><span>${label}</span>${badge(mine)}<span class="${Math.abs(d) < 3 ? "muted" : d < 0 ? "bad" : "good"}">${Math.abs(d) < 3 ? "same as peers" : `${d < 0 ? "▼" : "▲"} ${f0(Math.abs(d))} vs peers`}</span></div>`; };
  const verdict = !peer ? "" : me.score < peer.score - 5 ? "This Mac does worse than Macs like it: look at this person's setup, apps and network." : me.score <= 75 && peer.score <= 78 ? "Macs like this one all struggle: the hardware is the limit." : "In line with Macs like it.";
  const notes = [`${me.person} (${serial}), ${macType(me.model, me.chip).name}, ${me.chip}, ${f0(me.memgb)} GB, macOS ${me.macos}`, `Score ${f0(me.score)} over ${periodText()}; slow ${f0(me.slow_pct)}% of the time.`,
    ...fs.map(x => `- ${SEV[x.sev]}: ${x.title}. ${x.why} Next: ${x.action}`.replace(/<[^>]+>/g, "")),
    ...(changes.length ? ["Changes: " + changes.map(c => `${c.name} ${c.from} → ${c.to} (${when(c.at)})`).join("; ")] : [])].join("\n");
  return `<div class="card diag">
    <div class="diag-head">
      <div><h2>Diagnosis</h2><p class="muted">From ${periodText()} of reports. Most important first.</p></div>
      <div class="now"><span class="dotlive ${online ? "on" : ""}"></span>${online ? "Online now" : `Last seen ${esc(ago(me.last_seen))}`}${last ? ` · latest score ${badge(num(last.score))}` : ""}${last && last.link ? ` · ${esc(last.link === "wifi" ? "Wi-Fi" : last.link)}${last.vpn ? " via " + esc(last.vpn) : ""}` : ""} · up ${f0((me.uptime || 0) / 24)} days</div>
      <button class="btn" id="copynotes">Copy notes for the ticket</button>
    </div>
    <div class="diag-body">
      <div class="diag-find">${fs.length ? `<ol class="findings">${fs.map(x => `<li class="s${x.sev}"><div class="ft"><span class="cause"><i style="background:var(${CATS[x.cat].color})"></i>${CATS[x.cat].name}</span><span class="sev s${x.sev}">${SEV[x.sev]}</span></div>
          <b>${x.title}</b><p>${x.why}</p><p class="fix"><b>Try:</b> ${x.action}</p></li>`).join("")}</ol>` : `<p class="good" style="font-weight:600">Nothing wrong found in this period. If they still have a problem, it may be new: check the Over time charts above for the last hour.</p>`}</div>
      <div class="diag-side">
        <div><h3>Ask the caller</h3><ul class="asks">${asks.map(a => `<li>${a}</li>`).join("") || "<li>What is not working, and since when?</li>"}</ul></div>
        ${peer ? `<div>` : ""}${peer ? `<h3>Compared with ${peer.n} Macs like it</h3><p class="muted">${esc(me.chip)}, ${f0(me.memgb)} GB.</p>
          ${cmp("Overall", me.score, peer.score)}${cmp("Memory", me.res.mem, peer.mem)}${cmp("Processor", me.res.cpu, peer.cpu)}${cmp("Network", me.res.net, peer.net)}
          <div class="callout">${verdict}</div></div>` : ""}
        <div><h3>What changed</h3>${changes.length ? `<ul class="changes">${changes.map(c => `<li><b>${esc(c.name)}</b> ${esc(c.from || "?")} → ${esc(c.to)}<span class="sub">${esc(when(c.at))}${c.before != null ? ` · score ${f0(c.before)} → <span class="${c.after < c.before - 3 ? "bad" : c.after > c.before + 3 ? "good" : ""}">${f0(c.after)}</span>` : ""}</span></li>`).join("")}</ul>` : `<p class="muted">No app or macOS updates in this period.</p>`}</div>
      </div>
    </div>
    <textarea id="notes" hidden>${esc(notes)}</textarea></div>`;
}
function wireDiagnosis() {
  const b = $("#copynotes"); if (!b) return;
  b.onclick = async () => { try { await navigator.clipboard.writeText($("#notes").value); b.textContent = "Copied"; } catch { $("#notes").hidden = false; $("#notes").select(); } setTimeout(() => { b.textContent = "Copy notes for the ticket"; }, 2000); };
}
