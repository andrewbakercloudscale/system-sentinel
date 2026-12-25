# Fleet rollout checklist

For IT, rolling System Sentinel out to the company's Macs through MDM (Jamf, Intune, Kandji or
similar). Settings are explained in `docs/ENTERPRISE.md`, signing in `docs/SIGNING.md`.

## Before you start

- [ ] Macs run macOS 14 (Sonoma) or later. Apple chips and Intel are both supported (one
      universal app).
- [ ] Security has reviewed `docs/ENTERPRISE.md`, mainly "Network traffic" (what leaves the
      Mac, and when) and "Built-in protections".
- [ ] Decide who owns the app internally. They receive each new release and push it.

## 1. Prepare the profiles

- [ ] **Privacy profile:** `docs/SystemSentinel-Privacy.mobileconfig` (or
      `docs/SystemSentinel-Privacy-with-Accessibility.mobileconfig` for the Chrome tabs card).
      Set `PayloadOrganization` to the company name. Nothing else to change.
- [ ] **Settings profile:** `docs/SystemSentinel-Managed.mobileconfig`.
  - Replace `corp.example.com` in `InternalDomains` with the company's internal DNS suffixes,
    for example `corp.company.com` and `company.local`.
  - Set `PayloadOrganization` to the company name, and `OrganizationName` and
    `SupportContact` to what people should see in About ("Managed by …", and how to reach IT).
  - Keep these on:
    - `DisableSelfUpdate`: only IT installs new versions;
    - `DisableAdminActions`: the app never asks for an administrator password;
    - `DisablePublicDNSLookups`: internal names never go to Cloudflare or Google;
    - `DisableExplain`: no process details go to ChatGPT.
  - `DisableISPLookup`: leave it false to get the ISP performance page. True stops the
    internet provider lookup, so no provider or public address is sent.
  - `DisableProcessControl`: off lets people quit their own runaway apps. Set it to true to make
    the app read-only.
  - The profile also approves the login item, so people cannot switch it off by mistake, and
    the packet capture helper (used only if you set `PacketCapture` to `true`).
  - Every key the app reads is in the file; the optional ones are commented out.
