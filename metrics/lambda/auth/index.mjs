// System Sentinel console sign-in. No Cognito: invited people sign in with a passkey, or with a
// 6-digit code sent by email (when the stack has a mail address set up), or once with an invite
// link. The first person (setup-aws.sh --admin-email) is an admin: admins invite, remove and
// promote people from the console's People page. A signed cookie then lets the browser call /api/*.
//
// Table items (one key, "pk", with a "ttl" for the short-lived ones):
//   user#EMAIL     the person; creds = set of their passkey IDs; admin (bool); by = who invited them
//   cred#ID        a passkey: email, spki (public key), alg, count
//   code#EMAIL     a code by email: hash, tries, sent, ttl (10 minutes)
//   invite#HASH    an invite link: email, ttl (7 days); used once
//   chal#VALUE     a passkey challenge: kind, email, ttl (5 minutes); used once
import crypto from "node:crypto";
import { DynamoDBClient, GetItemCommand, PutItemCommand, DeleteItemCommand, UpdateItemCommand, ScanCommand } from "@aws-sdk/client-dynamodb";
import { SESv2Client, SendEmailCommand } from "@aws-sdk/client-sesv2";
import { SecretsManagerClient, GetSecretValueCommand } from "@aws-sdk/client-secrets-manager";

const db = new DynamoDBClient({});
const TABLE = process.env.TABLE;
const ORIGINS = (process.env.ORIGINS || "").split(",").filter(Boolean);
const MAIL_FROM = process.env.MAIL_FROM || "";
const SESSION_HOURS = 12;
const COOKIE = "__Host-sentinel";
let secret;

const b64u = b => Buffer.from(b).toString("base64url");
const unb64u = s => Buffer.from(String(s || ""), "base64url");
const sha = (...parts) => crypto.createHash("sha256").update(parts.join("\u0000")).digest();
const now = () => Math.floor(Date.now() / 1000);
// Longer than any real address is refused outright: it would only make odd table keys.
const cleanEmail = e => { const x = String(e || "").trim().toLowerCase(); return x.length <= 254 ? x : ""; };
const CRED_ID = /^[A-Za-z0-9_-]{16,1400}$/;
const MAX_CODE_FAILS = 20;          // wrong codes per address per day, across all codes sent
const today = () => new Date().toISOString().slice(0, 10).replace(/-/g, "");
class Say extends Error { }  // a message meant for the person signing in
const S = v => ({ S: String(v) }), N = v => ({ N: String(v) });

async function key() {
  if (!secret) {
    const r = await new SecretsManagerClient({}).send(new GetSecretValueCommand({ SecretId: process.env.SECRET_ARN }));
    secret = Buffer.from(r.SecretString);
  }
  return secret;
}

// Cookie: base64url({"e":email,"x":expiry,"i":issued}) + "." + HMAC. The API Lambda checks it the
// same way (it reads e and x; i is there so sessions issued before a sign-out can be refused later).
async function sessionCookie(email) {
  const body = b64u(JSON.stringify({ e: email, x: now() + SESSION_HOURS * 3600, i: now() }));
  const sig = b64u(crypto.createHmac("sha256", await key()).update(body).digest());
  return `${COOKIE}=${body}.${sig}; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=${SESSION_HOURS * 3600}`;
}
async function sessionEmail(event) {
  const c = (event.cookies || []).find(x => x.startsWith(COOKIE + "="));
  if (!c) return null;
  const [body, sig] = c.slice(COOKIE.length + 1).split(".");
  if (!body || !sig) return null;
  const want = crypto.createHmac("sha256", await key()).update(body).digest();
  const got = unb64u(sig);
  if (got.length !== want.length || !crypto.timingSafeEqual(got, want)) return null;
  let s;
  try { s = JSON.parse(unb64u(body).toString()); } catch { return null; }
  return s && typeof s.e === "string" && typeof s.x === "number" && s.x > now() ? s.e : null;
}

