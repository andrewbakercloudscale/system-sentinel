# Sourced by build-app.sh and release.sh. Picks the identity to sign with.
#
# macOS remembers permissions (Full Disk Access, Automation, folders) per code signature.
# An ad-hoc signature changes with every build, so every update loses them. Any stable
# certificate keeps them: SENTINEL_SIGN_ID, else the first local code signing identity,
# else ad-hoc as a last resort.
#
# The identity is picked by its SHA-1 hash and without -v: a self-signed certificate whose
# trust setting was lost (it happened when the login keychain was reset, 2026-11) is listed
# as CSSMERR_TP_NOT_TRUSTED and hidden by -v, but codesign signs with it just the same, and
# the signature's requirement names the certificate's hash, not its trust. Falling back to
# ad-hoc there shipped v0.8.41 with a signature the in-app updater refuses.
# Releases pin the publisher's certificate (release.sh): every installed copy only accepts
# updates signed by it, so signing with any other identity would cut the fleet off updates.
SENTINEL_PUBLISHER_ID="8D7FBBB7FA351E97AEBEA46F65D73E69C1ADAB89"
# The publisher's 10-character Apple Team ID, Developer ID since 1.0.14 (docs/SIGNING.md).
# With it release.sh signs only with that team's Developer ID Application certificate,
# notarises, and refuses to ship otherwise. Empty: the self-signed publisher.
# install.sh has its own copy of this value, because it runs on its own from GitHub.
SENTINEL_PUBLISHER_TEAM="6FFVAKTKNB"

# An organisation building for its own fleet signs with its own certificate instead
# (docs/SELF-HOSTING.md): SIGN_IDENTITY names any code signing identity in the keychain (its
# name or SHA-1), or TEAM_ID picks that team's "Developer ID Application" certificate.
# INSTALLER_IDENTITY (or TEAM_ID) signs the .pkg. Copies built this way accept updates only
# from that same signer, so they never take this project's own builds, and the reverse.
if [[ -z "${SIGN_IDENTITY:-}" && -n "${TEAM_ID:-}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n "s/.*\"\(Developer ID Application: .*($TEAM_ID)\)\"/\1/p" | head -1)"
    [[ -n "$SIGN_IDENTITY" ]] || { echo "!! no Developer ID Application certificate for team $TEAM_ID in the keychain" >&2; exit 1; }
fi
if [[ -z "${INSTALLER_IDENTITY:-}" && -n "${TEAM_ID:-}" ]]; then
    INSTALLER_IDENTITY="$(security find-identity -v 2>/dev/null | sed -n "s/.*\"\(Developer ID Installer: .*($TEAM_ID)\)\"/\1/p" | head -1)"
fi
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    security find-identity -p codesigning 2>/dev/null | grep -qF "$SIGN_IDENTITY" \
        || { echo "!! SIGN_IDENTITY '$SIGN_IDENTITY' is not a code signing identity in this keychain" >&2; exit 1; }
    SENTINEL_OWN_SIGNER=1
    SENTINEL_SIGN_ID="$SIGN_IDENTITY"
fi
# Local builds sign with the publisher's Developer ID too, so permissions and updates carry over
# between a local build and a release. By hash: names can be ambiguous after a renewal.
if [[ -z "${SENTINEL_SIGN_ID:-}" && -n "$SENTINEL_PUBLISHER_TEAM" ]]; then
    SENTINEL_SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -v t="($SENTINEL_PUBLISHER_TEAM)" '/"Developer ID Application: / && index($0, t) {print $2; exit}')"
fi
if [[ -z "${SENTINEL_SIGN_ID:-}" ]] && security find-identity -p codesigning 2>/dev/null | grep -q " $SENTINEL_PUBLISHER_ID "; then
    SENTINEL_SIGN_ID="$SENTINEL_PUBLISHER_ID"
fi
if [[ -z "${SENTINEL_SIGN_ID:-}" ]]; then
    SENTINEL_SIGN_ID="$(security find-identity -p codesigning 2>/dev/null | awk '/^ *[0-9]+\) [0-9A-F]{40} / {print $2; exit}')"
fi
SENTINEL_SIGN_ID="${SENTINEL_SIGN_ID:--}"
