# Fleet metrics: sign-in proof of concept

Status: works against AWS (af-south-1, 12 December 2026) with RSA and EC certificates from a
throwaway authority. A certificate from another authority with the same names is refused. Not
yet run with a certificate from an MDM. Not part of the app.

A Mac proves who it is with a certificate its MDM issued (name = the Mac's serial number),
gets AWS credentials for an hour from IAM Roles Anywhere, and can then write its own file in
the metrics bucket. It cannot read, list, delete, or write as another Mac.

| File | What it is |
|---|---|
| `Sources/SentinelCore/AWSDeviceAuth.swift` | Finds the certificate, signs in, signs the upload |
| `Sources/MetricsProbe` | Command that tries the whole path, and that the rest is refused |
| `metrics/template.yaml` | CloudFormation: bucket, trust anchor, role, profile |
| `metrics/make-test-ca.sh` | Throwaway certificate authority, in its own keychain |
| `metrics/mock-aws.py` | The local stand-in |
| `metrics/COLLECTOR.md` | What each 10 minute report holds, and what is never sent |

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
- The certificate authority must make sure a Mac can only get a certificate in its own name.