const reply = (status, body, cookies) => ({
  statusCode: status,
  headers: { "content-type": "application/json", "cache-control": "no-store", "x-content-type-options": "nosniff" },
  cookies, body: JSON.stringify(body),
});

const getItem = async pk => (await db.send(new GetItemCommand({ TableName: TABLE, Key: { pk: S(pk) }, ConsistentRead: true }))).Item;
const user = async email => email ? getItem("user#" + email) : null;
// Delete and return in one step, so a challenge or invite works only once.
async function take(pk) {
  const r = await db.send(new DeleteItemCommand({ TableName: TABLE, Key: { pk: S(pk) }, ReturnValues: "ALL_OLD" }));
  const it = r.Attributes;
  return it && (!it.ttl || +it.ttl.N > now()) ? it : null;
}

// The page's address decides the passkey's domain; only the console's own addresses count.
function origin(event) {
  const o = event.headers?.origin || "";
  return ORIGINS.includes(o) ? o : null;
}

// ---------------- email codes ----------------
// Returns what happened, for the log only: the person always gets the same answer.
async function sendCode(email) {
  if (!MAIL_FROM) return "no-mail";
  const u = await user(email);
  if (!u) return "not-invited";  // same answer either way, so the form does not reveal who is invited
  const old = await getItem("code#" + email);
  if (old && +old.sent.N > now() - 30) return "throttled";  // one email per 30 seconds
  const code = String(crypto.randomInt(0, 1000000)).padStart(6, "0");
  await db.send(new PutItemCommand({ TableName: TABLE, Item: {
    pk: S("code#" + email), hash: S(sha(await key(), email, code).toString("hex")), tries: N(0), sent: N(now()), ttl: N(now() + 600) } }));
  await new SESv2Client({}).send(new SendEmailCommand({
    FromEmailAddress: `System Sentinel <${MAIL_FROM}>`,
    Destination: { ToAddresses: [email] },
    Content: { Simple: {
      Subject: { Data: `${code} is your System Sentinel code` },
      Body: { Text: { Data: `Your System Sentinel sign-in code is ${code}\n\nIt works for 10 minutes. If you did not ask for it, ignore this email.` } },
    } },
  }));
  return "sent";
}

// Wrong codes are also counted per address per day, across every code sent: asking for a new code
// starts a new 5-try count, so without this a guesser gets 5 tries every 30 seconds.
async function codeFails(email) {
  const it = await getItem(`fails#${email}#${today()}`);
  return it ? +it.n.N : 0;
}
async function countFail(email) {
  await db.send(new UpdateItemCommand({ TableName: TABLE, Key: { pk: S(`fails#${email}#${today()}`) },
    UpdateExpression: "ADD n :one SET #t = :ttl", ExpressionAttributeNames: { "#t": "ttl" },
    ExpressionAttributeValues: { ":one": N(1), ":ttl": N(now() + 2 * 86400) } }));
}

// Returns "ok", "wrong" or "locked" (too many wrong codes today).
async function checkCode(email, code) {
  if (await codeFails(email) >= MAX_CODE_FAILS) return "locked";
  if (!/^\d{6}$/.test(code)) return "wrong";
  let it;
  try {
    // Count the try first: 5 wrong codes and it stops working.
    it = (await db.send(new UpdateItemCommand({ TableName: TABLE, Key: { pk: S("code#" + email) },
      UpdateExpression: "SET tries = tries + :one", ConditionExpression: "attribute_exists(pk) AND tries < :max AND #t > :now",
      ExpressionAttributeNames: { "#t": "ttl" }, ExpressionAttributeValues: { ":one": N(1), ":max": N(5), ":now": N(now()) },
      ReturnValues: "ALL_NEW" }))).Attributes;
  } catch (e) {
    if (e.name === "ConditionalCheckFailedException") return "wrong";   // no code, run out, or 5 tries used
    throw e;
  }
  const want = Buffer.from(it.hash.S, "hex"), got = sha(await key(), email, code);
  if (!crypto.timingSafeEqual(want, got)) { await countFail(email); return "wrong"; }
  await take("code#" + email);
  return "ok";
}

