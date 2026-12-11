# Plan: Auto Clean-up

## Rules (owner, 2026-12-11)

- **Nothing is automatic until the user turns it on.** Every category starts off.
- **Nothing is deleted.** Clean-up only ever moves files to the Trash, where they can be put back.
- **Emptying the Trash is its own permission**, off by default, and never empties all of it:
  it removes only items that have been in the Trash longer than a minimum the user sets
  (default 7 days). Newer items always stay.
- The user is asked once: a setup screen at first launch (new installs) or the first launch
  after the update that adds this (existing installs). Afterwards it lives in Settings, Clean-up.
- Under 10% free (configurable), the categories the user turned on run at once.

## Setup screen (first launch)

"Set up automatic clean-up": one row per category with its size on this Mac today, a tick-box
(all unticked), and the age limit. Buttons: "Save" and "Not now". "Not now" leaves everything
off and shows a one-line reminder on the Storage tab, not a nag. It can be opened again from
Settings, Clean-up ("Review choices").

## What this Mac holds today (measured)

| Place | Size |
|---|---|
| ~/Library/Caches | 22 GB (go-build 11 GB, Google 3 GB, codex 2 GB, trivy 1.7 GB, Playwright 1.6 GB, Homebrew 1 GB) |
| ~/.cache | 9 GB (uv 4.9 GB, puppeteer 1.9 GB, codex runtimes 1.2 GB, zig 0.7 GB) |
| ~/.npm | 2.3 GB |
| Chrome Service Worker | 3.3 GB |
| Xcode DerivedData | 1 GB |
| $TMPDIR | 0.4 GB |
| Logs | 0.3 GB |
| Photos Library | 60 GB: **never touched** |

## Categories (all off until chosen; every one moves to the Trash)

1. Temporary files: `$TMPDIR` items not modified for N days (default 3).
2. Logs: `~/Library/Logs` files over N days (default 30).
3. Developer caches: Xcode DerivedData, Homebrew, npm/yarn/pnpm, pip/uv, go-build, Playwright/Puppeteer browsers unused for 30 days.
4. App caches of apps that are not running (the existing Caches card, on a schedule).
5. Browser caches while the browser is closed.
6. Old downloads: not opened in N days (default 90).
7. Installers: `.dmg`/`.pkg`/`.zip` of apps already installed.
8. Old `node_modules` (project untouched 90 days).

**Separate permission: Empty old Trash items.** Off by default. "Keep at least [7] days in the
Trash." Removes only items whose time in the Trash (ctime, which the move into the Trash sets;
the app also records when it trashed something itself) is past that. Needs Full Disk Access,
which macOS requires to read the Trash; without it the row says so and links to the
Permissions window.

**Never:** Photos, Music, Movies, Documents, Desktop, Mail, iCloud Drive, Docker images, iOS
backups, anything outside the folders above, symlinks, open files.

## Settings (Settings, Clean-up, via Save/Revert)

- Schedule (daily / weekly / monthly) and the low-space level (10%).
- One row per category: tick-box, age limit, size now, "Clean now".
- Trash: tick-box "Empty items older than [7] days", size of those items now.
- Exclusions (folders or cache ids never touched).
- "Review choices" reopens the setup screen.

## Safety

- Every run is logged (what, where, bytes), kept 30 days: "Last clean-up moved 18 GB to the
  Trash" with Show details and Put back (Finder's put-back for items still in the Trash).
- A caches move skips apps that are running and files open (`lsof`).
- The Trash empty never touches items newer than the minimum, even under low space.

## Note on freed space

Moving to the Trash frees nothing until the Trash is emptied. With Trash emptying off, the
Storage card says "18 GB in the Trash: freed once you empty it" with an Empty Trash button
(the existing one, which asks).

## Status (2026-12-11)

Built: steps 1 to 4 (`SentinelCore/Cleanup.swift` with tests, `SystemSentinel/CleanupStore.swift`).
Changes from the plan while building:
- Caches of closed apps move each app's cache folder whole, and only when nothing in it was
  touched for the age limit: moving part of a cache (a database without its journal) could
  leave the app a broken one.
- Installers match only "<app name><version or words like macOS, universal>", so
  claude-burst.zip is not taken for Claude's installer.
- A run moves nothing when lsof cannot say which files are open.
- Temporary items named after an open app are left alone, open files or not.
- The schedule counts from the first save; ticking a box never starts a run at once.
- node_modules may be taken from Documents or Desktop (projects live there); nothing else is.

Not built: step 5 (the recommender already leaves out caches and clutter).

## Build order

1. `SentinelCore/Cleanup.swift`: categories, scan (size + age), plan, move to Trash, old-Trash
   empty with the minimum age, run log; unit tests in a temporary home folder.
2. Setup screen (first launch / first launch after update) and Settings, Clean-up (SettingsDraft).
3. Storage tab Clean-up card.
4. Scheduler in the storage timer, and the low-space trigger.
5. Recommender subtracts what the chosen categories can free.
