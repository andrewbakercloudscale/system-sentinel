# Moving to Developer ID signing

This page is about this project's own releases. To sign the app with **your organisation's**
Developer ID or any other certificate, for your own fleet, see
[`SELF-HOSTING.md`](SELF-HOSTING.md#3-your-own-signature): `TEAM_ID=… bash scripts/release.sh`.

**The switch is made.** From 1.0.14, System Sentinel is signed with the Developer ID of Andrew
Baker (an individual Apple Developer account, Team ID `6FFVAKTKNB`) and notarised by Apple:

| What | Signed by |
|---|---|
| The app, its helpers (`sentinel-mcp`, `sentinel-capture`) and the .dmg | Developer ID Application: Andrew Baker (6FFVAKTKNB) |
| The .pkg for MDM | Developer ID Installer: Andrew Baker (6FFVAKTKNB) |

Check a copy with `codesign -dvv "/Applications/System Sentinel.app"` (look for
`TeamIdentifier=6FFVAKTKNB`) and a package with `pkgutil --check-signature
System-Sentinel-VERSION.pkg`. Both certificates expire on 11 January 2028; make new ones before
then, for the same team, and installed copies keep updating, because they check the Team ID,
not the certificate.

Up to 1.0.13 every copy trusted one self-signed certificate ("Claude Burst Local Signing",
SHA-1 `8D7FBBB7…`) that nobody can revoke. Those copies refuse 1.0.14 and every later release
as an update, so they cannot update themselves: install the new version by hand once, from the
DMG, the .pkg or `install.sh` (section 4). From then on it updates itself as before. Sections 1
to 3 are how the switch was made.

## 1. Get the certificates (company Apple Developer account, about 1 hour)

1. Enrol the organisation in the Apple Developer Program, as an organisation rather than a
   person. You need a D-U-N-S number. The fee is USD 99 a year.
2. In Certificates, IDs & Profiles, create:
   - a **Developer ID Application** certificate, to sign the app;
   - a **Developer ID Installer** certificate, to sign the .pkg for MDM.
3. Make the private keys on a dedicated build Mac or in a hardware token, never on a personal
   laptop. Keep an encrypted offline backup.
4. Save notarisation credentials once:
   `xcrun notarytool store-credentials system-sentinel --apple-id <id> --team-id <TEAMID>`
   Use an app-specific password or an App Store Connect API key.

## 2. Check what is in place

    bash scripts/check-signing.sh TEAMID

It lists the certificates, the notarisation profile and the two lines below, and says
"Ready." when nothing is missing. It changes nothing.

## 3. Switch the publisher (two lines)

- `scripts/sign-id.sh`: `SENTINEL_PUBLISHER_TEAM="TEAMID"`.
- `install.sh`: `PUBLISHER_TEAM="TEAMID"`. It then accepts the self-signed builds and that
  team's Developer ID builds.

Both are set (`6FFVAKTKNB`). `scripts/publish-release.sh` works as before, and `release.sh`:

- signs only with that team's Developer ID Application certificate, with the hardened runtime
  and a secure timestamp, and refuses to release without it;
- checks first that the notarisation profile works, and waits up to 2 hours if the Mac is
  locked (a locked Mac's keychain cannot be read);
- notarises and staples the app and the .dmg (profile `system-sentinel`, or `NOTARY_PROFILE`);
- builds `dist/System-Sentinel-VERSION.pkg` (`scripts/build-pkg.sh`), signed with the Developer
  ID Installer certificate, notarised and stapled.

Before the switch (up to 1.0.13), with `SENTINEL_PUBLISHER_TEAM` empty, `release.sh` signed
with the self-signed certificate and stopped if a Developer ID was forced on it
(`ALLOW_OTHER_SIGNER=1` for a test build), so nothing switched by accident because a certificate
turned up in the keychain. The .pkg was unsigned then, which Jamf and Kandji deploy as it is and
Intune takes as an "unmanaged macOS PKG".

The .pkg always installs to `/Applications/System Sentinel.app`, owned by root. It is not
relocatable, so it never upgrades a stray copy elsewhere instead. It quits a running copy first
and starts the new one for the person logged in afterwards.

The in-app updater needs no change. It accepts only builds that meet the running copy's
designated requirement, so Developer ID builds update to Developer ID builds.

## Privacy profile

    bash scripts/make-pppc.sh [APP] [--full-disk-access] [--accessibility]

writes `dist/SystemSentinel-Privacy.mobileconfig`, tied to the app's own signature: the Team
ID from 1.0.14 on. A profile made from an older build does not match; make a new one. It
approves Apple Events to Finder, Google Chrome and System Events, never Terminal.
`--accessibility` also approves Accessibility, so the Chrome tabs card can read which tab holds
what memory from Chrome's Task Manager.

## 4. Roll out

1. Existing self-signed copies (1.0.13 and older) reject a Developer ID build as an update,
   because it has a different signer. That is the updater working as designed. Install the
   first Developer ID build over the old one: through MDM as a fresh install, or by hand from
   https://github.com/andrewbakercloudscale/system-sentinel/releases/latest/download/System-Sentinel.dmg
   (open it, drag the app into Applications, replace). Settings and history are kept. macOS may
   ask again for permissions such as Full Disk Access, because it remembers them per signature.
2. Upload these profiles before the app:
   - `docs/SystemSentinel-Managed.mobileconfig` (settings and login item);
   - the privacy profile from `scripts/make-pppc.sh`, made from the Developer ID build. Add
     `--full-disk-access` only if Storage needs it. **Do not pre-approve Terminal**: that lets
     the app run any shell command.
3. Keep `DisableSelfUpdate` on. MDM delivers each new .pkg.
4. Once every Mac runs the Developer ID build, stop using the self-signed certificate for
   System Sentinel and delete it from the build keychain.