// ---------------- passkeys ----------------
// The browser hands over the public key already as SPKI (getPublicKey()), so there is no CBOR to read.
function checkClient(clientDataJSON, type, challenge, org) {
  const c = JSON.parse(unb64u(clientDataJSON).toString());
  if (c.type !== type || c.challenge !== challenge || c.origin !== org || c.crossOrigin) throw new Say("passkey answer does not match");
}
function checkAuthData(ad, rpId) {
  if (ad.length < 37 || !ad.subarray(0, 32).equals(sha(rpId))) throw new Say("passkey is for another site");
  const flags = ad[32];
  if (!(flags & 0x01) || !(flags & 0x04)) throw new Say("passkey needs Face ID, Touch ID or the device passcode");
  return ad.readUInt32BE(33);
}

async function options(kind, email, org) {
  const challenge = b64u(crypto.randomBytes(32));
  await db.send(new PutItemCommand({ TableName: TABLE, Item: { pk: S("chal#" + challenge), kind: S(kind), email: S(email || "-"), ttl: N(now() + 300) } }));
  const rpId = new URL(org).hostname;
  if (kind === "login") return { challenge, rpId, userVerification: "required", timeout: 300000 };
  const u = await user(email);
  return {
    challenge, timeout: 300000, attestation: "none",
    rp: { id: rpId, name: "System Sentinel" },
    user: { id: b64u(sha("user", email).subarray(0, 16)), name: email, displayName: email },
    pubKeyCredParams: [{ type: "public-key", alg: -7 }, { type: "public-key", alg: -257 }],
    authenticatorSelection: { residentKey: "required", requireResidentKey: true, userVerification: "required" },
    excludeCredentials: (u?.creds?.SS || []).map(id => ({ type: "public-key", id })),
  };
}

async function register(email, b, org) {
  const ch = JSON.parse(unb64u(b.clientDataJSON).toString()).challenge;
  const c = await take("chal#" + ch);
  if (!c || c.kind.S !== "register" || c.email.S !== email) throw new Say("passkey request expired; try again");
  checkClient(b.clientDataJSON, "webauthn.create", ch, org);
  const count = checkAuthData(unb64u(b.authenticatorData), new URL(org).hostname);
  if (![-7, -257].includes(b.alg)) throw new Say("this passkey type is not supported");
  const spki = unb64u(b.publicKey);
  let k;
  try { k = crypto.createPublicKey({ key: spki, format: "der", type: "spki" }); } catch { throw new Say("this passkey type is not supported"); }
  // The key must be the kind its algorithm says: P-256 for -7 (ES256), RSA for -257 (RS256).
  const fits = b.alg === -7 ? k.asymmetricKeyType === "ec" && k.asymmetricKeyDetails?.namedCurve === "prime256v1" : k.asymmetricKeyType === "rsa";
  if (!fits) throw new Say("this passkey type is not supported");
  if (typeof b.id !== "string" || !CRED_ID.test(b.id)) throw new Say("bad passkey ID");
  await db.send(new PutItemCommand({ TableName: TABLE, ConditionExpression: "attribute_not_exists(pk)", Item: {
    pk: S("cred#" + b.id), email: S(email), spki: { B: spki }, alg: N(b.alg), count: N(count), made: N(now()),
    device: S(String(b.device || "").slice(0, 80) || "passkey") } }));
  await db.send(new UpdateItemCommand({ TableName: TABLE, Key: { pk: S("user#" + email) },
    UpdateExpression: "ADD creds :c", ExpressionAttributeValues: { ":c": { SS: [b.id] } } }));
}

