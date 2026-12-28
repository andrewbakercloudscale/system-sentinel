#!/bin/bash
# System Sentinel installer. Do not copy this file into Terminal; it only works run like this,
# as one line pasted into Terminal:
#
#   curl -fsSL https://raw.githubusercontent.com/andrewbakercloudscale/system-sentinel/main/install.sh | bash
#
# Installs (or updates to) the latest System Sentinel release. An existing copy is updated
# where it is; a first install goes in /Applications, or in ~/Applications on an account
# that cannot write to /Applications.
# Needs nothing beyond macOS itself: curl, ditto, xattr, plutil and file are built in.
#
# Options (after "bash -s --" when piped, or as SENTINEL_* variables for an MDM script):
#   --url URL              the organisation's own update folder (an S3 bucket) instead of
#                          GitHub: reads latest.json there and checks the zip's SHA-256.
#                          SENTINEL_UPDATE_URL
#   --build-from-source    compile on this Mac instead of installing a prebuilt app. Needs
#                          the Xcode Command Line Tools. SENTINEL_BUILD_FROM_SOURCE=1
#   --ref TAG              with --build-from-source: the release to build (default: latest).
#                          SENTINEL_REF
#   --team TEAMID          accept only apps signed by this Apple Team ID's Developer ID
#                          (an organisation's own build). SENTINEL_TEAM
#   --requirement REQ      accept only apps meeting this code signing requirement (an
#                          organisation's own certificate). SENTINEL_REQUIREMENT
#
#   curl -fsSL https://acme-sw.s3.eu-west-1.amazonaws.com/system-sentinel/install.sh \
#     | bash -s -- --url https://acme-sw.s3.eu-west-1.amazonaws.com/system-sentinel/ --team ABCDE12345
set -euo pipefail
REPO="andrewbakercloudscale/system-sentinel"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

stop() { echo; echo "Stopped: $1"; echo; exit 1; }

URL_BASE="${SENTINEL_UPDATE_URL:-}"
FROM_SOURCE="${SENTINEL_BUILD_FROM_SOURCE:-}"
REF="${SENTINEL_REF:-}"
TEAM="${SENTINEL_TEAM:-}"
REQUIREMENT="${SENTINEL_REQUIREMENT:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --url) URL_BASE="$2"; shift 2 ;;
    --build-from-source) FROM_SOURCE=1; shift ;;
    --ref) REF="$2"; shift 2 ;;
    --team) TEAM="$2"; shift 2 ;;
    --requirement) REQUIREMENT="$2"; shift 2 ;;
    *) stop "unknown option $1" ;;
  esac
done
if [ -n "$URL_BASE" ]; then
  case "$URL_BASE" in https://*) ;; *) stop "--url must be an https address" ;; esac
  URL_BASE="${URL_BASE%/}/"
fi
if [ -n "$REF" ] && ! printf '%s' "$REF" | grep -Eq '^v[0-9]+(\.[0-9]+){1,3}$'; then stop "--ref wants a tag like v1.0.1"; fi
if [ -n "$TEAM" ] && ! printf '%s' "$TEAM" | grep -Eq '^[A-Z0-9]{10}$'; then stop "--team wants a 10-character Apple Team ID"; fi
CURL=(curl -fsSL --proto '=https' --proto-redir '=https')

echo "== Checking this Mac"
OS="$(sw_vers -productVersion)"
if [ "${OS%%.*}" -lt 14 ]; then
  stop "This Mac runs macOS $OS. System Sentinel needs macOS 14 (Sonoma) or later.
   Update it in System Settings, General, Software Update, then run this again."
fi
# An update replaces the copy already on this Mac where it is, so there is never a second one:
# the copy that is running first, then one in /Applications, then one in ~/Applications.
existing() {
  local pid exe
  for pid in $(pgrep -x SystemSentinel 2>/dev/null); do
    exe="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
    case "$exe" in */Contents/MacOS/SystemSentinel)
      exe="${exe%/Contents/MacOS/SystemSentinel}"
      # Not a copy running from a build folder or a mounted disc image.
      case "$exe" in /Applications/*.app|"$HOME"/Applications/*.app) echo "$exe"; return ;; esac ;;
    esac
  done
  for exe in "/Applications/System Sentinel.app" "$HOME/Applications/System Sentinel.app"; do
    [ -d "$exe" ] && { echo "$exe"; return; }
  done
  return 0
}
FOUND="$(existing)"
if [ -n "${SYSTEM_SENTINEL_APP:-}" ]; then
  APP="$SYSTEM_SENTINEL_APP"
elif [ -n "$FOUND" ] && [ -w "$(dirname "$FOUND")" ]; then
  APP="$FOUND"
elif [ -w /Applications ]; then
  APP="/Applications/System Sentinel.app"
else
  # A standard (not administrator) account cannot write to /Applications.
  mkdir -p "$HOME/Applications"
  APP="$HOME/Applications/System Sentinel.app"
fi
if [ "$APP" = "$FOUND" ]; then
  echo "   macOS $OS, $(uname -m), updating the copy in $APP"
else
  echo "   macOS $OS, $(uname -m), installing to $APP"
  if [ -n "$FOUND" ]; then echo "   (cannot write where the existing copy is, $FOUND; that one is left alone)"; fi
fi

# The organisation's manifest, when there is one: version, zip, sha256, and the source.
json() { plutil -extract "$1" raw -o - "$TMP/latest.json" 2>/dev/null || true; }
if [ -n "$URL_BASE" ]; then
  echo "== Reading ${URL_BASE}latest.json"
  "${CURL[@]}" -o "$TMP/latest.json" "${URL_BASE}latest.json" || stop "Could not read ${URL_BASE}latest.json."
fi

if [ -n "$FROM_SOURCE" ]; then
  # Compiled here: nothing built elsewhere runs. The source comes from the organisation's
  # folder (its manifest's "source" and "sourceSha256") or from GitHub's archive of the tag.
  echo "== Downloading the source"
  if [ -n "$URL_BASE" ]; then
    SRC="$(json source)"; SUM="$(json sourceSha256)"
    [ -n "$SRC" ] && [ -n "$SUM" ] || stop "${URL_BASE}latest.json names no source archive (publish it with scripts/publish-s3.sh)."
    case "$SRC" in */*) stop "the manifest's source must be a file name in the same folder" ;; esac
    "${CURL[@]}" -o "$TMP/source.tar.gz" "${URL_BASE}$SRC"
    [ "$(shasum -a 256 "$TMP/source.tar.gz" | cut -d' ' -f1)" = "$SUM" ] || stop "The source does not match its SHA-256. Nothing was installed."
  else
    if [ -z "$REF" ]; then
      REF="$("${CURL[@]}" "https://api.github.com/repos/$REPO/releases/latest" | grep -o '"tag_name": *"[^"]*"' | head -1 | cut -d'"' -f4 || true)"
      [ -n "$REF" ] || stop "Could not reach GitHub. Check the internet connection and run this again."
    fi
    "${CURL[@]}" -o "$TMP/source.tar.gz" "https://github.com/$REPO/archive/refs/tags/$REF.tar.gz"
  fi
  mkdir -p "$TMP/src"
  tar -xzf "$TMP/source.tar.gz" -C "$TMP/src" --strip-components 1
  [ -f "$TMP/src/scripts/build-on-device.sh" ] || stop "The source has no scripts/build-on-device.sh (releases before 1.0.1 cannot be built this way)."
  SYSTEM_SENTINEL_APP="$APP" bash "$TMP/src/scripts/build-on-device.sh"
  exit 0
