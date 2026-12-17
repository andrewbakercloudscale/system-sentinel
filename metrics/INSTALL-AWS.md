# Installing System Sentinel Fleet in your own AWS account

[Back to metrics/README.md](README.md) · Console details: [CONSOLE.md](CONSOLE.md) · What a Mac sends: [COLLECTOR.md](COLLECTOR.md) · MDM settings: [../docs/ENTERPRISE.md](../docs/ENTERPRISE.md)

System Sentinel Fleet is the metrics backend and web console for System Sentinel on your
company's Macs. You install it in **your own AWS account**. The Macs write to a bucket you
own, and the console runs in the same account. Nothing about your Macs is sent to anyone else.

One script, `metrics/setup-aws.sh`, creates and updates everything. A second script,
`metrics/make-setup.sh`, writes the configuration profiles your MDM pushes to the Macs.

What IT gets: a console with the fleet's experience score and its causes, who to call, apps,
security tools, hardware planning, power, and **ISP performance**, which compares the home and
office internet providers your people use, from data every Mac gathers by itself (app 1.0.26 or
later). The same figures can be asked in plain English from an AI assistant through the
read-only fleet MCP server ([mcp/README.md](mcp/README.md)). Pages: [CONSOLE.md](CONSOLE.md).

## Contents

1. [What gets installed](#1-what-gets-installed)
2. [Prerequisites](#2-prerequisites)
3. [Deploy the stack](#3-deploy-the-stack)
4. [DNS records](#4-dns-records)
5. [Verify the install](#5-verify-the-install)
6. [Invite the first admins](#6-invite-the-first-admins)
7. [Upload the people directory](#7-upload-the-people-directory)
8. [Try it with made-up data](#8-try-it-with-made-up-data)
9. [Configure the Macs through MDM](#9-configure-the-macs-through-mdm)
10. [Updating](#10-updating)
11. [Costs](#11-costs)
12. [Security and privacy](#12-security-and-privacy)
13. [Troubleshooting](#13-troubleshooting)
14. [Uninstall](#14-uninstall)

---

## 1. What gets installed

![System Sentinel Fleet architecture: Macs upload through IAM Roles Anywhere to an S3 bucket, a Lambda merges the uploads, Athena queries them, and the console runs on CloudFront, API Gateway and Lambda, all in your own AWS account](docs/architecture.svg)

One CloudFormation stack (default name `system-sentinel`) in one region, plus a few items
outside it.

| Part | AWS services | What it does |
|---|---|---|
| Data bucket | S3 | `raw/` each Mac's uploads (kept 7 days), `merged/` the reports, a file per minute, `pq/` the same reports as Parquet an hour and then a day at a time, `roll/` each Mac's day (and each app's on it) in a row, for pages that look back weeks or months (all three kept 760 days by default, so the console can show two years), `directory/` the people list, `netdiag/` the network checks people run (90 days), `athena/` query results (7 days), `cache/` saved console answers (1 day), `config/` the console's security tools list. Encrypted, HTTPS only, no public access. Kept if the stack is deleted. |
| Mac sign-in | IAM Roles Anywhere, IAM | A Mac proves who it is with a certificate your MDM issued (common name = its serial number) and gets one-hour credentials that can **only write its own files** (its reports, and its own `netdiag/<serial>/` folder). It cannot read, list or delete anything. |
| Merge job | Lambda (Python, arm64), EventBridge | Every 5 minutes, joins the uploads into one file per minute, each minute merged by its own invocation side by side (tested with 20,000 Macs). Forces the device ID to the file name, skips files over 2 MB and malformed lines. Then compacts each finished hour and day into `pq/`, and rolls each finished day up into `roll/`. |
| Query layer | Glue, Athena | `reports` and `directory` tables; a workgroup with a 10 GB scan limit per query. |
| Console API | API Gateway (HTTP API), Lambda | A fixed set of queries. No SQL is accepted from the browser. Only signed-in people. Answers are kept 10 minutes (2 for Urgent Attention). |
| Console sign-in | Lambda (Node.js), DynamoDB, Secrets Manager, SES | Invited people only. Passkeys, a one-time invite link, or a 6-digit code by email. No passwords. The DynamoDB table is kept if the stack is deleted. |
| Console site | S3 (private), CloudFront | The web console, with strict security headers. `/api/*` and `/auth/*` go to the API. Big answers are served from `/r/`, only with a valid sign-in cookie (a CloudFront function checks it). |

Outside the stack:

| Item | Where | Made by |
|---|---|---|
| `system-sentinel-deploy-ACCOUNT-REGION` bucket | Same region | `setup-aws.sh`, holds the Lambda code (files expire after 30 days) |
| ACM certificate for your console address | us-east-1 (CloudFront requires it) | `setup-aws.sh --domain` |
| Pilot certificate authority | `~/.system-sentinel-metrics-ca` on your Mac | `--pilot-ca` or `make-setup.sh --pilot` only |

---

## 2. Prerequisites

### Checklist

- [ ] An AWS account you control. A dedicated account (or one per environment) is simplest.
- [ ] A Mac with the AWS CLI **version 2**, `openssl`, `python3` and `git`. `make-setup.sh`
      needs macOS (`plutil`, `uuidgen`).
- [ ] An AWS CLI profile that can create the resources above (see the policy below).
- [ ] A region chosen and enabled.
- [ ] The **public certificate (PEM) of the CA that issues your Macs' certificates** (your
      MDM's SCEP or PKI issuing CA). Not its private key. For a small pilot without MDM you can
      skip this and use `--pilot-ca`.
- [ ] Optional: a console address such as `sentinel.example.com`, and access to its DNS.
- [ ] Optional: an email address on a domain you control, such as `sentinel@example.com`, for
      the 6-digit sign-in codes, and access to that domain's DNS.
- [ ] Macs on macOS 14 or later, managed by an MDM (Jamf, Intune, Kandji/Iru, Mosyle,
      Workspace ONE or similar), running a System Sentinel version that includes fleet
      metrics (see [step 9](#9-configure-the-macs-through-mdm)).

### Step 1: get the code

```bash
git clone --branch metrics https://github.com/andrewbakercloudscale/system-sentinel.git
cd system-sentinel
ls metrics/setup-aws.sh metrics/make-setup.sh    # both must exist
```

The fleet console lives on the `metrics` branch until it is merged into `main`.

All commands in this guide run from the repository's top folder.

### Step 2: an AWS identity that can deploy

The simplest choice is an administrator role in a dedicated account. If you need less, attach
this policy to the role or user that runs `setup-aws.sh`. Replace `ACCOUNT_ID`. It assumes the
stack name starts with `system-sentinel` (CloudFormation names the roles, functions, table and
buckets after the stack); change the `system-sentinel` prefixes if you use another name.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "CloudFormation",
      "Effect": "Allow",
      "Action": "cloudformation:*",
      "Resource": "*"
    },
    {
      "Sid": "StackRoles",
      "Effect": "Allow",
      "Action": [
        "iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:UpdateRole", "iam:TagRole", "iam:UntagRole",
        "iam:UpdateAssumeRolePolicy", "iam:PutRolePolicy", "iam:GetRolePolicy", "iam:DeleteRolePolicy",
        "iam:AttachRolePolicy", "iam:DetachRolePolicy", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies",
        "iam:PassRole"
      ],
      "Resource": "arn:aws:iam::ACCOUNT_ID:role/system-sentinel-*"
    },
    {
      "Sid": "Buckets",
      "Effect": "Allow",
      "Action": "s3:*",
      "Resource": ["arn:aws:s3:::system-sentinel*", "arn:aws:s3:::system-sentinel*/*"]
    },
    {
      "Sid": "FunctionsTableLogs",
      "Effect": "Allow",
      "Action": ["lambda:*", "dynamodb:*", "logs:*"],
      "Resource": [
        "arn:aws:lambda:*:ACCOUNT_ID:function:system-sentinel-*",
        "arn:aws:dynamodb:*:ACCOUNT_ID:table/system-sentinel-*",
        "arn:aws:logs:*:ACCOUNT_ID:log-group:/aws/lambda/system-sentinel-*",
        "arn:aws:logs:*:ACCOUNT_ID:log-group:/aws/lambda/system-sentinel-*:*"
      ]
    },
    {
      "Sid": "OtherServices",
      "Effect": "Allow",
      "Action": [
        "events:*", "glue:*", "athena:*", "apigateway:*", "secretsmanager:*", "ses:*",
        "cloudfront:*", "cloudfront-keyvaluestore:*", "acm:*", "rolesanywhere:*", "lambda:GetLayerVersion",
        "logs:DescribeLogGroups"
      ],
      "Resource": "*"
    },
    {
      "Sid": "ChecksOnly",
      "Effect": "Allow",
      "Action": [
        "sts:GetCallerIdentity", "iam:SimulatePrincipalPolicy", "account:GetRegionOptStatus", "ec2:DescribeRegions"
      ],
      "Resource": "*"
    }
  ]
}
```

Notes:

- `setup-aws.sh` deploys with your own credentials (no CloudFormation service role). Anyone
  who can run it can change the stack, read the data bucket and invite console users. Treat
  this policy as an administrator policy for System Sentinel.
- Organizations SCPs that block a service or region apply too. Check with your cloud team.
- The day-to-day admin tasks (inviting people, uploading the people list) need only DynamoDB
  on the auth table, S3 on the data and site buckets, `cloudfront:CreateInvalidation`,
  `cloudformation:DescribeStacks`, `secretsmanager:GetSecretValue` on the session secret,
  `cloudfront-keyvaluestore:DescribeKeyValueStore`, `GetKey` and `PutKey` (every run checks
  the sign-in secret CloudFront holds) and, for emailed invites, `ses:SendEmail` and
  `ses:GetEmailIdentity`.

### Step 3: an AWS CLI profile

```bash
aws --version                                  # must say aws-cli/2.x
aws configure sso --profile sentinel-admin     # with IAM Identity Center
# or: aws configure --profile sentinel-admin   # with access keys
aws sts get-caller-identity --profile sentinel-admin
```

### Step 4: choose a region

- Choose the region where your data should live, usually closest to your Macs. Everything is
  in that region except the console's TLS certificate (always us-east-1, a CloudFront rule) and
  CloudFront itself, which is global.
- The region must offer IAM Roles Anywhere, SES, Athena, Glue, HTTP APIs and Lambda on arm64.
  The checker in step 5 tests this.
- **Opt-in regions** such as **af-south-1 (Cape Town)**, eu-south-1, me-south-1 and
  ap-east-1 must be enabled first: AWS console, account menu, **Account**, **AWS Regions**,
  Enable. It can take from minutes to a few hours.

  ```bash
  aws account get-region-opt-status --region-name af-south-1 --profile sentinel-admin --region us-east-1
  ```

- The console shows hours in `Africa/Johannesburg` by default. Set `--time-zone` (an IANA
  name such as `Europe/London`) to your own.

### Step 5: run the prerequisite checker

Read-only. It changes nothing in AWS or on your Mac.

```bash
bash metrics/scripts/aws-prereqs.sh --aws-profile sentinel-admin --region af-south-1 \
    --ca-cert issuing-ca.pem --mail-from sentinel@example.com --domain sentinel.example.com
```

It checks the CLI version, your sign-in, that the region is enabled and its services answer,
whether a stack or Athena database already exists, SES sandbox status, any existing console
certificate, that the CA file is a public CA certificate (and prints its common name, which you
need in step 9), and, with the IAM policy simulator, a sample of the actions the deploy needs.
Fix every `FAIL`. Read every `WARN`.

### Step 6: get the issuing CA certificate

Download the issuing CA's certificate from your MDM or PKI (for example Intune Cloud PKI or the
CA behind your SCEP/NDES server). If it is in DER form (`.cer`, binary), convert it:

```bash
openssl x509 -inform der -in issuing-ca.cer -out issuing-ca.pem
openssl x509 -in issuing-ca.pem -noout -subject -enddate      # note the CN
```

Give one certificate: the CA that signs the Macs' certificates directly.

---

## 3. Deploy the stack

### The command

The general form. Replace the words in capitals:

```bash
bash metrics/setup-aws.sh \
    --aws-profile PROFILE \
    --region REGION \
    --stack STACK \
    --ca-cert issuing-ca.pem \
    --mail-from SENDER@YOUR-DOMAIN \
    --domain CONSOLE.YOUR-DOMAIN \
    --time-zone TIME/ZONE \
    --admin-email FIRST-ADMIN@YOUR-DOMAIN
```

| Placeholder | Example | What it is |
|---|---|---|
| `PROFILE` | `sentinel-admin` | Your AWS CLI profile (step 3 of the prerequisites) |
| `REGION` | `af-south-1` | Where the data lives (step 4) |
| `STACK` | `system-sentinel` | The stack's name. Keep the default unless you have a reason |
| `issuing-ca.pem` | | Your MDM's issuing CA, public certificate only (step 6). Or `--pilot-ca` instead, see below |
| `SENDER@YOUR-DOMAIN` | `sentinel@example.com` | The address the sign-in codes and invitations come from. You add 3 DNS records for its domain |
| `CONSOLE.YOUR-DOMAIN` | `sentinel.example.com` | Optional. The console's own address |
| `TIME/ZONE` | `Africa/Johannesburg` | Optional. The time zone the console shows hours in |
| `FIRST-ADMIN@YOUR-DOMAIN` | `it-lead@example.com` | Optional. The first person to invite |

A first pilot can be as short as this (no MDM certificates, no custom address):

```bash
bash metrics/setup-aws.sh --aws-profile PROFILE --region REGION --stack STACK \
    --pilot-ca --mail-from SENDER@YOUR-DOMAIN
```

The rest of this guide uses the example values: profile `sentinel-admin`, region `af-south-1`,
stack `system-sentinel`, domain `example.com`.

### All options

| Option | Required | Meaning |
|---|---|---|
| `--region R` | yes | The region for everything. |
| `--aws-profile P` | no | AWS CLI profile. Without it, the default credentials. |
| `--stack NAME` | no | Stack name, default `system-sentinel`. |
| `--ca-cert FILE` | first run | The Macs' issuing CA (public certificate). Later runs keep the one already there. |
| `--pilot-ca` | instead of `--ca-cert` | Makes (or reuses) a pilot CA in `~/.system-sentinel-metrics-ca` for a few Macs without MDM. Keep `ca.key` private and backed up. |
| `--domain NAME` | no | Console address. Without it, the console uses `https://dxxxx.cloudfront.net/`. **Give it on every run.** |
| `--mail-from ADDR` | no | Sender of the 6-digit codes and the invitation emails. Without it, people sign in with invite links and passkeys only. Later runs keep it. |
| `--time-zone TZ` | no | Hours on the console. Default `Africa/Johannesburg`. **Give it on every run.** |
| `--keep-days N` | no | Days the merged reports, Parquet and daily rollups are kept, default 760 (two years, for the Mac types and Power views over time). Later runs keep it. |
| `--raw-days N` | no | Days each Mac's raw uploads are kept, default 7. Use 1 with anonymous IDs. Later runs keep it. |
| `--netdiag-days N` | no | Days the "Diagnose my network" checks are kept, default 90. Later runs keep it. |
| `--admin-email E` / `--invite E` | no | Invite a person (step 6). Emails them a one-time link once the `--mail-from` domain is verified; until then it prints the link for you to send yourself. |
| `--remove E` | no | Remove a person and their passkeys. |
| `--site-only` | no | No stack update: only upload the console files (and process `--invite`/`--remove`). |
| `-h`, `--help` | no | Print the options. |

### Pilot CA or your MDM's CA

The Macs sign in to AWS with a certificate. AWS trusts **one** certificate authority (CA) for
this: the stack's trust anchor.

| | `--pilot-ca` | `--ca-cert issuing-ca.pem` (production) |
|---|---|---|
| Who issues the Macs' certificates | `make-setup.sh --pilot`, on your admin Mac | Your MDM, through SCEP or its own PKI |
| Where the CA's key lives | `~/.system-sentinel-metrics-ca/ca.key` on your admin Mac | Your PKI. AWS only ever gets the public certificate |
| How a certificate reaches a Mac | One profile file per Mac, sent to its owner, double-clicked | The MDM pushes it; nobody handles keys |
| Certificate life | 90 days (`make-setup.sh --days N`); the CA itself 1 year | Your PKI's policy; the MDM renews |
| Good for | 5 to 20 Macs, to try it | The whole estate |

- Switching from the pilot CA to your MDM's CA (`--ca-cert`) replaces it at once. Pilot Macs
  stop sending until they have a certificate from the new CA.
- Never give `--ca-cert` a file holding a private key. The script refuses it.

### What happens, in order

1. Checks you are signed in and prints the account, region and stack.
2. Checks the CA file is a PEM certificate without a private key (with `--pilot-ca`, makes the
   pilot CA first if there is none).
3. With `--domain`: asks ACM in us-east-1 for a certificate, prints **one CNAME** to add, and
   waits until it is validated (usually minutes; it gives up after about an hour, in which case
   add the record and run the same command again).
4. Creates the code bucket if needed, packages the Lambdas and deploys the stack. The first
   deploy takes about 5 to 15 minutes, mostly CloudFront.
5. Copies the sign-in secret into CloudFront (so big answers under `/r/` open only for
   signed-in people). Never printed.
6. Uploads the console files and clears the CloudFront cache.
7. Prints the console address, the DNS records still needed, and the next commands.
8. Invites `--admin-email`, if given.

Typical end of the output:

```text
Console:  https://sentinel.example.com/
DNS:      CNAME  sentinel.example.com  ->  d111111abcdef8.cloudfront.net   (Cloudflare: DNS only, grey cloud)
Mail:     add these 3 CNAME records for example.com (Cloudflare: DNS only, grey cloud) so the codes can be sent:
            abc123._domainkey.example.com  ->  abc123.dkim.amazonses.com
            def456._domainkey.example.com  ->  def456.dkim.amazonses.com
            ghi789._domainkey.example.com  ->  ghi789.dkim.amazonses.com
Macs:     bash metrics/make-setup.sh --stack system-sentinel --aws-profile sentinel-admin --region af-south-1 ...
People:   aws s3 cp people.csv s3://system-sentinel-bucket-xxxx/directory/people.csv   (serial,person,department,office)

Invite:   it-lead@example.com can open this link once, within 7 days, and add a passkey:
          https://sentinel.example.com/#invite=...
```

Once the mail records are in and verified, the `Mail:` lines say `6-digit codes come from ...`
instead, and invitations are emailed rather than printed.

Save this output. The invite link is a key: send it only to that person.

---

## 4. DNS records

Add the records `setup-aws.sh` prints. If your DNS is on Cloudflare, set each to
**DNS only (grey cloud)**: proxied records break certificate validation and DKIM.

| When | Type | Name | Value | Purpose |
|---|---|---|---|---|
| `--domain`, during the run | CNAME | `_xxxx.sentinel.example.com` | `_yyyy.acm-validations.aws` | Proves to ACM you own the name. Keep it: ACM uses it to renew. |
| `--domain`, after the run | CNAME | `sentinel.example.com` | `dxxxx.cloudfront.net` | Points the console address at CloudFront. |
| `--mail-from` | CNAME ×3 | `TOKEN._domainkey.example.com` | `TOKEN.dkim.amazonses.com` | DKIM, which verifies the mail domain in SES. |

Use the exact names and values printed; the ones above are examples. Print them again any
time by re-running the same `setup-aws.sh` command, or:

```bash
P="--profile sentinel-admin --region af-south-1"; S=system-sentinel
aws cloudformation describe-stacks $P --stack-name $S \
    --query "Stacks[0].Outputs[?OutputKey=='MailDkim' || OutputKey=='CloudFrontDomain'].[OutputKey,OutputValue]" --output text
```

Check them:

```bash
dig +short CNAME sentinel.example.com
aws sesv2 get-email-identity --email-identity example.com $P --query '[VerifiedForSendingStatus,DkimAttributes.Status]'
```

SES shows `True` / `SUCCESS` once DKIM is seen, usually within an hour (AWS allows up to 72
hours).

### SES sandbox

New SES accounts are in **sandbox** in each region: mail goes only to verified identities. Once
your domain is verified, codes reach every address on that domain, which is usually everyone
you invite. If an admin uses another domain, request production access: SES console, **Account
dashboard**, **Request production access**, in the same region.

Without `--mail-from`, skip this section: sign-in works with invite links and passkeys.

---

## 5. Verify the install

```bash
P="--profile sentinel-admin --region af-south-1"; S=system-sentinel

# Stack status and outputs
aws cloudformation describe-stacks $P --stack-name $S --query 'Stacks[0].[StackStatus]' --output text
aws cloudformation describe-stacks $P --stack-name $S --query 'Stacks[0].Outputs' --output table

# The merge job runs every 5 minutes (it has nothing to do until Macs send)
MERGE=$(aws cloudformation describe-stacks $P --stack-name $S --query "Stacks[0].Outputs[?OutputKey=='MergeFunctionName'].OutputValue" --output text)
aws logs tail "/aws/lambda/$MERGE" $P --since 30m

# The console answers
curl -sI https://sentinel.example.com/ | head -1                     # HTTP/2 200
curl -s  https://sentinel.example.com/api/fleet                      # {"error": "signed out"}
```

Then open the console address in a browser and sign in with the invite link (step 6).

---

## 6. Invite the first admin, who invites everyone else

Invite one person here, the support team lead: `--admin-email` makes them an **admin**. They then
invite the rest of the team themselves from the console: **Account ▾ → People: invite and
remove**. No one else needs AWS access.

On the **People** page an admin can:

- **Send invite**: type an email address, tick **Admin** if they may invite others too. The
  console emails a one-time link, valid 7 days. If the email cannot be sent (no `--mail-from`,
  the domain's DKIM records not added yet, or SES still in sandbox for that address), the page
  shows the link with a **Copy link** button to send yourself, only to that person.
- **Resend invite** / **Send new link**: a fresh link, for someone who lost theirs or a new
  device.
- **Make admin** / **Make member**.
- **Remove**: deletes the person and their passkeys at once (click twice to confirm).
- See each person's role, passkey count ("None yet" means the invite has not been used), who
  invited them and when.

Admins cannot remove themselves or change their own role, so there is always at least one.
Members see the whole console but not who else has access. Everyone signed in sees every Mac.

The same from the command line (for the first admin, or if the last admin leaves):

```bash
P_ARGS="--aws-profile sentinel-admin --region af-south-1 --stack system-sentinel"

# Invite an admin (no stack update)
bash metrics/setup-aws.sh $P_ARGS --site-only --admin-email support-lead@example.com

# Invite a member
bash metrics/setup-aws.sh $P_ARGS --site-only --invite analyst@example.com

# Remove someone and their passkeys
bash metrics/setup-aws.sh $P_ARGS --site-only --remove former-admin@example.com
```

- Once the mail domain is verified in SES, `--invite` emails the link. Before that, it prints
  the link for you to send yourself.
- The link works **once**, within **7 days**. It signs the person in and asks them to add a
  passkey (Face ID, Touch ID, Windows Hello or a security key).
- After that they sign in at the console address with the passkey, or with a 6-digit code by
  email (if `--mail-from` is set). Codes last 10 minutes, allow 5 tries, and one can be sent
  every 30 seconds.
- A session lasts 12 hours. After `--remove`, a session already open can keep working until it
  ends (up to 12 hours).
- Passkeys belong to the console's address. If you change `--domain`, everyone adds a passkey
  again (sign in with a code or a new invite link first).

List who has access:

```bash
TABLE=$(aws cloudformation describe-stacks --profile sentinel-admin --region af-south-1 --stack-name system-sentinel \
    --query "Stacks[0].Outputs[?OutputKey=='AuthTableName'].OutputValue" --output text)
aws dynamodb scan --profile sentinel-admin --region af-south-1 --table-name "$TABLE" \
    --filter-expression "begins_with(pk, :u)" --expression-attribute-values '{":u":{"S":"user#"}}' \
    --projection-expression email --query 'Items[].email.S' --output text
```

---

## 7. Upload the people directory

Without it, Macs show by serial number under "Unassigned". With it, the console shows each
Mac's person, department and office.

Format: a CSV with this exact header and one row per Mac.

```csv
serial,person,department,office
C02ABC123XYZ,Jane Example,Finance,Cape Town HQ
FVFXYZ789ABC,Sam Example,Engineering,Johannesburg
```

- `serial` must match the Mac's serial number exactly: capitals, no spaces.
- Use quotes around values that contain commas: `"Example, Jane"`.
- Save with Unix line endings (LF) and UTF-8.
- Every `.csv` under `directory/` is read. Keep one file, `people.csv`, and replace it.

Export from your MDM: Intune, **Devices**, **macOS**, **Export**; Jamf Pro, **Advanced Computer
Search** with serial number, user name, department and building, then **Export**. Rename the
columns to the header above.

A clean-up and upload, as a script:

```bash
#!/bin/bash
# Usage: bash upload-people.sh export.csv
# export.csv must already have the columns serial,person,department,office in that order.
set -euo pipefail
P=(--profile sentinel-admin --region af-south-1); S=system-sentinel
BUCKET=$(aws cloudformation describe-stacks "${P[@]}" --stack-name "$S" \
    --query "Stacks[0].Outputs[?OutputKey=='BucketName'].OutputValue" --output text)
OUT=$(mktemp)
{ echo "serial,person,department,office"
  tail -n +2 "$1" | tr -d '\r' | awk -F, 'BEGIN{OFS=","} { gsub(/ /, "", $1); $1 = toupper($1); print }'
} > "$OUT"
echo "$(($(wc -l < "$OUT") - 1)) rows"
aws s3 cp "$OUT" "s3://$BUCKET/directory/people.csv" "${P[@]}" --sse AES256
rm -f "$OUT"
```

(The `awk` step assumes the serial column has no quoted commas; that is true of serial numbers.)

The console picks up the new file on its next query. Macs set to `MetricsAnonymous` cannot be
matched to the directory; they show by anonymous ID.

---

## 8. Try it with made-up data

`fake-fleet.py` makes reports for 50 made-up Macs (IDs starting `ZZTEST`) with problems built
in to find: a slow office network, an app crashing, Macs swapping, disks nearly full and so on.
It never touches real Macs' files.

```bash
# See the console with 7 days of made-up data
python3 metrics/fake-fleet.py --days 7 --upload --stack system-sentinel --aws-profile sentinel-admin --region af-south-1

# Remove it before real Macs report (deletes only ZZTEST files, their pq/ and roll/ g=test
# folders, directory/zztest-people.csv and netdiag/ZZTEST*)
python3 metrics/fake-fleet.py --delete --stack system-sentinel --aws-profile sentinel-admin --region af-south-1
```

`--upload` sends the files, uploads `directory/zztest-people.csv`, and runs the merge job over
those days, so the console shows them within a minute. It also uploads five made-up network
checks and gives the Macs made-up internet providers. Options: `--macs N` (default 50),
`--days N` (default 3), `--history MONTHS` (one report a working day per Mac for that many
months before, for the Mac types and Power views). Without `--upload` it only writes the files
to `dist/fake-fleet/`.

Made-up Macs appear alongside real ones in the console. Delete them before you go live.

---

## 9. Configure the Macs through MDM

Each Mac needs four things, in this order:

| # | What | From |
|---|---|---|
| 1 | Settings profile with the six `Metrics*` keys | `metrics/make-setup.sh` |
| 2 | A certificate whose common name is the Mac's serial, from your issuing CA | Your MDM (SCEP/PKI payload) |
| 3 | System Sentinel 1.0.26 or later, with its managed settings | GitHub release `.pkg`, `docs/SystemSentinel-Managed.mobileconfig` |
| 4 | Optional: privacy (PPPC) profile, with Full Disk Access if you want folder sizes | `scripts/make-pppc.sh` |

Which app version:

| Version | What it adds to fleet metrics |
|---|---|
| 1.0.14 | Fleet metrics (the reports). Signed by the publisher's Developer ID |
| 1.0.15 | Process starts (the Processes page) |
| 1.0.26 | The internet provider of each network minute (the ISP performance page) |

Deploy 1.0.26 or later so every console page has data. In the app, **Settings** shows a
**Fleet metrics** card when the profile is in place.

In short, IT pushes through the MDM: the settings profile (9.1), the certificate profile (9.2),
the app with its managed settings (9.3) and, optionally, the privacy profile (9.4). Scope all of
them to the same group of Macs.

### 9.1 Make the settings profile

```bash
bash metrics/make-setup.sh --stack system-sentinel --aws-profile sentinel-admin --region af-south-1 \
    --mdm intune --issuer "Example Issuing CA" --org "Example Ltd"
```

- `--mdm`: `jamf`, `intune`, `kandji`, `mosyle`, `workspaceone` or `other`.
- `--issuer`: the **common name** of the issuing CA, exactly as `aws-prereqs.sh` or
  `openssl x509 -noout -subject` printed it. The app picks the certificate whose issuer and
  subject common names match exactly.
- `--org`: shown as the profile's organisation.

It reads the stack's outputs (changes nothing in AWS) and writes, in `dist/metrics-setup/`:

| File | What |
|---|---|
| `SystemSentinel-Metrics.mobileconfig` | The settings profile for every Mac: bucket, region, trust anchor, profile and role ARNs, issuer, and the data collection controls at their defaults |
| `SETUP.md` | The values, and the MDM-specific steps |

Before uploading, review the data collection controls in the profile (all optional, details in
[docs/ENTERPRISE.md](../docs/ENTERPRISE.md#data-collection-controls-fleet-metrics)):

| Key | Default | Use |
|---|---|---|
| `MetricsCollectApps` | `true` | Per-app CPU, memory, graphics, network |
| `MetricsCollectCrashes` | `true` | Crash and out-of-memory counts by program |
| `MetricsCollectNetwork` | `true` | Per-minute Wi-Fi, VPN, latency, DNS rows, and the internet provider (name, AS number, public IP). Off empties the Network and ISP performance pages |
| `MetricsCollectStorageScan` | `true` | Folder sizes and "could be cleaned" figures |
| `MetricsAnonymous` | `false` | Send `ANON` + 16 hex digits instead of the serial |
| `MetricsAnonymousSalt` | built-in, public | **Set your own** long random secret if you use anonymous IDs |
| `MetricsUploadMinutes` | `2` | 2 to 60. Fewer uploads, fewer S3 requests |
| `MetricsQueueDays` | `7` | 1 to 14 days of unsent reports kept on the Mac |
| `MetricsPaused` | `false` | `true` stops sending without removing the profile |

### 9.2 The certificate

Every MDM needs a certificate profile (SCEP, or the MDM's own PKI) with:

- **Subject:** `CN=<serial number variable>` and nothing else in the CN.
- **Key usage:** Digital signature. **Extended key usage:** Client Authentication
  (`1.3.6.1.5.5.7.3.2`).
- **Allow all apps access** to the private key: on. Key not extractable.
- Issued by the CA you gave `--ca-cert`.
- Your CA must not let a Mac ask for a certificate in another Mac's name.

| MDM | Serial variable | Where |
|---|---|---|
| Jamf Pro | `$SERIALNUMBER` | Computers, Configuration Profiles, New: upload `SystemSentinel-Metrics.mobileconfig`. Certificate: a SCEP (or AD CS) payload in a second profile, "Allow all apps access" ticked. |
| Intune | `{{SerialNumber}}` | Devices, macOS, Configuration, Create, Templates, Custom: upload the profile, channel **Device**. Certificate: a Trusted certificate profile for the issuing CA, then a SCEP certificate profile (or Cloud PKI), channel Device, key usage Digital signature, EKU Client Authentication, "Allow all apps access to private key" on. |
| Kandji / Iru | `$SERIAL_NUMBER` (check the profile variable list) | Library, Add new, Custom Profile: upload the profile. Certificate: a SCEP Library item, "Allow all apps access" on. |
| Mosyle | `%SerialNumber%` (check the profile variable list) | Management, Custom Profiles: upload the profile. Certificate: Certificates, SCEP, "Allow all apps access" on. |
| Workspace ONE | `{DeviceSerialNumber}` | Resources, Profiles, Add, macOS, Device: Custom Settings with the profile's inner payload. Certificate: a SCEP payload from a CA under Enterprise Integration, "Allow all apps access" on. |
| Other | the MDM's serial variable | Upload as a custom device-level profile; add a SCEP or ACME certificate payload. |

`dist/metrics-setup/SETUP.md` repeats the steps for the MDM you chose.

### 9.3 The app and its managed settings

Follow [docs/ROLLOUT.md](../docs/ROLLOUT.md). In short:

1. Upload `docs/SystemSentinel-Managed.mobileconfig` (replace `corp.example.com` and the
   organisation name).
2. Upload the `System-Sentinel-VERSION.pkg` from
   https://github.com/andrewbakercloudscale/system-sentinel/releases and check its SHA-256
   against `SHA256SUMS-VERSION.txt`.

### 9.4 Privacy profile and Full Disk Access (optional)

```bash
# On a Mac with the release's app installed
bash scripts/make-pppc.sh "/Applications/System Sentinel.app" --full-disk-access
# writes dist/SystemSentinel-Privacy.mobileconfig
```

- Pre-approves Apple Events to Finder (empty the Trash), Google Chrome and System Events. Never
  Terminal.
- `--full-disk-access` adds Full Disk Access, so the 6-hourly storage scan can size every
  folder. Without it, fleet metrics still work; the scan reports `fulldiskaccess: false` and
  sizes only what it can read.
- The profile is tied to the app's code signature. Make a new one if the publisher's signing
  identity changes (for example, builds before and after 1.0.14).

### 9.5 Scope and check

Scope all profiles to a pilot group of 10 to 20 Macs first. On a pilot Mac:

```bash
sudo profiles show -type configuration | grep -A2 Metrics
security find-certificate -a -c "$(system_profiler SPHardwareDataType | awk '/Serial/ {print $4}')" | grep -E 'labl|issu'
```

Then System Sentinel, **Settings**, **Fleet metrics**: it shows the values set by your
organisation, what would be sent, when it last went, and any error.

In AWS, uploads appear under `raw/` within a few minutes of the Mac being in use:

```bash
BUCKET=$(aws cloudformation describe-stacks --profile sentinel-admin --region af-south-1 --stack-name system-sentinel \
    --query "Stacks[0].Outputs[?OutputKey=='BucketName'].OutputValue" --output text)
aws s3 ls "s3://$BUCKET/raw/$(date -u +%F)/" --recursive --profile sentinel-admin --region af-south-1 | tail -5
```

The console shows them after the next merge (every 5 minutes).

A Mac sends **only while in use**: nothing while locked, asleep, with the display off, or
logged out.

### 9.6 Roll out in stages

| Stage | Macs | Move on when |
|---|---|---|
| 1. Pilot | 10 to 20, IT staff and volunteers in more than one office | Each shows in the console under its person; Settings, Fleet metrics shows no error; the ISP performance page lists their providers |
| 2. Early group | About 10% of the estate, a mix of offices, departments and home workers | A week of data; no complaints about speed or battery; S3 and Athena costs in line with section 11 |
| 3. Everyone | The rest, in a few waves | Watch the Overview and Urgent Attention pages after each wave |

- Before stage 1: deploy (section 3), add the DNS records (4), invite the admins (6), upload the
  people directory (7), and delete any made-up data (8).
- Each stage only widens the MDM scope of the same profiles. Nothing changes in AWS.
- Each Mac signs in to AWS about once an hour. IAM Roles Anywhere allows 20 sign-ins a second
  per account by default (quota L-A9D9612A). Many Macs waking at the same time can come close:
  for thousands of Macs, ask AWS to raise it before stage 3 (see docs/SCALE-TEST-20K.md).
- To stop at any stage: remove the settings profile from the group. Sending stops at once.

### Pilot without MDM

For a few Macs, with the stack deployed using `--pilot-ca`:

```bash
bash metrics/make-setup.sh --stack system-sentinel --aws-profile sentinel-admin --region af-south-1 \
    --pilot C02ABC123XYZ FVFXYZ789ABC
```

This writes one profile per Mac in `dist/metrics-setup/pilot/`, each holding that Mac's
private key and a 90-day certificate (`--days N` to change). Send each file only to its owner,
never by public link, and delete it once installed. The person double-clicks it and approves it
in System Settings, General, Device Management. Run the command again for new certificates
before they expire.

---

## 10. Updating

```bash
cd system-sentinel
git pull
bash metrics/setup-aws.sh --aws-profile sentinel-admin --region af-south-1 --stack system-sentinel \
    --domain sentinel.example.com --time-zone Africa/Johannesburg
```

- **Always pass the same `--domain` and `--time-zone` as before.** If `--domain` is left out,
  the update removes the custom address from CloudFront, the console moves to its
  `cloudfront.net` address and existing passkeys stop working. If `--time-zone` is left out, it
  goes back to `Africa/Johannesburg`.
- `--ca-cert`, `--mail-from`, `--keep-days`, `--raw-days` and `--netdiag-days` keep their
  previous values when left out.
- Console files only: add `--site-only`.
- New issuing CA: add `--ca-cert new-ca.pem`. It replaces the old one at once, so Macs need
  certificates from the new CA first.
- The run is safe to repeat; with nothing changed, CloudFormation reports no changes.

Keep the command you use in a script so updates repeat it exactly:

```bash
#!/bin/bash
# update-sentinel.sh: the one command this company uses to deploy and update.
set -euo pipefail
cd "$(dirname "$0")/system-sentinel"
git pull --ff-only
bash metrics/setup-aws.sh --aws-profile sentinel-admin --region af-south-1 --stack system-sentinel \
    --domain sentinel.example.com --mail-from sentinel@example.com --time-zone Africa/Johannesburg "$@"
```

---

## 11. Costs

Everything is pay-per-use in your account, billed by AWS. Costs grow with the number of Macs,
hours in use, and how often people use the console.

| Service | What drives the cost | How to lower it |
|---|---|---|
| S3 requests | Each Mac uploads once per `MetricsUploadMinutes` while in use (default every 2 minutes, about 30 an hour). The merge job reads them every 5 minutes. | Raise `MetricsUploadMinutes` (reports are still made every 2 minutes and sent together). |
| S3 storage | About 0.9 KB per Mac per 2 minutes in use, kept `--raw-days` raw and `--keep-days` merged. | Lower `--keep-days`. |
| Lambda | The merge job every 5 minutes; the API per console page; sign-in. arm64. | Mostly fixed. |
| Athena | Data scanned per console query, capped at 10 GB a query. Grows with fleet size and the period viewed. | Shorter periods in the console. |
| CloudFront, API Gateway | Console page loads and API calls. Small for a handful of admins. | |
| DynamoDB, Secrets Manager, SES | Sign-in table (on demand, with point-in-time recovery), one secret, sign-in emails. | |
| CloudWatch Logs | Merge job logs kept 30 days; console API, sign-in and API Gateway access logs 90 days (they record who opened what). | |

The header of `metrics/setup-aws.sh` gives the authors' rough estimate for 2,000 Macs in
af-south-1. Use the [AWS Pricing Calculator](https://calculator.aws/) for your own figures, and
set an AWS Budget alert on the account.

---

## 12. Security and privacy

### Where data goes

- Reports go from each Mac straight to the S3 bucket in your account, over HTTPS. Nothing is
  sent to the vendor or any other party.
- The bucket blocks public access, refuses plain HTTP, and is encrypted (SSE-S3).
- A Mac's credentials last one hour and allow only `s3:PutObject` to
  `raw/*/<its own serial>.json.gz` and `netdiag/<its own serial>/*`. It cannot read, list or
  delete, and cannot write as another Mac.

### What a Mac sends (from [COLLECTOR.md](COLLECTOR.md))

One report per 2 minutes **while the Mac is in use**:

- Device: serial (or anonymous ID), model, chip, memory, disk size, macOS, app version, hours
  since restart.
- CPU, graphics, memory, swap, power, battery health, temperature.
- Network per minute: link type, VPN or zero-trust client, Wi-Fi signal and band, speeds,
  router and internet delay and loss, DNS time.
- Internet provider per network minute (app 1.0.26 and later): the provider's name, its AS
  number and the line's **public IP address**. To find them, the Mac asks `ip.zscaler.com` (or
  Cloudflare's `1.1.1.1`) for its public address and Team Cymru's DNS service for the provider.
  Those services see only the public address, as any web site would; no report data goes to
  them. Looked up when the network changes and every 30 minutes, only while metrics are sent.
- Storage: total, free, growth; after each 6-hourly scan, sizes of known folders and what could
  be cleaned.
- Apps: the top few by CPU, memory, graphics, page-ins and data moved (name, version, figures).
- Crash and out-of-memory counts by program and version.
- Process starts: how many, and the 5 programs starting the most (app 1.0.15 and later).
- Only when a person runs **Diagnose my network**: that check's summary, report and, for a Full
  check, packet headers (never contents), to `netdiag/`.

**Never sent:** web addresses, window titles, file names and paths, command lines, the Wi-Fi
network's name, the Mac's own (local) IP addresses, who is signed in. Programs in a person's home folder (their own
projects) are sent as "Program in home folder". Known gap: a person's own tool kept in a hidden
folder such as `~/.local/bin` keeps its name.

About 100 KB an hour per Mac in normal use; less on a hotspot or in Low Data Mode.

### Your controls

- Turn parts off with the `MetricsCollect*` keys (`MetricsCollectNetwork` false also stops the
  internet provider lookup and the public IP), or use `MetricsAnonymous` with your own
  `MetricsAnonymousSalt`. With anonymous IDs, the serial still appears in raw upload file names
  for `--raw-days` (use `--raw-days 1`); the merged data and console never hold it.
- Remove the settings profile to stop a Mac at once, or set `MetricsPaused`.
- A person sees every value in Settings, Fleet metrics, marked "Set by your organisation", and
  can open a window showing exactly what is sent.

### The console

- Invited people only; everyone invited sees everything. No passwords; passkeys, one-time
  invite links, or emailed codes.
- The session cookie is HttpOnly, Secure, SameSite=Strict, signed with a key in Secrets
  Manager. Sign-in changes must come from the console's own address.
- Strict Content-Security-Policy, no framing, HSTS. The API runs only fixed queries and is
  rate-limited.
- The people directory puts names next to device performance, and the ISP performance page
  shows each Mac's public IP address (often a person's home line). Check with your privacy, HR
  or works council contacts whether employees must be told, and who should be invited.

---

## 13. Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `!! not signed in to AWS` | Expired SSO session: `aws sso login --profile sentinel-admin`. |
| `!! first run: give --ca-cert FILE ... or --pilot-ca` | No stack yet; give the CA. |
| `... holds a private key` | You gave the CA's key file. Give the public certificate only. |
| Region errors such as `could not connect to the endpoint` | The region is not enabled (opt-in regions) or the service is not offered there. Run `aws-prereqs.sh`. |
| Stack fails: `system_sentinel already exists` | Another stack in this account and region has the Athena database. Use another region or account, or delete the old stack. |
| Stack in `ROLLBACK_COMPLETE` after the first deploy | See why: `aws cloudformation describe-stack-events --stack-name system-sentinel --query "StackEvents[?contains(ResourceStatus,'FAILED')].[LogicalResourceId,ResourceStatusReason]" --output table`. Fix it, delete the stack, delete the data bucket and DynamoDB table it left behind (step 14), deploy again. |
| `certificate not validated yet` | Add the ACM CNAME (DNS only, not proxied) and run the same command again. |
| Console address shows a CloudFront or TLS error | The CNAME to `dxxxx.cloudfront.net` is missing or proxied, or the update ran without `--domain`. |
| No 6-digit code arrives | DKIM not verified yet, or SES sandbox and the address is on another domain (step 4). Check the sign-in log: `aws logs tail /aws/lambda/<AuthFunction> --since 1h`. |
| "passkey is for another site" | The passkey was made on the other address (custom domain vs `cloudfront.net`) or before a domain change. Sign in with a code or invite link and add a passkey again. |
| "wrong origin" | The page was opened from an address the stack does not know. Use the console URL `setup-aws.sh` printed. |
| "This invite link has been used or has run out" | Links work once, within 7 days. An admin sends a new one from **People** (**Resend invite**), or with `--invite`. |
| "Only an admin can manage people" | The person is a member. An admin makes them one on **People**, or run `--admin-email` for them. |
| ISP performance page empty | The Macs run an app older than 1.0.26, or `MetricsCollectNetwork` is false, or the lookup cannot reach `ip.zscaler.com`, `1.1.1.1` or Team Cymru's DNS (a firewall or DNS filter). The rest of the console still works. |
| Console empty | No reports yet. Check `raw/` (step 9.5) and the merge log. Macs send only while in use. |
| Mac shows an error in Settings, Fleet metrics | Certificate missing, or its CN is not exactly the serial, or `MetricsCertificateIssuer` does not exactly match the issuing CA's CN, or the trust anchor holds a different CA. |
| Macs show by serial under "Unassigned" | No `directory/people.csv`, or its serials differ (case, spaces, Windows line endings). |
| A query fails with a scan limit error | The 10 GB per-query cap. Choose a shorter period. |
| Removed person can still use the console | An open session lasts up to 12 hours after `--remove`. |

Logs (30 days; sign-in 90 days):

```bash
P="--profile sentinel-admin --region af-south-1"
for f in $(aws lambda list-functions $P --query "Functions[?starts_with(FunctionName,'system-sentinel-')].FunctionName" --output text); do
    echo "== $f"; aws logs tail "/aws/lambda/$f" $P --since 1h | tail -20
done
```

---

## 14. Uninstall

Do it in this order. Record the names first: some resources are kept when the stack is deleted.

```bash
#!/bin/bash
# teardown-sentinel.sh: removes System Sentinel Fleet from this account and region.
# Deletes all fleet data. Read it before running it.
set -euo pipefail
P=(--profile sentinel-admin --region af-south-1); S=system-sentinel
o() { aws cloudformation describe-stacks "${P[@]}" --stack-name "$S" \
        --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }
BUCKET=$(o BucketName); SITE=$(o SiteBucketName); TABLE=$(o AuthTableName)
ACCOUNT=$(aws sts get-caller-identity "${P[@]}" --query Account --output text)
REGION=${P[3]}
echo "Will delete stack $S, buckets $BUCKET and $SITE, table $TABLE."
read -r -p "Type DELETE to go on: " a; [[ $a == DELETE ]]

aws s3 rm "s3://$SITE" --recursive "${P[@]}" --only-show-errors   # the stack cannot delete a bucket with files
aws cloudformation delete-stack --stack-name "$S" "${P[@]}"
aws cloudformation wait stack-delete-complete --stack-name "$S" "${P[@]}"

# Kept by design (DeletionPolicy: Retain): the data bucket and the sign-in table
aws s3 rb "s3://$BUCKET" --force "${P[@]}"
aws dynamodb delete-table --table-name "$TABLE" "${P[@]}" >/dev/null

# Outside the stack
aws s3 rb "s3://system-sentinel-deploy-$ACCOUNT-$REGION" --force "${P[@]}" || true
echo "Done. Left for you: the ACM certificate in us-east-1, DNS records, MDM profiles,"
echo "~/.system-sentinel-metrics-ca (pilot CA) and dist/metrics-setup/."
```

Before running it:

1. **Remove the settings profile from the Macs** in your MDM, so they stop sending. Reports
   already queued stay on each Mac up to `MetricsQueueDays`, then are deleted.
2. Remove the certificate profile if nothing else uses it.

After it:

- ACM certificate: `aws acm delete-certificate --region us-east-1 --certificate-arn ARN` (find
  the ARN with `aws acm list-certificates --region us-east-1`). It can be deleted once
  CloudFront no longer uses it.
- Delete the DNS records from step 4.
- Delete `~/.system-sentinel-metrics-ca` if you used a pilot CA, and `dist/metrics-setup/`,
  which may hold pilot Macs' private keys.
