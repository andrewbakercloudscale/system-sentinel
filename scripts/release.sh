#!/usr/bin/env bash
# Builds a zip and a .dmg of System Sentinel.app for a GitHub release, in dist/.
#
#   bash scripts/release.sh
#
# With a Developer ID it is signed with the hardened runtime and notarised, so it opens on
# any Mac without warnings:
#
#   DEVELOPER_ID="Developer ID Application: Name (TEAMID)" \
#   NOTARY_PROFILE=system-sentinel bash scripts/release.sh
#
# NOTARY_PROFILE is a keychain profile made once with
#   xcrun notarytool store-credentials system-sentinel --apple-id you@example.com --team-id TEAMID
#
# Signs with Developer ID only once SENTINEL_PUBLISHER_TEAM is set in sign-id.sh; it then
# finds that team's certificate on its own (DEVELOPER_ID picks one) and must notarise.
# Also builds the MDM installer, dist/System-Sentinel-VERSION.pkg (scripts/build-pkg.sh).
#
# An organisation's own certificate instead (docs/SELF-HOSTING.md):
#
#   TEAM_ID=ABCDE12345 NOTARY_PROFILE=acme bash scripts/release.sh      # its Developer ID
#   SIGN_IDENTITY="Acme Internal Code Signing" bash scripts/release.sh   # any identity
#
# Without them it signs with the publisher's Developer ID (SENTINEL_PUBLISHER_TEAM in sign-id.sh,
# 6FFVAKTKNB since 1.0.14) and refuses to release if that certificate or the notary profile is missing.
set -euo pipefail

# The Mac's state, checked before anything is built, so a failure says what is really wrong.
# notarytool keeps its password in the data protection keychain, which locks with the screen:
# locked, notarytool says "No Keychain password item found" though nothing was deleted
# (16 Dec 2026: a release run at 17:28 while the Mac was locked from 17:05).
screen_locked() { [[ "$(ioreg -n Root -d1 -a | plutil -extract IOConsoleLocked raw - 2>/dev/null)" == true ]]; }
mac_state() {
    local lock power free net
    screen_locked && lock="LOCKED (the keychain is locked with it)" || lock="unlocked"
    power="$(pmset -g batt | head -1 | sed -n "s/.*'\(.*\)'.*/\1/p"), $(pmset -g batt | grep -o '[0-9]*%' | head -1)"
    free="$(df -h . | awk 'NR==2{print $4}')"
    curl -s -o /dev/null -m 8 https://appstoreconnect.apple.com && net="reaches Apple's notary service" || net="CANNOT reach Apple's notary service (appstoreconnect.apple.com)"
    echo "== this Mac: screen $lock; power $power; $free free; network $net"
}
wait_unlocked() {
    screen_locked || return 0
    echo "== the Mac is locked, so its keychain is: waiting for it to be unlocked (up to 2 hours)"
    local i
    for i in {1..720}; do sleep 10; screen_locked || return 0; done
    echo "!! the Mac stayed locked for 2 hours, so notarytool cannot read its password: unlock it and run again. Not releasing." >&2; exit 1
}
# Why the notarisation profile does not work, in words: locked, missing, offline or Apple's answer.
notary_check() {
    local out
    out="$(xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" 2>&1)" && return 0
    if screen_locked; then
        echo "!! the Mac is locked, so its keychain is, and notarytool cannot read profile '$NOTARY_PROFILE' (it is not missing): unlock and run again. Not releasing." >&2
    elif [[ "$out" == *"No Keychain password item"* ]]; then
        echo "!! notarisation profile '$NOTARY_PROFILE' is not in this Mac's keychain (the Mac is unlocked): xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <id> --team-id $SENTINEL_PUBLISHER_TEAM. Not releasing." >&2
    elif ! curl -s -o /dev/null -m 8 https://appstoreconnect.apple.com; then
        echo "!! cannot reach Apple's notary service (appstoreconnect.apple.com): check the network, proxy or VPN. Not releasing." >&2
    else
        echo "!! notarytool refused profile '$NOTARY_PROFILE'. Its answer:" >&2; echo "$out" | sed 's/^/   /' >&2
        echo "   (an expired app-specific password shows as 401 or 'Unable to authenticate': make a new one and store it again). Not releasing." >&2
    fi
    exit 1
}
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
APP="build/System Sentinel.app"
ZIP="dist/System-Sentinel-$VERSION.zip"
DMG="dist/System-Sentinel-$VERSION.dmg"
source "$(dirname "$0")/sign-id.sh"
# Who signs is decided by SENTINEL_PUBLISHER_TEAM in sign-id.sh, never by what happens to be
# in the keychain: a different signer cuts every installed copy off its updates.
if [[ -n "${SENTINEL_OWN_SIGNER:-}" ]]; then
    # The organisation's own signer: its fleet trusts only that, so no publisher checks here.
    DEVELOPER_ID="$SIGN_IDENTITY"
    echo "== own signer: $DEVELOPER_ID"
