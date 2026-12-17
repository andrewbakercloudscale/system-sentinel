# Self-hosting: your own updates, builds and signature

For organisations whose security team will not let Macs take software straight from this
GitHub repository. From version 1.0.1 an organisation can:

1. **Serve updates from its own S3 bucket** (or any HTTPS folder), set by MDM.
2. **Choose how the app is built:** install the prebuilt release, build it in its own
   pipeline, or compile it on each Mac from the source.
3. **Sign it with its own certificate:** its own Apple Developer ID, or any code signing
   identity it trusts.

The three can be combined. A common setup: IT reviews the source of each release, builds and
signs it with the company's Developer ID, publishes it to the company bucket, and every Mac
updates from there and accepts only that signature.

## 1. Updates from your own bucket

### How it works

Set `UpdateURL` in the MDM profile to an HTTPS folder. The app then never contacts GitHub for
updates. Each check (30 seconds after launch, then every 6 hours) reads `latest.json` from that
folder:

```json
{
  "version": "1.0.1",
  "zip": "System-Sentinel-1.0.1.zip",
  "sha256": "8c3df735860ab5609bdba9a9455c22c05a4c3b590121e12ea2cb9c99b47a2bd6",
  "source": "System-Sentinel-1.0.1-source.tar.gz",
  "sourceSha256": "…",
  "notes": "## What's new\n- …",
  "published": "2026-11-30T09:00:00Z"
}
```

Before anything is installed:

- the zip must be in the same folder (same host, HTTPS only, no redirects for the manifest);
- the download must match `sha256`;
- the app inside must be signed by **the same signer as the running copy** (its designated
  requirement), with the same bundle id and the version the manifest names;
- it is checked against that requirement again just before the swap, and never installs an
  older version than the one running.

So someone who can write to the bucket still cannot get another program installed. They could
only re-publish a build your own signer already signed.

### Publish a release to the bucket

`scripts/publish-s3.sh` does it in one command. It needs the AWS CLI with write access to the
bucket.

```bash
# Mirror this project's GitHub release: downloads it, checks it against the release's
# SHA256SUMS and its signature, then uploads it
bash scripts/publish-s3.sh --bucket acme-software --prefix system-sentinel \
    --region eu-west-1 --from-github v1.0.1

# Or publish a build you made and signed yourself (section 2), from dist/
TEAM_ID=ABCDE12345 NOTARY_PROFILE=acme bash scripts/release.sh
bash scripts/publish-s3.sh --bucket acme-software --prefix system-sentinel \
    --region eu-west-1 --team ABCDE12345 --notes NOTES.md
```

It uploads:

- the zip, and beside it the .pkg, the .dmg and `SHA256SUMS` when they are in `dist/`
  (`--from-github` mirrors the same files from the release). The .dmg goes up twice: as
  `System-Sentinel-VERSION.dmg` and as `System-Sentinel.dmg`, the fixed name the app opens;
- the source archive (`System-Sentinel-VERSION-source.tar.gz`);
- `install.sh`;
- `latest.json`, last of all, so a Mac never sees a manifest whose zip is not there yet.

Each file is uploaded with `Cache-Control: no-cache`, then downloaded again and compared with
what was uploaded. `--team TEAMID` refuses a zip not signed by that team's Developer ID.
`--dry-run` checks everything and uploads nothing. `--help` lists every option.

### Bucket access

The Macs read the folder with plain HTTPS and send no credentials, so the objects must be
readable without them. Pick one:

- **Readable from your network only (recommended).** Allow `s3:GetObject` on the prefix only
  from your VPN or office egress addresses (`aws:SourceIp`) or your VPC endpoint
  (`aws:SourceVpce`). Macs off the VPN then simply find no update until they reconnect.
- **CloudFront** in front of a private bucket, with origin access control. Pass the
  distribution's address with `--base-url https://dxxxx.cloudfront.net/system-sentinel/`.
- **Public read** (`--public`). The files are public anyway on GitHub, and nothing in them is
  secret; the signature check is what protects the Macs.