fi

echo "== Downloading the latest release"
if [ -n "$URL_BASE" ]; then
  ZIPNAME="$(json zip)"; SUM="$(json sha256)"
  [ -n "$ZIPNAME" ] && [ -n "$SUM" ] || stop "${URL_BASE}latest.json names no zip and SHA-256."
  case "$ZIPNAME" in */*) stop "the manifest's zip must be a file name in the same folder" ;; esac
  "${CURL[@]}" --progress-bar -o "$TMP/System-Sentinel.zip" "${URL_BASE}$ZIPNAME"
  [ "$(shasum -a 256 "$TMP/System-Sentinel.zip" | cut -d' ' -f1)" = "$SUM" ] || stop "The download does not match its SHA-256. Nothing was installed."
elif command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  gh release download --repo "$REPO" --pattern '*Sentinel-*.zip' --dir "$TMP"
else
  URL="$("${CURL[@]}" "https://api.github.com/repos/$REPO/releases/latest" \
    | grep -o '"browser_download_url": *"[^"]*\.zip"' | head -1 | cut -d'"' -f4 || true)"
  if [ -z "$URL" ]; then
    stop "Could not reach GitHub. Check the internet connection and run this again."
  fi
  curl -fL --proto '=https' --proto-redir '=https' --progress-bar -o "$TMP/System-Sentinel.zip" "$URL"
fi
ZIP="$(ls "$TMP"/*.zip | head -1)"
ditto -x -k "$ZIP" "$TMP/unzipped"
NEW="$(ls -d "$TMP"/unzipped/*.app | head -1)"

# Only an app from the expected signer, the same check the in-app updater makes: whoever could
# change the release on GitHub or the bucket still cannot get another program installed.
# PUBLISHER_TEAM is the same value as SENTINEL_PUBLISHER_TEAM in scripts/sign-id.sh: Developer ID
# builds from that team (1.0.14 on) are accepted as well as the older self-signed ones.
PUBLISHER_TEAM="6FFVAKTKNB"
ID='identifier "consulting.cloudscale.systemsentinel"'
PUBLISHER="$ID and certificate leaf = H\"8d7fbbb7fa351e97aebea46f65d73e69c1adab89\""
if [ -n "$PUBLISHER_TEAM" ]; then
  PUBLISHER="($PUBLISHER) or ($ID and anchor apple generic and certificate leaf[subject.OU] = \"$PUBLISHER_TEAM\")"
fi
# An organisation's own build: only its signer.
if [ -n "$REQUIREMENT" ]; then PUBLISHER="$REQUIREMENT"
elif [ -n "$TEAM" ]; then PUBLISHER="$ID and anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\""; fi
if ! codesign --verify --strict --deep -R="$PUBLISHER" "$NEW" 2>/dev/null; then
  stop "The download is not signed by the expected publisher. Nothing was installed."
fi

# Releases before 0.8.35 were built for Apple chips (M1 and later) only.
ARCH="$(uname -m)"
if ! file "$NEW/Contents/MacOS/SystemSentinel" | grep -q "$ARCH"; then
  stop "This release does not run on this Mac's chip ($ARCH). Nothing was installed."
fi

echo "== Installing"
pkill -x SystemSentinel 2>/dev/null || true
pkill -x CPUSentinel 2>/dev/null || true        # its name before 0.7.0
rm -rf "/Applications/CPU Sentinel.app" 2>/dev/null || true
rm -rf "$APP"
ditto "$NEW" "$APP"
# The signer was checked above: clear only the download quarantine flag, so it opens without asking.
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true

if [ -z "${SYSTEM_SENTINEL_NO_OPEN:-}" ]; then
  echo "== Launching"
  open "$APP"
fi
echo "Done: $(defaults read "$APP/Contents/Info" CFBundleShortVersionString). Look for the chip icon in the menu bar."