async function login(b, org) {
  const ch = JSON.parse(unb64u(b.clientDataJSON).toString()).challenge;
  const c = await take("chal#" + ch);
  if (!c || c.kind.S !== "login") throw new Say("passkey request expired; try again");
  checkClient(b.clientDataJSON, "webauthn.get", ch, org);
  if (typeof b.id !== "string" || !CRED_ID.test(b.id)) throw new Say("bad passkey ID");
  const cred = await getItem("cred#" + b.id);
  if (!cred) throw new Say("this passkey is not known here; sign in with a code and add it again");
  const email = cred.email.S;
  if (!(await user(email))) throw new Say("this person no longer has access");
  const ad = unb64u(b.authenticatorData);
  const count = checkAuthData(ad, new URL(org).hostname);
  const data = Buffer.concat([ad, crypto.createHash("sha256").update(unb64u(b.clientDataJSON)).digest()]);
  const keyObj = crypto.createPublicKey({ key: Buffer.from(cred.spki.B), format: "der", type: "spki" });
  const ok = crypto.verify("sha256", data, +cred.alg.N === -7 ? { key: keyObj, dsaEncoding: "der" } : keyObj, unb64u(b.signature));
  if (!ok) throw new Say("passkey signature did not check out");
  const old = +cred.count.N;
  if (old && count <= old) throw new Say("this passkey looks copied; add it again");
  await db.send(new UpdateItemCommand({ TableName: TABLE, Key: { pk: S("cred#" + b.id) },
    UpdateExpression: "SET #c = :c, used = :t", ExpressionAttributeNames: { "#c": "count" }, ExpressionAttributeValues: { ":c": N(count), ":t": N(now()) } }));
  return email;
}

// ---------------- people (admins only) ----------------
const INVITE_DAYS = 7;
const isAdmin = u => u?.admin?.BOOL === true;
const looksLikeEmail = e => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(e);

async function people() {
  const out = [];
  let start;
  do {
    const r = await db.send(new ScanCommand({ TableName: TABLE, ExclusiveStartKey: start,
      FilterExpression: "begins_with(pk, :u)", ExpressionAttributeValues: { ":u": S("user#") } }));
    for (const it of r.Items || []) out.push({ email: it.pk.S.slice(5), admin: isAdmin(it), passkeys: (it.creds?.SS || []).length,
      added: it.added ? +it.added.N : null, by: it.by?.S || null, invited: it.invited ? +it.invited.N : null });
    start = r.LastEvaluatedKey;
  } while (start);
  return out.sort((a, b) => (b.admin - a.admin) || a.email.localeCompare(b.email));
}

// Adds the person (or keeps them, with their passkeys) and makes a one-time link valid 7 days.
// Emails it when the stack sends mail; otherwise, or if Amazon SES refuses, returns the link.
async function invite(email, admin, by, org) {
  await db.send(new UpdateItemCommand({ TableName: TABLE, Key: { pk: S("user#" + email) },
    UpdateExpression: "SET email = :e, added = if_not_exists(added, :t), invited = :t, #by = if_not_exists(#by, :by)" + (admin ? ", admin = :a" : ""),
    ExpressionAttributeNames: { "#by": "by" },
    ExpressionAttributeValues: { ":e": S(email), ":t": N(now()), ":by": S(by), ...(admin ? { ":a": { BOOL: true } } : {}) } }));
  const tok = b64u(crypto.randomBytes(32));
  await db.send(new PutItemCommand({ TableName: TABLE, Item: {
    pk: S("invite#" + sha("invite", tok).toString("hex")), email: S(email), by: S(by), ttl: N(now() + INVITE_DAYS * 86400) } }));
  const link = `${org}/#invite=${tok}`;
  if (!MAIL_FROM) return { emailed: false, link, why: "This console has no mail address set up." };
  try {
    await new SESv2Client({}).send(new SendEmailCommand({
      FromEmailAddress: `System Sentinel <${MAIL_FROM}>`,
      Destination: { ToAddresses: [email] },
      Content: { Simple: {
        Subject: { Data: "Your System Sentinel Fleet invitation" },
        Body: { Text: { Data: `${by} has invited you to System Sentinel Fleet, the console for your organisation's Macs.\n\n`
          + `Open this link on your computer or phone. It signs you in and asks you to add a passkey (Face ID, Touch ID, Windows Hello or your device passcode):\n\n${link}\n\n`
          + `The link works once, within ${INVITE_DAYS} days. After that, sign in at ${org}/ with the passkey.\n\nIf you did not expect this, ignore this email.` } },
      } },
    }));
    return { emailed: true };
  } catch (e) {
    return { emailed: false, link, why: `The email could not be sent (${e.name}). Amazon SES may still be in its sandbox or the mail domain not yet verified.` };
  }
}

