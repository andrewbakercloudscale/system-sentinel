#!/usr/bin/env bash
# Compiles System Sentinel from this source folder on the Mac it will run on, and installs it.
# For organisations that do not run binaries built elsewhere (docs/SELF-HOSTING.md). install.sh
# --build-from-source downloads the source and runs this.
#
#   bash scripts/build-on-device.sh                     # build, install, launch
#   bash scripts/build-on-device.sh --test              # run the tests first
#   SIGN_IDENTITY="Acme Code Signing" bash scripts/build-on-device.sh
#
# Needs the Xcode Command Line Tools (xcode-select --install) and about 2 GB free while building.
# Signs with SIGN_IDENTITY (or TEAM_ID's Developer ID) when given, else ad-hoc. An ad-hoc copy
# runs only on this Mac and macOS asks for its privacy permissions again after each rebuild;
# a stable SIGN_IDENTITY keeps them. Installs to /Applications, or ~/Applications when
# /Applications is not writable; SYSTEM_SENTINEL_APP picks another place.
set -euo pipefail
cd "$(dirname "$0")/.."

TEST=0 OPEN=1
for a in "$@"; do
    case "$a" in
        --test) TEST=1 ;;
        --no-open) OPEN=0 ;;
        *) echo "unknown option $a" >&2; exit 2 ;;
    esac
done
[[ -n "${SYSTEM_SENTINEL_NO_OPEN:-}" ]] && OPEN=0

stop() { echo; echo "Stopped: $1"; echo; exit 1; }

echo "== Checking this Mac"
OS="$(sw_vers -productVersion)"
[[ "${OS%%.*}" -ge 14 ]] || stop "This Mac runs macOS $OS; System Sentinel needs macOS 14 (Sonoma) or later."
xcrun --find swift >/dev/null 2>&1 \
    || stop "The Swift compiler is missing. Install the Xcode Command Line Tools with: xcode-select --install"
echo "   macOS $OS, $(uname -m), $(xcrun swift --version 2>/dev/null | head -1)"

if [[ $TEST == 1 ]]; then
    echo "== Tests"
    swift test 2>&1 | tail -3
    swift test >/dev/null 2>&1 || stop "the tests failed; nothing was installed"
fi

echo "== Compiling (a few minutes the first time)"
# Into a log: the compiler's warnings are for developers. Shown only when it fails.
LOG="$(mktemp "${TMPDIR:-/tmp}/sentinel-build-XXXXXX")"
swift build -c release >"$LOG" 2>&1 || { grep -E "error:" "$LOG" | head -20; stop "the build failed (full log: $LOG)"; }
rm -f "$LOG"
BIN="$(swift build -c release --show-bin-path)/SystemSentinel"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)

APP="build/System Sentinel.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchAgents"
cp "$BIN" "$APP/Contents/MacOS/SystemSentinel"
cp "$(dirname "$BIN")/SentinelMCP" "$APP/Contents/MacOS/sentinel-mcp"
cp "$(dirname "$BIN")/SentinelCapture" "$APP/Contents/MacOS/sentinel-capture"
mkdir -p "$APP/Contents/Library/LaunchDaemons"
cp Resources/CaptureDaemon.plist "$APP/Contents/Library/LaunchDaemons/consulting.cloudscale.systemsentinel.capture.plist"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Country and network owner of each address, the world map, and the built-in threat lists (network check).
cp Resources/geo.bin Resources/world.json "$APP/Contents/Resources/"
cp -R Resources/threat-lists "$APP/Contents/Resources/threat-lists"
cp Resources/LaunchAgent.plist "$APP/Contents/Library/LaunchAgents/consulting.cloudscale.systemsentinel.agent.plist"

# The organisation's identity when given; never this project's publisher certificate, which
# is not on the Mac anyway.
ID="-"
if [[ -n "${SIGN_IDENTITY:-}${TEAM_ID:-}" ]]; then
    source scripts/sign-id.sh
    ID="$SIGN_IDENTITY"
fi
echo "== Signing: $([[ "$ID" == "-" ]] && echo "ad-hoc (this Mac only)" || echo "$ID")"
# Hardened runtime: nothing can inject code and borrow the app's privacy permissions.
codesign --force --options runtime --identifier consulting.cloudscale.systemsentinel.mcp --sign "$ID" "$APP/Contents/MacOS/sentinel-mcp"
codesign --force --options runtime --identifier consulting.cloudscale.systemsentinel.capture --sign "$ID" "$APP/Contents/MacOS/sentinel-capture"
codesign --force --options runtime --entitlements Resources/SystemSentinel.entitlements --sign "$ID" "$APP"
codesign --verify --strict "$APP"

if [[ -n "${SYSTEM_SENTINEL_APP:-}" ]]; then DEST="$SYSTEM_SENTINEL_APP"
elif [[ -w /Applications ]]; then DEST="/Applications/System Sentinel.app"
else mkdir -p "$HOME/Applications"; DEST="$HOME/Applications/System Sentinel.app"; fi

echo "== Installing v$VERSION to $DEST"
pkill -TERM -x SystemSentinel 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x SystemSentinel >/dev/null || break; sleep 0.5; done
pkill -KILL -x SystemSentinel 2>/dev/null || true
rm -rf "$DEST"
ditto "$APP" "$DEST"
[[ $OPEN == 1 ]] && open "$DEST"
echo "Done: v$VERSION, compiled on this Mac. Look for the chip icon in the menu bar."
