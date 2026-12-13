# Fleet console

One CloudFormation stack per company, in that company's own AWS account. Nothing about their
Macs leaves it. `metrics/setup-aws.sh` creates or updates it.

    bash metrics/setup-aws.sh --aws-profile P --region af-south-1 --stack system-sentinel \
        --admin-email it-lead@example.com --domain sentinel.example.com --ca-cert issuing-ca.pem

| Part | What it does |
|---|---|
| S3 bucket | `raw/` the Macs' uploads (kept 7 days), `merged/` what Athena reads (kept 400 days), `directory/` serial to person, `athena/` query results (7 days) |
| Roles Anywhere | Macs sign in with their MDM certificate and can only write their own file |
| Merge job (Lambda, every 5 min) | Joins uploads into one file per 10 minutes, forces the device ID to the file name, skips oversized or malformed files, keeps made-up Macs (ZZTEST*) in their own files |
| Glue + Athena | `reports` table over `merged/` (partition projection by day), `directory` table, a workgroup with a 10 GB per-query cap |
| API (API Gateway + Lambda) | Five fixed queries; no SQL from the browser. Only signed-in users (Cognito JWT) |
| Cognito | Invited users only. First sign-in with the emailed one-time password, then a passkey |
| CloudFront + private bucket | The console, with strict security headers; `/api/*` goes to the API |

## Experience score

Every 2-minute report starts on 100 and loses points by cause (memory, processor, heat, Wi-Fi,
office network, internet and Zscaler, DNS). The console always shows the cause with the score.
The weights are in `metrics/lambda/api/api.py` and on the console's "How the score works" page.

## People directory

`directory/*.csv` with the header `serial,person,department,office`. Export it from the MDM
(Intune: Devices > Export; Jamf: Advanced Computer Search). Without it, Macs show by serial
under "Unassigned".

## Made-up fleet

    python3 metrics/fake-fleet.py --days 7 --upload --stack STACK --aws-profile P --region R
    python3 metrics/fake-fleet.py --delete --stack STACK --aws-profile P --region R

## Local preview

The console runs from `metrics/console/` with a `config.json` of `{"local": true}` and any
server that answers `/api/*` (for example by invoking the API Lambda directly).