Example bucket policy for the first option:

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Sid": "SystemSentinelFromCorporateNetwork",
    "Effect": "Allow",
    "Principal": "*",
    "Action": "s3:GetObject",
    "Resource": "arn:aws:s3:::acme-software/system-sentinel/*",
    "Condition": { "IpAddress": { "aws:SourceIp": ["203.0.113.0/24"] } }
  }]
}
```

### Point the Macs at it

Add `UpdateURL` to the settings profile (`docs/SystemSentinel-Managed.mobileconfig`):

```xml
<key>UpdateURL</key><string>https://acme-software.s3.eu-west-1.amazonaws.com/system-sentinel/</string>
<key>DisableSelfUpdate</key><false/>
```

`DisableSelfUpdate` must be `false` for the app to update itself. Keep it `true` if MDM
deploys each version instead; `UpdateURL` is then not used. With `UpdateURL` set:

- Settings, Updates says the updates come from your server;
- "Share with a friend" is turned off, because its message points at GitHub;
- the list of commits on GitHub since this version is not fetched;
- when an update cannot install itself, the **Download the DMG** button downloads
  `System-Sentinel.dmg` from your folder (`UpdateURL` + `System-Sentinel.dmg`) instead of
  GitHub's latest DMG (app 1.0.28 or later; earlier versions open the folder address, which a
  plain S3 bucket answers with an error page). `publish-s3.sh` uploads it; a folder published
  before 1.0.28 lacks it until you publish again.

A value that is not an `https://` address counts as not set: no update is checked, and
Settings, Updates says the URL is not an https address.

Only a value forced by a profile counts: `defaults write` cannot redirect updates.

### Check the bucket before rollout

Run this on any Mac with the app installed. It checks the folder exactly as an installed copy
would: it reads the manifest, downloads the zip, checks its SHA-256 and checks its signature
against that copy's signer.

```bash
"/Applications/System Sentinel.app/Contents/MacOS/SystemSentinel" \
    --check-update-url https://acme-software.s3.eu-west-1.amazonaws.com/system-sentinel/
```

```
ok    manifest: version 1.0.1, zip System-Sentinel-1.0.1.zip, sha256 8c3df735860a…
ok    downloaded, SHA-256 matches
ok    signed by the same signer as this copy: installed copies would accept it
==    newer than this copy (1.0.0): it would be offered as an update
```

It exits 0 when every check passes, so it can run in a pipeline after `publish-s3.sh`.

### First install from the bucket

`install.sh` installs from the bucket too, with no GitHub involved:

```bash
curl -fsSL https://acme-software.s3.eu-west-1.amazonaws.com/system-sentinel/install.sh \
  | bash -s -- --url https://acme-software.s3.eu-west-1.amazonaws.com/system-sentinel/ --team ABCDE12345
```

In an MDM script, set `SENTINEL_UPDATE_URL`, `SENTINEL_TEAM` (or `SENTINEL_REQUIREMENT`) and
`SYSTEM_SENTINEL_NO_OPEN=1` instead of passing options. Or deploy the .pkg from the bucket
through MDM, as in `docs/ROLLOUT.md`.

## 2. Prebuilt or compiled: three ways to build

| | Prebuilt release | Built in your pipeline | Compiled on each Mac |
|---|---|---|---|
| Who compiles | This project | Your build Mac or CI | Every Mac |
| Signed by | This project's Developer ID (Team ID `6FFVAKTKNB`, from 1.0.14) | Your certificate | Ad-hoc, or your certificate on each Mac |
| Updates | GitHub or your bucket | Your bucket | Run the installer again |
| Needs on each Mac | Nothing | Nothing | Xcode Command Line Tools, about 2 GB free, a few minutes |
| Best for | Most organisations | Security teams that review source and sign their own builds | Organisations that run no binary built elsewhere |

### Built in your pipeline

On a build Mac with Xcode or its Command Line Tools:

```bash
git clone https://github.com/andrewbakercloudscale/system-sentinel.git
cd system-sentinel && git checkout v1.0.1      # the release you reviewed
TEAM_ID=ABCDE12345 NOTARY_PROFILE=acme bash scripts/release.sh
```

