#!/usr/bin/env bash
# Publishes a System Sentinel release to an organisation's own S3 bucket (or other HTTPS
# folder), for Macs whose UpdateURL points there instead of GitHub (docs/SELF-HOSTING.md).
#
#   # a release you built and signed yourself (scripts/release.sh), from dist/:
#   bash scripts/publish-s3.sh --bucket acme-software --prefix system-sentinel --region eu-west-1
#
#   # this project's GitHub release, checked first, then mirrored:
#   bash scripts/publish-s3.sh --bucket acme-software --prefix system-sentinel --from-github v1.0.1
#
# Options:
#   --bucket NAME        S3 bucket (required)
#   --prefix PATH        folder in the bucket, default "system-sentinel"
#   --region REGION      bucket region, default: aws configure's
#   --profile NAME       AWS CLI profile
#   --zip FILE           the release zip, default dist/System-Sentinel-VERSION.zip
#   --notes FILE         release notes (Markdown) shown in the app, default none
#   --from-github TAG    download TAG's zip, .pkg, .dmg and checksums from GitHub instead of dist/
#   --team TEAMID        refuse a zip not signed by this Apple Team ID's Developer ID
#   --public             upload with the public-read ACL (else the bucket policy decides)
#   --base-url URL       the HTTPS folder Macs read, when not the bucket's own address
#                        (CloudFront, or a VPC endpoint name)
#   --dry-run            build latest.json and check everything, upload nothing
#
# Uploads the zip (and the .pkg, .dmg (also as System-Sentinel.dmg) and SHA256SUMS beside it, when there), then latest.json
# last, so a Mac never sees a manifest whose zip is not there yet. Each file is downloaded
# again from --base-url and compared, because "upload: ..." proves a transfer, not what is served.
set -euo pipefail
cd "$(dirname "$0")/.."

BUCKET="" PREFIX="system-sentinel" REGION="" PROFILE="" ZIP="" NOTES="" TAG="" TEAM="" PUBLIC=0 BASE="" DRY=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --bucket) BUCKET="$2"; shift 2 ;;
        --prefix) PREFIX="${2%/}"; PREFIX="${PREFIX#/}"; shift 2 ;;
        --region) REGION="$2"; shift 2 ;;
        --profile) PROFILE="$2"; shift 2 ;;
        --zip) ZIP="$2"; shift 2 ;;
        --notes) NOTES="$2"; shift 2 ;;
        --from-github) TAG="$2"; shift 2 ;;
        --team) TEAM="$2"; shift 2 ;;
        --public) PUBLIC=1; shift ;;
        --base-url) BASE="${2%/}/"; shift 2 ;;
        --dry-run) DRY=1; shift ;;
        -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
        *) echo "unknown option $1 (see --help)" >&2; exit 2 ;;
    esac
done
[[ -n "$BUCKET" ]] || { echo "--bucket is required (see --help)" >&2; exit 2; }

AWS=(aws)
[[ -n "$PROFILE" ]] && AWS+=(--profile "$PROFILE")
[[ -n "$REGION" ]] && AWS+=(--region "$REGION")
if [[ -z "$REGION" ]]; then REGION="$("${AWS[@]}" configure get region 2>/dev/null || true)"; fi
if [[ -z "$BASE" ]]; then
    [[ -n "$REGION" ]] || { echo "no region: pass --region or --base-url" >&2; exit 2; }
    BASE="https://$BUCKET.s3.$REGION.amazonaws.com/${PREFIX:+$PREFIX/}"
