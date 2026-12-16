# Fleet metrics: sign-in proof of concept

Installing it in your own AWS account, step by step: [INSTALL-AWS.md](INSTALL-AWS.md).

![System Sentinel Fleet architecture](docs/architecture.svg)

![A report's journey, and three ways to set it up](docs/data-flow.svg)

Status: works against AWS (af-south-1, 12 December 2026) with RSA and EC certificates from a
throwaway authority. A certificate from another authority with the same names is refused. Not
yet run with a certificate from an MDM. Not part of the app.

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
| `metrics/template.yaml` | CloudFormation: bucket, trust anchor, role, profile |
| `metrics/make-test-ca.sh` | Throwaway certificate authority, in its own keychain |
| `metrics/mock-aws.py` | The local stand-in |
| `metrics/COLLECTOR.md` | What each 2 minute report holds, network use, and what is never sent. What is collected, anonymous IDs, upload interval and retention are set by MDM: docs/ENTERPRISE.md, "Data collection controls" |
| `metrics/fake-fleet.py` | Made-up reports from 50 Macs (IDs ZZTEST*) to see the console; `--delete` removes them |
| `metrics/terraform/` | The same stack with Terraform: zips the functions, deploys `template.yaml` as a stack, uploads the console (`terraform apply -var region=R -var ca_cert_file=CA.pem`). Tested 15 December 2026: apply, a second plan with no changes, destroy |
| `metrics/setup-aws.sh` | The whole thing in a company's own AWS account: bucket, sign-in, merge job, Athena, console with passkeys (see CONSOLE.md) |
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

Creates resources in the account, so check the profile first.

    aws cloudformation deploy --profile PROFILE --region REGION --stack-name system-sentinel-metrics-test \
        --template-file metrics/template.yaml --capabilities CAPABILITY_IAM \
        --parameter-overrides "CACertificate=$(cat "$D/ca.pem")"

Then run MetricsProbe without `--local`, with the stack's four outputs. Deleting the stack
keeps the bucket; empty and delete it by hand.

## Known limits

- Any program on the Mac can use a certificate shared with all apps. It can only write false
  figures for that Mac.
- IAM cannot limit the size of an upload. The merge job must skip files that are too large.
  A Mac can also put any number of files of any size under its own `netdiag/<SERIAL>/`; the
  lifecycle rule removes them after `NetDiagDays`, and the console reads only the three names it knows.
- The certificate authority must make sure a Mac can only get a certificate in its own name.

## Setup files

    bash metrics/make-setup.sh --stack STACK --aws-profile P --region R --pilot SERIAL...
    bash metrics/make-setup.sh --stack STACK --aws-profile P --region R --mdm intune --issuer "Issuing CA name"

Reads the stack's outputs (changes nothing in AWS) and writes `dist/metrics-setup/`: the settings
profile, `SETUP.md` with the steps, and for the pilot one profile per Mac holding its certificate
(name = serial, 90 days) from a pilot authority kept in `~/.system-sentinel-metrics-ca`. The
pilot authority must be put in the trust anchor first; SETUP.md has the command.
