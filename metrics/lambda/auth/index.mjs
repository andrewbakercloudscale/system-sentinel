// System Sentinel console sign-in. No Cognito: invited people sign in with a passkey, or with a
// 6-digit code sent by email (when the stack has a mail address set up), or once with an invite
// link made by setup-aws.sh. A signed cookie then lets the browser call /api/*.
//
// Table items (one key, "pk", with a "ttl" for the short-lived ones):
//   user#EMAIL     the person; creds = set of their passkey IDs
//   cred#ID        a passkey: email, spki (public key), alg, count
//   code#EMAIL     a code by email: hash, tries, sent, ttl (10 minutes)
//   invite#HASH    an invite link: email, ttl (7 days); used once
//   chal#VALUE     a passkey challenge: kind, email, ttl (5 minutes); used once
import crypto from "node:crypto";
import { DynamoDBClient, GetItemCommand, PutItemCommand, DeleteItemCommand, UpdateItemCommand } from "@aws-sdk/client-dynamodb";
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
const cleanEmail = e => String(e || "").trim().toLowerCase();
class Say extends Error { }  // a message meant for the person signing in
const S = v => ({ S: String(v) }), N = v => ({ N: String(v) });

async function key() {
  if (!secret) {
    const r = await new SecretsManagerClient({}).send(new GetSecretValueCommand({ SecretId: process.env.SECRET_ARN }));
    secret = Buffer.from(r.SecretString);
  }
  return secret;
}

// Cookie: base64url({"e":email,"x":expiry}) + "." + HMAC. The API Lambda checks it the same way.
async function sessionCookie(email) {
  const body = b64u(JSON.stringify({ e: email, x: now() + SESSION_HOURS * 3600 }));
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
  const s = JSON.parse(unb64u(body).toString());
  return s.x > now() ? s.e : null;
}

const reply = (status, body, cookies) => ({
  statusCode: status,
  headers: { "content-type": "application/json", "cache-control": "no-store" },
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
async function sendCode(email) {
  if (!MAIL_FROM) return;
  const u = await user(email);
  if (!u) return;  // same answer either way, so the form does not reveal who is invited
  const old = await getItem("code#" + email);
  if (old && +old.sent.N > now() - 30) return;  // one email per 30 seconds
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
}

async function checkCode(email, code) {
  if (!/^\d{6}$/.test(code)) return false;
  let it;
  try {
    // Count the try first: 5 wrong codes and it stops working.
    it = (await db.send(new UpdateItemCommand({ TableName: TABLE, Key: { pk: S("code#" + email) },
      UpdateExpression: "SET tries = tries + :one", ConditionExpression: "attribute_exists(pk) AND tries < :max AND #t > :now",
      ExpressionAttributeNames: { "#t": "ttl" }, ExpressionAttributeValues: { ":one": N(1), ":max": N(5), ":now": N(now()) },
      ReturnValues: "ALL_NEW" }))).Attributes;
  } catch { return false; }
  const want = Buffer.from(it.hash.S, "hex"), got = sha(await key(), email, code);
  if (!crypto.timingSafeEqual(want, got)) return false;
  await take("code#" + email);
  return true;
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
  crypto.createPublicKey({ key: spki, format: "der", type: "spki" });  // throws if it is not a key
  if (!/^[A-Za-z0-9_-]{16,1400}$/.test(b.id)) throw new Say("bad passkey ID");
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

// ---------------- routes ----------------
export async function handler(event) {
  const method = event.requestContext?.http?.method;
  const path = (event.rawPath || "").replace(/^\/auth\/?/, "");
  try {
    if (method === "GET" && path === "me") {
      const email = await sessionEmail(event);
      const u = await user(email);
      if (!u) return reply(401, { error: "signed out" });
      return reply(200, { email, passkeys: (u.creds?.SS || []).length, codes: !!MAIL_FROM });
    }
    if (method !== "POST") return reply(404, { error: "unknown" });
    // Every change is a POST from the console's own page.
    const org = origin(event);
    if (!org || !(event.headers?.["content-type"] || "").startsWith("application/json")) {
      console.log("refused", JSON.stringify({ origin: event.headers?.origin || null, type: event.headers?.["content-type"] || null }));
      return reply(403, { error: "wrong origin" });
    }
    const b = JSON.parse(event.isBase64Encoded ? Buffer.from(event.body || "", "base64").toString() : event.body || "{}");

    switch (path) {
      case "code":
        await sendCode(cleanEmail(b.email));
        return reply(200, { ok: true, codes: !!MAIL_FROM });
      case "verify": {
        const email = cleanEmail(b.email);
        if (!(await user(email)) || !(await checkCode(email, String(b.code || "").trim()))) return reply(401, { error: "That code is wrong or has run out. Ask for a new one." });
        return reply(200, { ok: true }, [await sessionCookie(email)]);
      }
      case "invite": {
        const it = await take("invite#" + sha("invite", String(b.token || "")).toString("hex"));
        if (!it || !(await user(it.email.S))) return reply(401, { error: "This invite link has been used or has run out. Ask for a new one." });
        return reply(200, { ok: true, email: it.email.S }, [await sessionCookie(it.email.S)]);
      }
      case "passkey/options": {
        const email = b.kind === "register" ? await sessionEmail(event) : null;
        if (b.kind === "register" && !email) return reply(401, { error: "signed out" });
        return reply(200, await options(b.kind === "register" ? "register" : "login", email, org));
      }
      case "passkey/register": {
        const email = await sessionEmail(event);
        if (!email || !(await user(email))) return reply(401, { error: "signed out" });
        await register(email, b, org);
        return reply(200, { ok: true });
      }
      case "passkey/login": {
        const email = await login(b, org);
        return reply(200, { ok: true, email }, [await sessionCookie(email)]);
      }
      case "logout":
        return reply(200, { ok: true }, [`${COOKIE}=; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=0`]);
    }
    return reply(404, { error: "unknown" });
  } catch (e) {
    console.log("auth error", path, e.message);
    return reply(400, { error: e instanceof Say ? e.message : "Sign-in failed. Try again." });
  }
}
