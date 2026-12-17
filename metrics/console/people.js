// ---------------- People: who may sign in to this console ----------------
// The first person (setup-aws.sh --admin-email) is an admin. Admins invite everyone else here:
// each invite is a one-time link, valid 7 days, emailed from the console's mail address; it signs
// the person in and asks them to add a passkey. Admins also remove people and make other admins.

async function peopleView() {
  if (!me?.admin && !config.local) {
    view().innerHTML = pageHead("People", "Who can sign in to this console.", "") + `
      <div class="card"><p>Only an admin can invite or remove people.${me?.by ? ` You were invited by <b>${esc(me.by)}</b>: ask them.` : " Ask the person who invited you."}</p></div>`;
    return;
  }
  const j = await auth("people", {});
  const list = j.people || [];
  const day = t => t ? new Date(t * 1000).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric" }) : "–";
  view().innerHTML = pageHead("People", "Who can sign in to this console. Everyone signed in sees every Mac. Admins can also invite and remove people.", "") + `
    <div class="card">
      <div class="card-head"><div><h2>Invite someone</h2>
        <p>They get an email with a one-time link, valid 7 days. It signs them in and asks them to add a passkey (Face ID, Touch ID, Windows Hello or a device passcode). After that they sign in with the passkey.</p></div></div>
      <form id="invForm" class="inv-form">
        <input id="invEmail" type="email" placeholder="name@company.com" required aria-label="Email address">
        <label class="inv-admin"><input id="invAdmin" type="checkbox"> Admin (can invite and remove people)</label>
        <button class="btn primary">Send invite</button>
      </form>
      <div id="invOut"></div>
    </div>
    <div class="card">
      <div class="card-head"><div><h2>People with access</h2><p>${list.length} ${list.length === 1 ? "person" : "people"}. Removing someone deletes their passkeys at once; a session already open ends within 12 hours.</p></div></div>
      <table class="keep"><thead><tr><th>Email</th><th>Role</th><th>Passkeys</th><th>Invited by</th><th>Added</th><th>Actions</th></tr></thead><tbody>
      ${list.map(p => `<tr>
        <td><b>${esc(p.email)}</b>${p.email === me?.email ? ` <span class="pill">You</span>` : ""}</td>
        <td>${p.admin ? `<span class="badge good">Admin</span>` : `<span class="badge">Member</span>`}</td>
        <td>${p.passkeys ? p.passkeys : `<span class="badge warn" title="Has not added a passkey yet: the invite may not have been opened">None yet</span>`}</td>
        <td>${esc(p.by || "Set up by IT")}</td>
        <td>${day(p.added)}</td>
        <td class="ppl-actions">${p.email === me?.email ? `<span class="muted">This is you</span>` : `
          <button class="btn" data-resend="${esc(p.email)}" data-admin="${p.admin ? 1 : 0}">${p.passkeys ? "Send new link" : "Resend invite"}</button>
          <button class="btn" data-role="${esc(p.email)}" data-to="${p.admin ? 0 : 1}">${p.admin ? "Make member" : "Make admin"}</button>
          <button class="btn danger" data-remove="${esc(p.email)}">Remove</button>`}</td>
      </tr>`).join("")}
      </tbody></table>
    </div>`;

  const out = $("#invOut");
  const show = (r, email) => {
    out.innerHTML = r.emailed
      ? `<p class="callout good-call">Invite emailed to <b>${esc(email)}</b>. The link works once, within 7 days.</p>`
      : `<div class="callout bad-call"><p><b>Not emailed.</b> ${esc(r.why || "")}</p>
         <p>Send <b>${esc(email)}</b> this link yourself, only to them (it signs them in). It works once, within 7 days:</p>
         <p><input id="invLink" readonly value="${esc(r.link)}" style="width:100%"></p>
         <button class="btn primary" id="copyLink">Copy link</button></div>`;
    $("#copyLink")?.addEventListener("click", () => navigator.clipboard.writeText(r.link).then(() => { $("#copyLink").textContent = "Copied"; }));
  };
  const send = async (email, admin) => {
    const r = await auth("people/invite", { email, admin });
    await peopleView();
    show(r, email);
    $("#invOut")?.scrollIntoView({ block: "nearest" });
  };
  $("#invForm").onsubmit = async e => {
    e.preventDefault();
    const btn = e.submitter; btn.disabled = true;
    try { await send($("#invEmail").value.trim().toLowerCase(), $("#invAdmin").checked); }
    catch (err) { out.innerHTML = `<p class="error">${esc(err.message)}</p>`; btn.disabled = false; }
  };
  view().querySelectorAll("[data-resend]").forEach(b => b.onclick = () => send(b.dataset.resend, b.dataset.admin === "1").catch(err => alertBar(err.message)));
  view().querySelectorAll("[data-role]").forEach(b => b.onclick = async () => {
    try { await auth("people/admin", { email: b.dataset.role, admin: b.dataset.to === "1" }); await peopleView(); } catch (err) { alertBar(err.message); }
  });
  view().querySelectorAll("[data-remove]").forEach(b => b.onclick = async () => {
    // A second click confirms (no browser dialog).
    if (b.dataset.sure !== "1") { b.dataset.sure = "1"; b.textContent = "Click again to remove"; setTimeout(() => { if (b.isConnected) { b.dataset.sure = ""; b.textContent = "Remove"; } }, 5000); return; }
    try { await auth("people/remove", { email: b.dataset.remove }); await peopleView(); alertBar(`Removed ${b.dataset.remove} and their passkeys.`); } catch (err) { alertBar(err.message); }
  });
}
