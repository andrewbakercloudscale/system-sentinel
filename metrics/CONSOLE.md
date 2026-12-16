# Fleet console

One CloudFormation stack per company, in that company's own AWS account. Nothing about their
Macs leaves it. `metrics/setup-aws.sh` creates or updates it.

    bash metrics/setup-aws.sh --aws-profile P --region af-south-1 --stack system-sentinel \
        --admin-email it-lead@example.com --mail-from sentinel@example.com \
        --domain sentinel.example.com --ca-cert issuing-ca.pem

| Part | What it does |
|---|---|
| S3 bucket | `raw/` the Macs' uploads (kept 7 days), `merged/` what Athena reads (kept 760 days, so the console can show two years), `directory/` serial to person, `athena/` query results (7 days), `netdiag/` the network checks people run (90 days) |
| Roles Anywhere | Macs sign in with their MDM certificate and can only write their own file, and their own `netdiag/<SERIAL>/` folder |
| Merge job (Lambda, every 5 min) | Joins uploads into one file per 10 minutes, forces the device ID to the file name, skips oversized or malformed files, keeps made-up Macs (ZZTEST*) in their own files |
| Glue + Athena | `reports` table over `merged/` (partition projection by day), `directory` table, a workgroup with a 10 GB per-query cap |
| API (API Gateway + Lambda) | Fixed queries only; no SQL from the browser. Only signed-in people (signed cookie) |
| Sign-in (Lambda + DynamoDB + SES) | Invited people only. Passkeys, a 6-digit code by email, or a one-time invite link. No Cognito, no passwords |
| CloudFront + private bucket | The console, with strict security headers; `/api/*` goes to the API |

## Experience score

Every 2-minute report starts on 100 and loses points by cause (memory, processor, heat, Wi-Fi,
office network, internet and Zscaler, DNS). The console always shows the cause with the score.
The weights are in `metrics/lambda/api/api.py` and on the console's "How the score works" page.

## Network checks

"Diagnose my network" in the Mac app (Light: each app's connections, no admin; Full: also a
headers-only packet capture) uploads `netdiag/<SERIAL>/<STAMP>/summary.json`, `report.txt` and,
for Full, `capture.pcapng`. The console's **Network checks** tab lists them across the fleet
(7, 30 or 90 days, newest first, at most 300), a person's page lists theirs, and a check opens in
full: the network it was on, each connection in trouble, what the capture saw, and the whole
report. "Download report" and "Download capture" ask the API for a link signed for 5 minutes
(`GET /api/netdiag-file`), so nothing downloadable is kept in the browser. Downloads are logged
with who asked. Read straight from S3, no Athena: `GET /api/netdiag?range=30` (or `&serial=X`),
`GET /api/netdiag-one?serial=X&stamp=S`. Kept 90 days (`--netdiag-days N`).

Every signed-in person can read them, as with everything else in the console. A Full check's
capture holds packet headers (addresses, ports, timing, DNS names), never contents.

## People directory

`directory/*.csv` with the header `serial,person,department,office`. Export it from the MDM
(Intune: Devices > Export; Jamf: Advanced Computer Search). Without it, Macs show by serial
under "Unassigned".

## Made-up fleet

    python3 metrics/fake-fleet.py --days 7 --upload --stack STACK --aws-profile P --region R
    python3 metrics/fake-fleet.py --delete --stack STACK --aws-profile P --region R

It includes five made-up network checks (two Full with a tiny capture, two run by an assistant).

## Local preview

The console runs from `metrics/console/` with a `config.json` of `{"local": true}` and any
server that answers `/api/*` (for example by invoking the API Lambda directly).

## Sign-in

- `--admin-email E` or `--invite E` (with `--site-only` to skip the stack update) adds a person and
  prints a link they can open once within 7 days. It signs them in and asks them to add a passkey.
  Send the link yourself.
- With `--mail-from`, the sign-in page also offers a 6-digit code by email (10 minutes, 5 tries,
  one email per 30 seconds). Add the 3 DKIM records it prints. SES starts in sandbox mode: codes
  reach only addresses on the verified domain until AWS grants production access.
- `--remove E` takes access away and deletes their passkeys. An open session ends within 12 hours.
- Passkeys belong to the console's address: after moving to a new `--domain`, people add one again.
- The cookie is HttpOnly, Secure, SameSite=Strict, signed with a key in Secrets Manager. Every
  sign-in change must come from the console's own address (Origin checked).