- [ ] **Privacy profile:** run `bash scripts/make-pppc.sh "/path/to/System Sentinel.app"` on
      the release's app. It writes `dist/SystemSentinel-Privacy.mobileconfig`, which
      pre-approves Apple Events to Finder (empty the Trash), Google Chrome (its tab list) and
      System Events (bring a Chrome tab forward). Add `--full-disk-access` only if people need
      Storage to size every folder. Add `--accessibility` so the Chrome tabs card can say which
      tab holds what memory (it reads Chrome's own Task Manager); without it people see their
      tabs by name and Chrome's page processes by size, but not which is which, and a work Mac
      often blocks them from turning it on themselves. It never approves Terminal. The profile names the app's
      signature (Team ID `6FFVAKTKNB`), so make it from a release of 1.0.14 or later.
- [ ] **Fleet metrics profile (optional):** only if you run the fleet console in your own AWS
      account (`metrics/INSTALL-AWS.md`). `metrics/make-setup.sh` writes it. It sets the
      `Metrics*` keys, so delete those keys from the settings profile above: a key should be
      set by one profile only. Decide the data collection keys first (`docs/ENTERPRISE.md`,
      "Data collection controls"), including whether the internet provider and public address
      may be sent (`MetricsCollectNetwork`). Leave it on to get the console's **ISP
      performance** page: providers compared on latency, loss, dropouts and DNS failures,
      from every Mac, at home and in the office (app 1.0.26 or later).
- [ ] Upload both profiles. Scope them to the pilot group first.

## 2. Package

Choose where the app comes from (details in `docs/SELF-HOSTING.md`):

- **This project's release** (below): the prebuilt .pkg from GitHub.
- **Your own bucket:** mirror the release with `scripts/publish-s3.sh --from-github vVERSION`,
  or publish a build you made and signed yourself. Take the .pkg from there, and set
  `UpdateURL` if the app should update itself from the bucket.
- **Compiled on each Mac:** `install.sh --build-from-source` from an MDM script. Needs the
  Xcode Command Line Tools on every Mac.

- [ ] Download `System-Sentinel-VERSION.pkg` and `SHA256SUMS-VERSION.txt` from
      https://github.com/andrewbakercloudscale/system-sentinel/releases. Check the hash:
      `shasum -a 256 System-Sentinel-VERSION.pkg`.
- [ ] Use 1.0.14 or later and upload the .pkg to MDM. It is signed with "Developer ID
      Installer: Andrew Baker (6FFVAKTKNB)" and notarised; the app inside with "Developer ID
      Application: Andrew Baker (6FFVAKTKNB)". Check with
      `pkgutil --check-signature System-Sentinel-VERSION.pkg`.
- [ ] The package installs to `/Applications`, quits a running copy first, starts the new one
      for the person logged in, and removes copies people installed in `~/Applications`.

## 3. Pilot (10 to 20 Macs, one week)

- [ ] Profiles arrive before the package. Checkup lists "Managed by your organisation
      (MDM)", a purple "Managed by …" tag shows under the app's name, About lists what IT
      turned off, and switched-off features say "Turned off by your organisation."
- [ ] The red chip shows in the menu bar after install and after a restart.
- [ ] No privacy prompts for Finder or Chrome.
- [ ] Endpoint security (EDR, Zscaler, Netskope and so on) raises no alerts. If it does,
      allow-list by bundle id `consulting.cloudscale.systemsentinel` and Team ID `6FFVAKTKNB`
      (`docs/ENTERPRISE.md`, "Recommended for a rollout"). The network checks it makes, and
      when, are in "Network traffic" there.
- [ ] With fleet metrics: Settings → Fleet metrics on a pilot Mac shows where reports go and
      each value marked "Set by your organisation", and About's fleet line says "On, sending
      to …". **See what is sent** shows the exact report; its "Network, minute by minute" card names the
      internet provider once it has been looked up. After a day, the console's ISP performance
      page lists the pilot's providers.
- [ ] Optional: try the MCP servers (README, "Ask your AI assistant"). On a pilot Mac, add
      `sentinel-mcp` to Claude or Cursor and ask "why is my Mac slow?". For IT, add the fleet
      MCP (`metrics/mcp/`, on the `metrics` branch) and ask "how is the pilot doing this week?".
- [ ] Ask the pilot group: is battery life the same, and is the app useful?

## 4. Roll out in waves

- [ ] Wave 1: about 10% (200 Macs). Wait two working days and check the help desk queue.
- [ ] Wave 2: about 40%.
- [ ] Wave 3: everyone else.
- [ ] A help desk note: what the app is, that it only reads (it changes nothing unless the person asks it to), that the only data it sends is fleet metrics and network check reports to your company's own AWS account if you turn them on, and who owns it. About → **Copy for support** gives the help desk the version, who manages the Mac, what IT turned off and the serial number in one paste.

## 5. Updates

- [ ] Each release is published on GitHub with a .pkg and checksums. The owner tests it on a
      few Macs, then updates the package in MDM. Self-update stays off.
- [ ] Or, with your own bucket: publish each release there (`scripts/publish-s3.sh`), check
      it with `"/Applications/System Sentinel.app/Contents/MacOS/SystemSentinel"
      --check-update-url URL`, and let the Macs update themselves (`UpdateURL` set,
      `DisableSelfUpdate` false). Publish to a pilot folder first, and point the pilot group's
      profile at it.
- [ ] If an update cannot install itself, the app shows a **Download the DMG** button (in the
      message, the update banner, Settings → Updates and About). It opens GitHub's latest DMG,
      or your `UpdateURL` folder when it is set. With `DisableSelfUpdate` on, the app never
      updates itself, so this does not come up.

## Rollback

- Remove the app: scope a script that runs
  `pkill -x SystemSentinel; rm -rf "/Applications/System Sentinel.app"`, then remove the
  profiles. History stays in each person's
  `~/Library/Application Support/SystemSentinel` until deleted.
- Go back a version: deploy the earlier release's .pkg. It replaces a newer copy. Do not go
  below 1.0.14: older releases have a different signer, so the privacy profile no longer
  matches and later updates are refused.

## Macs that already have 1.0.13 or older

- [ ] 1.0.14 is the first release signed with the Developer ID (`docs/SIGNING.md`). Copies of
      1.0.13 and older were signed with a different, self-signed certificate, so they refuse it
      as an update and cannot update themselves to any later version. It has to be installed
      over them once.
- [ ] A Mac outside MDM: the person downloads
      https://github.com/andrewbakercloudscale/system-sentinel/releases/latest/download/System-Sentinel.dmg,
      opens it and drags the app into Applications, replacing the old one (or runs the
      `install.sh` line in the README). Settings and history are kept.
- [ ] Make a new privacy profile from that release (`scripts/make-pppc.sh`). The old one names
      the old signature.
- [ ] Deploy the new privacy profile and the new .pkg together. The package replaces the old
      app even though the signer changed.