elif [[ -n "$SENTINEL_PUBLISHER_TEAM" ]]; then
    : "${DEVELOPER_ID:=$(security find-identity -v -p codesigning | sed -n "s/.*\"\(Developer ID Application: .*($SENTINEL_PUBLISHER_TEAM)\)\"/\1/p" | head -1)}"
    [[ "$DEVELOPER_ID" == *"($SENTINEL_PUBLISHER_TEAM)" ]] || { echo "!! no Developer ID Application certificate for team $SENTINEL_PUBLISHER_TEAM in the keychain, not releasing" >&2; exit 1; }
    [[ -n "${NOTARY_PROFILE:-}" ]] || NOTARY_PROFILE=system-sentinel
    mac_state
    wait_unlocked
    notary_check
    # Keep the Mac awake and unlocked-by-activity while it builds and notarises (minutes).
    caffeinate -dimu -w $$ &
elif [[ -n "${DEVELOPER_ID:-}" && -z "${ALLOW_OTHER_SIGNER:-}" ]]; then
    echo "!! DEVELOPER_ID is set but SENTINEL_PUBLISHER_TEAM is empty: installed copies would refuse this build." >&2
    echo "   Make the switch in sign-id.sh (docs/SIGNING.md), or set ALLOW_OTHER_SIGNER=1 for a test build." >&2
    exit 1
fi

echo "== tests"
swift test >/dev/null 2>&1 || { echo "tests failed, not releasing"; exit 1; }

echo "== build $VERSION"
# Universal: Apple chips and Intel Macs.
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/SystemSentinel"
# One arch per check: the lipo in Xcode 26.4 refuses two after -verify_arch.
for arch in arm64 x86_64; do
    lipo "$BIN" -verify_arch "$arch" || { echo "not universal (no $arch), not releasing"; exit 1; }
done
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" dist
cp "$BIN" "$APP/Contents/MacOS/SystemSentinel"
# Helpers, signed inside out below: the MCP server for AI assistants, and the packet capture
# daemon (registered only when a user turns packet capture on and an admin or MDM approves).
cp "$(dirname "$BIN")/SentinelMCP" "$APP/Contents/MacOS/sentinel-mcp"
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