fi
[[ "$BASE" == https://* ]] || { echo "--base-url must be https" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/sentinel-s3-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
EXTRA=()

if [[ -n "$TAG" ]]; then
    [[ "$TAG" =~ ^v[0-9]+(\.[0-9]+){1,3}$ ]] || { echo "--from-github wants a tag like v1.0.1" >&2; exit 2; }
    V="${TAG#v}"
    REL="https://github.com/andrewbakercloudscale/system-sentinel/releases/download/$TAG"
    echo "== downloading $TAG from GitHub"
    for f in "System-Sentinel-$V.zip" "SHA256SUMS-$V.txt"; do
        curl -fsSL --proto '=https' -o "$WORK/$f" "$REL/$f"
    done
    curl -fsSL --proto '=https' -o "$WORK/System-Sentinel-$V.pkg" "$REL/System-Sentinel-$V.pkg" && EXTRA+=("$WORK/System-Sentinel-$V.pkg") || true
    curl -fsSL --proto '=https' -o "$WORK/System-Sentinel-$V.dmg" "$REL/System-Sentinel-$V.dmg" && EXTRA+=("$WORK/System-Sentinel-$V.dmg") || true
    (cd "$WORK" && grep -E " System-Sentinel-$V\.(zip|pkg|dmg)$" "SHA256SUMS-$V.txt" | grep -F -f <(ls) | shasum -a 256 -c -) \
        || { echo "!! the download does not match the release's SHA256SUMS" >&2; exit 1; }
    ZIP="$WORK/System-Sentinel-$V.zip"
    EXTRA+=("$WORK/SHA256SUMS-$V.txt")
    if [[ -z "$NOTES" ]]; then
        curl -fsSL --proto '=https' "https://api.github.com/repos/andrewbakercloudscale/system-sentinel/releases/tags/$TAG" \
            | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("body",""))' > "$WORK/notes.md" || true
        NOTES="$WORK/notes.md"
    fi
else
    V=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
    : "${ZIP:=dist/System-Sentinel-$V.zip}"
    for f in "dist/System-Sentinel-$V.pkg" "dist/System-Sentinel-$V.dmg" "dist/SHA256SUMS-$V.txt"; do [[ -f "$f" ]] && EXTRA+=("$f"); done
fi
# The source too, for Macs that compile it themselves (install.sh --build-from-source).
SRC="$WORK/System-Sentinel-$V-source.tar.gz"
if [[ -n "$TAG" ]]; then
    curl -fsSL --proto '=https' -o "$SRC" "https://github.com/andrewbakercloudscale/system-sentinel/archive/refs/tags/$TAG.tar.gz"
else
    # The release's tag when there is one, else what is checked out.
    REV="v$V"; git rev-parse -q --verify "refs/tags/$REV" >/dev/null || REV=HEAD
    git archive --format=tar.gz --prefix="system-sentinel-$V/" -o "$SRC" "$REV"
fi
# The installer, so Macs can install from the bucket without reaching GitHub at all.
EXTRA+=("$SRC" "install.sh")

[[ -f "$ZIP" ]] || { echo "no zip at $ZIP: build one with scripts/release.sh, or use --from-github" >&2; exit 1; }

echo "== checking $ZIP"
ditto -x -k "$ZIP" "$WORK/app"
APP="$(ls -d "$WORK"/app/*.app | head -1)"
[[ -d "$APP" ]] || { echo "!! no app inside $ZIP" >&2; exit 1; }
AV="$(defaults read "$APP/Contents/Info" CFBundleShortVersionString)"
[[ "$AV" == "$V" ]] || { echo "!! the app in the zip is $AV, not $V" >&2; exit 1; }
codesign --verify --strict --deep "$APP" || { echo "!! the app's signature is not valid" >&2; exit 1; }
if [[ -n "$TAG" && -z "$TEAM" ]]; then
    # This project's release: its publisher's Developer ID team, or the self-signed certificate
    # used before 1.0.14, as install.sh checks.
    PUBTEAM="$(sed -n 's/^PUBLISHER_TEAM="\(.*\)"$/\1/p' install.sh)"
    codesign --verify --strict -R="identifier \"consulting.cloudscale.systemsentinel\" and (certificate leaf = H\"8d7fbbb7fa351e97aebea46f65d73e69c1adab89\" or (anchor apple generic and certificate leaf[subject.OU] = \"$PUBTEAM\"))" "$APP" \
        || { echo "!! not signed by System Sentinel's publisher" >&2; exit 1; }
fi
if [[ -n "$TEAM" ]]; then
    codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\"" "$APP" \
        || { echo "!! not signed by a Developer ID of team $TEAM" >&2; exit 1; }
fi
echo "   v$AV, signed by: $(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
echo "   installed copies accept it only if they carry the same signer; see docs/SELF-HOSTING.md"

SUM="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
NAME="System-Sentinel-$V.zip"
SRCSUM="$(shasum -a 256 "$SRC" | cut -d' ' -f1)"
/usr/bin/python3 - "$V" "$NAME" "$SUM" "${NOTES:-}" "$(basename "$SRC")" "$SRCSUM" > "$WORK/latest.json" <<'EOF'
import json, sys, datetime, pathlib
v, name, sha, notes, src, srcsha = sys.argv[1:7]
print(json.dumps({
    "version": v, "zip": name, "sha256": sha, "source": src, "sourceSha256": srcsha,
    "notes": pathlib.Path(notes).read_text() if notes else "",
    "published": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
}, indent=2))
EOF
echo "== latest.json"; sed -n '1,4p' "$WORK/latest.json"; echo "   ..."

if [[ $DRY == 1 ]]; then echo "== dry run: nothing uploaded. Macs would read ${BASE}latest.json"; exit 0; fi

ACL=()
[[ $PUBLIC == 1 ]] && ACL=(--acl public-read)
put() { # file key content-type
    "${AWS[@]}" s3 cp "$1" "s3://$BUCKET/${PREFIX:+$PREFIX/}$2" ${ACL[@]+"${ACL[@]}"} --content-type "$3" \
        --cache-control "no-cache" --only-show-errors
    # A new object can take a few seconds to be readable everywhere.
    local ok=0
    for _ in 1 2 3 4 5 6; do
        curl -fsS --proto '=https' -o "$WORK/check" "${BASE}$2?v=$(date +%s)" 2>/dev/null && { ok=1; break; }
        sleep 5
    done
    [[ $ok == 1 ]] || { echo "!! ${BASE}$2 cannot be downloaded: check the bucket policy (docs/SELF-HOSTING.md)" >&2; exit 1; }
    cmp -s "$1" "$WORK/check" || { echo "!! ${BASE}$2 does not serve the file just uploaded" >&2; exit 1; }
    echo "== ${BASE}$2"
}
put "$ZIP" "$NAME" application/zip
for f in ${EXTRA[@]+"${EXTRA[@]}"}; do
    case "$f" in
        *.pkg) put "$f" "$(basename "$f")" application/octet-stream ;;
        # Also as System-Sentinel.dmg: the app's Download the DMG button opens that name.
        *.dmg) put "$f" "$(basename "$f")" application/x-apple-diskimage
               put "$f" System-Sentinel.dmg application/x-apple-diskimage ;;
        *.tar.gz) put "$f" "$(basename "$f")" application/gzip ;;
        *.sh) put "$f" "$(basename "$f")" text/x-shellscript ;;
        *) put "$f" "$(basename "$f")" text/plain ;;
    esac
done
put "$WORK/latest.json" latest.json application/json
echo "== done. Set UpdateURL to $BASE in the MDM profile; check a Mac with:"
echo "   \"/Applications/System Sentinel.app/Contents/MacOS/SystemSentinel\" --check-update-url $BASE"