async function removePerson(email) {
  const u = await user(email);
  if (!u) return;
  for (const c of u.creds?.SS || []) await db.send(new DeleteItemCommand({ TableName: TABLE, Key: { pk: S("cred#" + c) } }));
  await db.send(new DeleteItemCommand({ TableName: TABLE, Key: { pk: S("user#" + email) } }));
}

async function setAdmin(email, admin) {
  await db.send(new UpdateItemCommand({ TableName: TABLE, Key: { pk: S("user#" + email) },
    UpdateExpression: "SET admin = :a", ConditionExpression: "attribute_exists(pk)", ExpressionAttributeValues: { ":a": { BOOL: !!admin } } }));
}

// ---------------- routes ----------------
// One JSON line per request for CloudWatch Logs Insights: route, outcome, status, who (the address,
// when known), the caller's IP and the time taken. Never codes, tokens, cookies, keys or signatures.
function logLine(L) {
  console.log(JSON.stringify({ evt: "auth", ...L }));
}

async function route(event, L) {
  const method = L.method, path = L.route;
  if (method === "GET" && path === "me") {
    const email = await sessionEmail(event);
    const u = await user(email);
    L.who = email || null;
    if (!u) { L.outcome = email ? "removed" : "no-session"; return reply(401, { error: "signed out" }); }
    L.outcome = "ok";
    return reply(200, { email, passkeys: (u.creds?.SS || []).length, codes: !!MAIL_FROM, admin: isAdmin(u), by: u.by?.S || null });
  }
  if (method !== "POST") { L.outcome = "unknown-route"; return reply(404, { error: "unknown" }); }
  // Every change is a POST from the console's own page.
  const org = origin(event);
  if (!org || !(event.headers?.["content-type"] || "").startsWith("application/json")) {
    L.outcome = "wrong-origin"; L.origin = String(event.headers?.origin || "").slice(0, 200) || null;
    return reply(403, { error: "wrong origin" });
  }
  let b;
  try { b = JSON.parse(event.isBase64Encoded ? Buffer.from(event.body || "", "base64").toString() : event.body || "{}"); } catch { b = null; }
  if (!b || typeof b !== "object" || Array.isArray(b)) { L.outcome = "bad-body"; return reply(400, { error: "Sign-in failed. Try again." }); }

  switch (path) {
    case "code": {
      const email = cleanEmail(b.email);
      L.who = email || null;
      L.detail = await sendCode(email);
      L.outcome = "asked";   // the same answer whether or not the address is invited
      return reply(200, { ok: true, codes: !!MAIL_FROM });
    }
    case "verify": {
      const email = cleanEmail(b.email);
      L.who = email || null;
      const res = (await user(email)) ? await checkCode(email, String(b.code || "").trim()) : "not-invited";
      if (res !== "ok") { L.outcome = `code-${res}`; return reply(401, { error: "That code is wrong or has run out. Ask for a new one." }); }
      L.outcome = "signed-in"; L.how = "code";
      return reply(200, { ok: true }, [await sessionCookie(email)]);
    }
    case "invite": {
      const it = await take("invite#" + sha("invite", String(b.token || "")).toString("hex"));
      L.who = it?.email?.S || null;
      if (!it || !(await user(it.email.S))) { L.outcome = "invite-refused"; return reply(401, { error: "This invite link has been used or has run out. Ask for a new one." }); }
      L.outcome = "signed-in"; L.how = "invite";
      return reply(200, { ok: true, email: it.email.S }, [await sessionCookie(it.email.S)]);
    }
    case "passkey/options": {
      const reg = b.kind === "register";
      const email = reg ? await sessionEmail(event) : null;
      L.who = email; L.kind = reg ? "register" : "login";
      if (reg && !email) { L.outcome = "no-session"; return reply(401, { error: "signed out" }); }
      L.outcome = "ok";
      return reply(200, await options(reg ? "register" : "login", email, org));
    }
    case "passkey/register": {
      const email = await sessionEmail(event);
      L.who = email;
      if (!email || !(await user(email))) { L.outcome = "no-session"; return reply(401, { error: "signed out" }); }
      await register(email, b, org);
      L.outcome = "passkey-added";
      return reply(200, { ok: true });
    }
    case "passkey/login": {
      const email = await login(b, org);
      L.who = email; L.outcome = "signed-in"; L.how = "passkey";
      return reply(200, { ok: true, email }, [await sessionCookie(email)]);
    }
    case "people":
    case "people/invite":
    case "people/remove":
    case "people/admin": {
      const me = await sessionEmail(event);
      const u = await user(me);
      L.who = me;
      if (!u) { L.outcome = "no-session"; return reply(401, { error: "signed out" }); }
      if (!isAdmin(u)) { L.outcome = "not-admin"; return reply(403, { error: "Only an admin can manage people. Ask the person who invited you." }); }
      if (path === "people") { L.outcome = "ok"; return reply(200, { people: await people(), codes: !!MAIL_FROM }); }
      const email = cleanEmail(b.email);
      L.target = email || null;
      if (!looksLikeEmail(email)) throw new Say("That is not an email address.");
      if (path === "people/invite") {
        const r = await invite(email, b.admin === true, me, org);
        L.outcome = r.emailed ? "invited-emailed" : "invited-link"; L.admin = b.admin === true;
        return reply(200, { ok: true, ...r });
      }
      if (email === me) throw new Say(path === "people/remove" ? "You cannot remove yourself." : "You cannot change your own admin rights.");
      if (path === "people/remove") { await removePerson(email); L.outcome = "removed"; return reply(200, { ok: true }); }
      try { await setAdmin(email, b.admin === true); } catch (e) { if (e.name === "ConditionalCheckFailedException") throw new Say("That person is not on the list."); throw e; }
      L.outcome = b.admin === true ? "made-admin" : "admin-removed";
      return reply(200, { ok: true });
    }
    case "logout":
      L.who = await sessionEmail(event); L.outcome = "signed-out";
      return reply(200, { ok: true }, [`${COOKIE}=; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=0`]);
  }
  L.outcome = "unknown-route";
  return reply(404, { error: "unknown" });
}

export async function handler(event) {
  const t0 = Date.now();
  const L = { method: event.requestContext?.http?.method || null, route: (event.rawPath || "").replace(/^\/auth\/?/, "").slice(0, 60),
    ip: event.requestContext?.http?.sourceIp || null, req: event.requestContext?.requestId || null, who: null, outcome: null };
  let res;
  try {
    res = await route(event, L);
  } catch (e) {
    if (e instanceof Say) { L.outcome = "refused"; L.reason = e.message; res = reply(400, { error: e.message }); }
    else if (e instanceof SyntaxError) {
      // Malformed input from the browser (a field missing, or not base64 or JSON): the person's problem, not ours.
      L.outcome = "bad-request"; L.reason = e.name; res = reply(400, { error: "Sign-in failed. Try again." });
    } else {
      // AWS or other failures: logged with the error's name and message (they carry no secrets), not shown.
      L.outcome = "error"; L.reason = `${e.name}: ${String(e.message).slice(0, 300)}`; res = reply(500, { error: "Sign-in is not working right now. Try again in a minute." });
    }
  }
  L.status = res.statusCode; L.ms = Date.now() - t0;
  logLine(L);
  return res;
}