if [[ -n "${DEVELOPER_ID:-}" ]]; then
    echo "== sign: $DEVELOPER_ID"
    # A secure timestamp only from Apple-issued certificates; a company's own CA has no server for it.
    TS=()
    security find-identity -p codesigning 2>/dev/null | grep -F "$DEVELOPER_ID" | grep -q '"Developer ID Application' && TS=(--timestamp)
    for h in mcp capture; do
        codesign --force --options runtime ${TS[@]+"${TS[@]}"} --identifier "consulting.cloudscale.systemsentinel.$h" --sign "$DEVELOPER_ID" "$APP/Contents/MacOS/sentinel-$h"
    done
    codesign --force --options runtime ${TS[@]+"${TS[@]}"} --entitlements Resources/SystemSentinel.entitlements --sign "$DEVELOPER_ID" "$APP"
    codesign --verify --strict --verbose=2 "$APP"
    if [[ -n "${NOTARY_PROFILE:-}" && -n "${TS[*]:-}" ]]; then
        echo "== notarise"
        ditto -c -k --keepParent "$APP" "dist/notarise.zip"
        wait_unlocked
        xcrun notarytool submit "dist/notarise.zip" --keychain-profile "$NOTARY_PROFILE" --wait
        rm -f "dist/notarise.zip"
        xcrun stapler staple "$APP"
        spctl --assess --type execute --verbose "$APP"
    elif [[ -n "${TS[*]:-}" ]]; then
        echo "!! NOTARY_PROFILE not set: signed but not notarised, Gatekeeper will still warn"
    else
        echo "   not a Developer ID: not notarised (deploy through MDM, or trust the certificate on each Mac)"
    fi
else
    # Only the publisher's certificate: installed copies refuse an update signed by anything else.
    if [[ "$SENTINEL_SIGN_ID" != "$SENTINEL_PUBLISHER_ID" && -z "${ALLOW_OTHER_SIGNER:-}" ]]; then
        echo "!! signing identity $SENTINEL_SIGN_ID is not the publisher's ($SENTINEL_PUBLISHER_ID): every installed copy would refuse this update." >&2
        exit 1
    fi
    # A release signed ad-hoc is refused by every installed copy's updater: never ship one by accident.
    if [[ "$SENTINEL_SIGN_ID" == "-" && -z "${ALLOW_ADHOC:-}" ]]; then
        echo "!! no code signing identity found: the release would be ad-hoc signed and the in-app updater would refuse it." >&2
        echo "   Restore the signing certificate, or set ALLOW_ADHOC=1 to ship it anyway." >&2
        exit 1
    fi
    echo "== sign: $SENTINEL_SIGN_ID (no DEVELOPER_ID: users need xattr -dr com.apple.quarantine)"
    # Hardened runtime: nothing can inject code and borrow the app's privacy permissions.
    for h in mcp capture; do
        codesign --force --options runtime --identifier "consulting.cloudscale.systemsentinel.$h" --sign "$SENTINEL_SIGN_ID" "$APP/Contents/MacOS/sentinel-$h"
    done
    codesign --force --options runtime --entitlements Resources/SystemSentinel.entitlements --sign "$SENTINEL_SIGN_ID" "$APP"
    codesign --verify --strict "$APP"
fi
# Read into a variable first: grep -q under pipefail can cut codesign off and fail the check.
SIGNED="$(codesign -dv "$APP" 2>&1)"
[[ "$SIGNED" == *"flags="*"runtime"* ]] || { echo "!! not signed with the hardened runtime, not releasing" >&2; exit 1; }

rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "== $ZIP ($(du -h "$ZIP" | cut -f1))"

# The .dmg: the app beside a link to Applications, to drag across.
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "System Sentinel" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"
rm -rf "$STAGE"
if [[ -n "${DEVELOPER_ID:-}" ]]; then
    codesign --force ${TS[@]+"${TS[@]}"} --sign "$DEVELOPER_ID" "$DMG"
    if [[ -n "${NOTARY_PROFILE:-}" && -n "${TS[*]:-}" ]]; then
        echo "== notarise dmg"
        wait_unlocked
        xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$DMG"
    fi
else
    codesign --force --sign "$SENTINEL_SIGN_ID" "$DMG"
fi
echo "== $DMG ($(du -h "$DMG" | cut -f1))"
# Same file without the version, for the website's releases/latest/download link.
cp "$DMG" dist/System-Sentinel.dmg

# The installer package for MDM.
NOTARY_PROFILE="${NOTARY_PROFILE:-}" bash scripts/build-pkg.sh
