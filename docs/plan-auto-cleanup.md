# Plan: Auto Clean-up

Decided (2026-12-11):
- A safe set cleans itself weekly; everything else is opt-in.
- Caches, temp files and logs are deleted. Downloads, installers and the Trash's own items follow their own rules (below).
- Under 10% free (configurable), the enabled categories run at once.

## What this Mac holds today (measured)

| Place | Size | Safe? |
|---|---|---|
| ~/Library/Caches | 22 GB (go-build 11 GB, Google 3 GB, codex 2 GB, trivy 1.7 GB, Playwright 1.6 GB, Homebrew 1 GB) | Rebuilt by their apps |
| ~/.cache | 9 GB (uv 4.9 GB, puppeteer 1.9 GB, codex runtimes 1.2 GB, zig 0.7 GB) | Rebuilt on next use |
| ~/.npm | 2.3 GB | Rebuilt |
| Chrome Service Worker | 3.3 GB | Rebuilt per site |
| Docker | 4.3 GB | Not ours to clean (images) |
| Xcode DerivedData | 1 GB | Rebuilt |
| $TMPDIR | 0.4 GB | Old files only |
| Logs | 0.3 GB | Yes |
| Photos Library | 60 GB | **Never touched**: user content |

About 35 GB is rebuildable cache: the "432 GB used" the recommender saw is really ~395 GB.

## Categories

**Safe set (on by default, weekly):**
1. Temporary files: `$TMPDIR` and `/private/var/tmp` items not modified for 3 days.
2. Logs: `~/Library/Logs` files over 30 days.
3. Trash: items in the Trash for more than 30 days (date put back from `.DS_Store`/ctime).
4. Developer caches: Xcode DerivedData, old simulators (`xcrun simctl delete unavailable`), Homebrew (`brew cleanup`), npm/yarn/pnpm, pip/uv, go-build, Playwright/Puppeteer browsers not used in 30 days.

**Opt-in:**
5. App caches (`~/Library/Caches/*`) of apps that are not running: the existing Caches card, on a schedule.
6. Browser caches (Chrome, Edge, Brave, Safari) while the browser is closed.
7. Old downloads: not opened in N days (default 90) → Trash.
8. Installers: `.dmg`/`.pkg`/`.zip` of apps already installed → Trash.
9. Old `node_modules` (project untouched 90 days) → delete.
10. Time Machine local snapshots: thin when space is low.

**Never:** Photos, Music, Movies, Documents, Desktop, Mail, iCloud Drive, Docker images, iOS backups (shown, not cleaned).

## Settings (Settings › Clean-up, via Save/Revert)

- Master switch, schedule (daily / weekly / monthly) and the low-space level (10%).
- One row per category: tick-box, age threshold, current size, "Clean now".
- Exclusions list (folders or cache ids never to touch).
- "Quit apps first" off: running apps' caches are skipped instead.

## Safety

- Every run writes a log (what, where, bytes), kept 30 days, shown as "Last clean-up freed 18 GB" with Show details.
- Dry-run preview before the first automatic run: what would go, with sizes.
- Skips anything open (`lsof` check for caches), anything outside the listed folders, and symlinks.
- Trash and Downloads go to the Trash, so they can be undone; caches are deleted (moving them frees nothing).

## Where it shows

- Storage tab: a "Clean-up" card with the reclaimable total per category and the last run.
- Recommender: SSD sized without the reclaimable total (already done for clutter; extend to these categories).
- Menu bar: no extra icon; a notification after a low-space run only.

## Build order

1. `SentinelCore/Cleanup.swift`: categories, scan (size + age), plan, run, log; unit tests with a temp home.
2. Storage tab card + Settings card (SettingsDraft).
3. Scheduler in the storage timer + low-space trigger.
4. Recommender uses the reclaimable total.