`release.sh` runs the tests and builds a universal app (Apple chips and Intel), signed and
notarised. It writes the zip, the .dmg and the .pkg to `dist/`. Then publish those files with
`publish-s3.sh`, as in section 1, or upload the .pkg to MDM.

### Compiled on each Mac

```bash
curl -fsSL https://acme-software.s3.eu-west-1.amazonaws.com/system-sentinel/install.sh \
  | bash -s -- --url https://acme-software.s3.eu-west-1.amazonaws.com/system-sentinel/ --build-from-source
```

The installer downloads the source archive named in `latest.json`, checks its SHA-256 and
compiles it on the Mac (`scripts/build-on-device.sh`). Without `--url` it takes the release's
source from GitHub (`--ref v1.0.1` picks one).

- The Mac needs the Xcode Command Line Tools (`xcode-select --install`). The first build takes
  a few minutes.
- The copy is signed ad-hoc unless `SIGN_IDENTITY` or `TEAM_ID` names a certificate in that
  Mac's keychain. An ad-hoc copy runs only on that Mac.
- macOS asks for the app's privacy permissions (Automation, Full Disk Access) again after each
  ad-hoc rebuild, and a privacy profile cannot name an ad-hoc signature. Use a certificate if
  that matters.
- An ad-hoc copy cannot verify a publisher, so it refuses every prebuilt update. Set
  `DisableSelfUpdate` to `true` and run the installer again to update.

## 3. Your own signature

Any code signing identity in the build Mac's keychain works:

```bash
# Your Apple Developer ID: signs, timestamps and notarises the app, .dmg and .pkg
TEAM_ID=ABCDE12345 NOTARY_PROFILE=acme bash scripts/release.sh

# Any identity by name or SHA-1: an internal CA's certificate, for example.
# Not notarised: deploy through MDM, and trust the CA on the Macs.
SIGN_IDENTITY="Acme Internal Code Signing" bash scripts/release.sh

# The .pkg: INSTALLER_IDENTITY, or TEAM_ID's "Developer ID Installer" certificate
INSTALLER_IDENTITY="Developer ID Installer: Acme Ltd (ABCDE12345)" TEAM_ID=ABCDE12345 bash scripts/release.sh
```

`NOTARY_PROFILE` is made once with
`xcrun notarytool store-credentials acme --apple-id … --team-id ABCDE12345`.
`bash scripts/check-signing.sh ABCDE12345` lists what is in place and changes nothing.

Each copy accepts updates only from the signer that signed it. So:

- copies you signed take only your builds, never this project's, and the reverse;
- moving a fleet from one signer to another (this project's builds to yours, for example) is
  a fresh install through MDM, not an update. The .pkg replaces the old copy whatever its signer;
- after a signer change, make a new privacy profile from the new build
  (`bash scripts/make-pppc.sh "/path/to/System Sentinel.app"`). It names the signature.

`install.sh` checks the signer too. Pass `--team TEAMID` (your Developer ID) or
`--requirement '<code requirement>'` (any other certificate) so it accepts your builds. Get the
requirement from a signed copy with `codesign -d -r- "System Sentinel.app"`.

## Summary of settings and options

| Where | Name | What it does |
|---|---|---|
| MDM profile | `UpdateURL` | Updates from this HTTPS folder instead of GitHub |
| MDM profile | `DisableSelfUpdate` | `false` lets the app update itself from `UpdateURL` |
| `release.sh` | `TEAM_ID`, `SIGN_IDENTITY`, `INSTALLER_IDENTITY`, `NOTARY_PROFILE` | Your signer |
| `publish-s3.sh` | `--bucket`, `--prefix`, `--region`, `--profile`, `--zip`, `--notes`, `--from-github`, `--team`, `--public`, `--base-url`, `--dry-run` | Publish to your bucket |
| `install.sh` | `--url`, `--build-from-source`, `--ref`, `--team`, `--requirement` (or `SENTINEL_*` variables) | Install from your bucket, compile on the Mac, accept your signer |
| The app | `--check-update-url URL` | Test a bucket the way installed copies use it |
