# System Sentinel Fleet: metrics backend and console

Every Mac running System Sentinel sends a small performance report every 2 minutes while in use.
They land in **your own AWS account**, and a web console shows IT how the whole fleet is doing,
who is struggling and why.

- Install, step by step: [INSTALL-AWS.md](INSTALL-AWS.md).
- The console's pages: [CONSOLE.md](CONSOLE.md).
- What a Mac sends, and what it never sends: [COLLECTOR.md](COLLECTOR.md).
- Ask the fleet from an AI assistant: [mcp/README.md](mcp/README.md).

## Highlight: ISP performance

**Which home and office internet providers actually serve our people well, and which should we
steer people away from?**

Every Mac (app 1.0.26 or later, fleet network reporting on) names the internet provider of the
line it is on, with each minute of network readings. The console's **ISP performance** page
puts the providers side by side, over time:

- Latency to the internet: median, and the worst 5%.
- Packet loss.
- Dropouts: tests where the line was down, per 100 tests.
- DNS failures per 100 lookups.
- Busiest download and upload: the 95th percentile of the data the Macs actually moved. Not a
  speed test: what people really got in their busiest minutes.
- How many Macs and people use each provider, and each Mac's provider, AS number and public IP
  address.

It is gathered automatically: no extra agent, no speed tests to run, nothing for people to do.
Behind Zscaler it still finds the real line (the address Zscaler sees the Mac coming from, not
Zscaler's own).

What it is good for:

- **Negotiate with office ISPs with evidence**: weeks of latency, loss and dropouts, not
  anecdotes.
- **Advise work-from-home staff**: which providers serve your people well, and which do not.
- **Spot a provider outage across many homes at once**: dropouts rising for one provider on
  the same hour, on Macs in different places.
- **Prove it is the ISP, not the Mac**: the same provider bad for everyone on it, while other
  providers are fine.

Details: [CONSOLE.md](CONSOLE.md#isp-performance). Privacy: the public IP address is sent and
shown to console users; see [COLLECTOR.md](COLLECTOR.md#internet-provider).

## Highlight: ask your fleet from an AI assistant

"Is anything on fire right now?", "What is wrong with Thandi's Mac?", "Which ISP gives our home
workers the worst latency this week?" The fleet MCP server lets Claude, Cursor or any MCP client
answer such questions from the console's own figures. Read-only, no new web address, signs in
with your AWS identity. Set-up and tools: [mcp/README.md](mcp/README.md).

![System Sentinel Fleet architecture](docs/architecture.svg)

![A report's journey, and three ways to set it up](docs/data-flow.svg)

## How a Mac signs in

Status: the sign-in works against AWS (af-south-1, 12 December 2026) with RSA and EC
certificates from a throwaway authority, and with the pilot authority (`--pilot-ca`). A
certificate from another authority with the same names is refused. Not yet run with a
certificate issued by an MDM.

A Mac proves who it is with a certificate its MDM issued (name = the Mac's serial number),
gets AWS credentials for an hour from IAM Roles Anywhere, and can then write its own file in
the metrics bucket. It cannot read, list, delete, or write as another Mac.

The same sign-in uploads the network checks people run ("Diagnose my network") to
`netdiag/<SERIAL>/<STAMP>/` (summary.json last, report.txt, and capture.pcapng for a Full check),
kept 90 days (`NetDiagDays`, `--netdiag-days`). The merge job never reads them; the console's
Network checks page and the fleet MCP's `network_diagnostics` tool do (CONSOLE.md).

| File | What it is |
|---|---|
| `Sources/SentinelCore/AWSDeviceAuth.swift` | Finds the certificate, signs in, signs the upload |
| `Sources/MetricsProbe` | Command that tries the whole path, and that the rest is refused |
| `metrics/template.yaml` | CloudFormation: the whole stack (bucket, Mac sign-in, merge job, Athena, console API, console sign-in, CloudFront). Deploy it with `setup-aws.sh`, which packages the functions first |
| `metrics/make-test-ca.sh` | Throwaway certificate authority, in its own keychain |
| `metrics/mock-aws.py` | The local stand-in |
| `metrics/COLLECTOR.md` | What each 2 minute report holds, network use, and what is never sent. What is collected, anonymous IDs, upload interval and retention are set by MDM: docs/ENTERPRISE.md, "Data collection controls" |
| `metrics/fake-fleet.py` | Made-up reports from 50 Macs (IDs ZZTEST*), with network checks and internet providers, to see the console; `--delete` removes them |
| `metrics/terraform/` | The same stack with Terraform: zips the functions, deploys `template.yaml` as a stack, uploads the console (`terraform apply -var region=R -var ca_cert_file=CA.pem`). Tested 15 December 2026: apply, a second plan with no changes, destroy. Afterwards run `setup-aws.sh --site-only` once: it copies the sign-in secret to CloudFront (without it, big console answers under `/r/` are refused), prints the mail DNS records and invites people. Terraform does not request the console's ACM certificate; pass `certificate_arn` yourself |
| `metrics/setup-aws.sh` | The whole thing in a company's own AWS account: bucket, sign-in, merge job, Athena, console with passkeys and emailed codes (see INSTALL-AWS.md) |
| `metrics/scripts/aws-prereqs.sh` | Read-only check before the first deploy: tools, sign-in, region, SES, ACM, the CA file, permissions |
| `metrics/mcp/` | The fleet MCP server, for AI assistants (read-only) |
| `metrics/docs/SCALE-TEST-20K.md` | The 20,000-Mac scale test: uploads, merge, every console page timed, and the daily rollups it needed |
| `metrics/lambda/`, `metrics/console/` | The merge job, the console's API and the console |
| `metrics/make-setup.sh` | Setup files: the settings profile, per-Mac certificate profiles for the pilot, or MDM steps (Jamf, Intune, Kandji/Iru, Mosyle, Workspace ONE) |

## Run it locally

    D=$(mktemp -d)
    K=$(bash metrics/make-test-ca.sh "$D" TESTMAC01)
    python3 metrics/mock-aws.py 8791 "$D/ca.pem" &
    swift run MetricsProbe --region eu-west-1 --bucket test --issuer "System Sentinel Test CA" \
        --device TESTMAC01 --keychain "$K" --trust-anchor x --profile x --role x --local 8791

## Run it against AWS

Creates resources in the account, so check the profile first. A test stack trusting the
throwaway authority from above:

    bash metrics/setup-aws.sh --aws-profile PROFILE --region REGION --stack system-sentinel-metrics-test \
        --ca-cert "$D/ca.pem"

Then run MetricsProbe without `--local`, with the stack's four outputs (`BucketName`,
`TrustAnchorArn`, `ProfileArn`, `RoleArn`). Deleting the stack keeps the data bucket and the
sign-in table; delete them by hand (INSTALL-AWS.md, section 14). Only one stack per account and
region: the Athena database name is fixed.

## Known limits

- Any program on the Mac can use a certificate shared with all apps. It can only write false
  figures for that Mac.
- IAM cannot limit the size of an upload. The merge job must skip files that are too large.
  A Mac can also put any number of files of any size under its own `netdiag/<SERIAL>/`; the
  lifecycle rule removes them after `NetDiagDays`, and the console reads only the three names it knows.
- The certificate authority must make sure a Mac can only get a certificate in its own name.

## Setup files

    bash metrics/make-setup.sh --stack STACK --aws-profile PROFILE --region REGION --pilot SERIAL...
    bash metrics/make-setup.sh --stack STACK --aws-profile PROFILE --region REGION --mdm intune --issuer "Issuing CA name"

Reads the stack's outputs (changes nothing in AWS) and writes `dist/metrics-setup/`: the settings
profile, `SETUP.md` with the steps, and for the pilot one profile per Mac holding its certificate
(name = serial, 90 days) from a pilot authority kept in `~/.system-sentinel-metrics-ca`. The
stack must trust that authority: deploy it with `setup-aws.sh --pilot-ca`.

Other options: `--mdm jamf|intune|kandji|mosyle|workspaceone|other`, `--org NAME` (shown in the
profile), `--days N` (pilot certificate life), `--ca DIR`, `--out DIR`, and `--bucket`
`--trust-anchor` `--profile-arn` `--role` instead of `--stack`.
