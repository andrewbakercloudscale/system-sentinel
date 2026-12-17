#!/usr/bin/env bash
# Builds System Sentinel.app and installs it to ~/Applications.
#
#   bash scripts/build-app.sh            # test, build, bundle, install, launch
#   bash scripts/build-app.sh --no-open  # same, without launching (relaunched if it was running)
#
# Signed by sign-id.sh: the publisher's Developer ID when it is in the keychain, else any local
# code signing identity, else ad-hoc (runs on this Mac only). Not notarised: use release.sh to share it.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "== tests"
swift test 2>&1 | tail -3
swift test >/dev/null 2>&1 || { echo "tests failed, not building"; exit 1; }

echo "== build"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/SystemSentinel"

APP="build/System Sentinel.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SystemSentinel"
# The MCP server for AI assistants (Sources/SentinelMCP): read-only, run by the assistant, not by the app.
cp "$(dirname "$BIN")/SentinelMCP" "$APP/Contents/MacOS/sentinel-mcp"
# The packet capture helper (Sources/SentinelCapture): a root daemon, registered only when the
# user asks and an admin approves (or MDM pre-approves). Fixed capture, no arguments.
cp "$(dirname "$BIN")/SentinelCapture" "$APP/Contents/MacOS/sentinel-capture"
mkdir -p "$APP/Contents/Library/LaunchDaemons"
cp Resources/CaptureDaemon.plist "$APP/Contents/Library/LaunchDaemons/consulting.cloudscale.systemsentinel.capture.plist"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Country and network owner of each address, the world map, and the built-in threat lists (network check).
cp Resources/geo.bin Resources/world.json "$APP/Contents/Resources/"
cp -R Resources/threat-lists "$APP/Contents/Resources/threat-lists"
# 0.8.43's login agent, no longer registered: kept so LoginItem.settle can remove it.
mkdir -p "$APP/Contents/Library/LaunchAgents"
cp Resources/LaunchAgent.plist "$APP/Contents/Library/LaunchAgents/consulting.cloudscale.systemsentinel.agent.plist"
source "$(dirname "$0")/sign-id.sh"
echo "== sign: $SENTINEL_SIGN_ID"
# Hardened runtime: nothing can inject code and borrow the app's privacy permissions.
# The helper first (nested code is signed inside out), with no entitlements: it needs none.
codesign --force --options runtime --identifier consulting.cloudscale.systemsentinel.mcp --sign "$SENTINEL_SIGN_ID" "$APP/Contents/MacOS/sentinel-mcp"
codesign --force --options runtime --identifier consulting.cloudscale.systemsentinel.capture --sign "$SENTINEL_SIGN_ID" "$APP/Contents/MacOS/sentinel-capture"
codesign --force --options runtime --entitlements Resources/SystemSentinel.entitlements --sign "$SENTINEL_SIGN_ID" "$APP"
codesign --verify "$APP"

DEST="$HOME/Applications/System Sentinel.app"
mkdir -p "$HOME/Applications"
# Quit politely so the app saves its history, then make sure it is gone. Relaunch it after if
# it was running, so --no-open never leaves a hole in the recording.
WAS_RUNNING=0
if pgrep -x SystemSentinel >/dev/null; then
    WAS_RUNNING=1
    # The app says so itself when it sees this marker (a script's notification is shown as
    # Script Editor's and often not at all), and again once the new build is running.
    mkdir -p "$HOME/Library/Application Support/SystemSentinel"
    touch "$HOME/Library/Application Support/SystemSentinel/update-pending"
    pkill -TERM -x SystemSentinel 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x SystemSentinel >/dev/null || break; osascript -e 'delay 0.5'; done
    pkill -KILL -x SystemSentinel 2>/dev/null || true
fi
# Before 0.7.0 the app was CPU Sentinel; leave only one copy.
pkill -x CPUSentinel 2>/dev/null || true
rm -rf "$HOME/Applications/CPU Sentinel.app"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
echo "== installed: $DEST"

if [[ "${1:-}" != "--no-open" ]]; then
    open "$DEST"
    echo "== launched; look for the red chip icon in the menu bar"
elif [[ $WAS_RUNNING == 1 ]]; then
    open -g "$DEST"
    echo "== relaunched in the background (it was running)"
fi
