# 20,000-Mac scale test and certification

December 2026, AWS af-south-1, the real Lambda code, against a separate test database
(`system_sentinel_scale`) in the same account. Everything below was measured; what was not
tested is listed at the end.

## Result

**Certified for 20,000 Macs, with the fixes in this report.**

- Uploads: 20,000 Macs on the app's real 0–90 s spread: 0 errors in 4 rounds (80,000 uploads).
- Merge: keeps every upload at 20,000 Macs (539,760 of 539,760 over 27 minutes).
- Console: all 22 page calls answer; no single call hits the 28 s limit.
  - 18 of 22 pages load in under 28 s cold.
  - 4 pages take 29–44 s the first time (the console keeps waiting, then it is cached for 10 minutes).
- Pre-calculated daily stats: **yes, needed.** With every other fix but not them, 5 of 22 pages
  still failed (over the 10 GB a query may read, or out of memory).

## The dataset

- 20,000 Macs (serials `ZZTEST…`), 3 offices, 7 departments.
- History from 2026-01-01: about 5.66 million reports a day, compacted to Parquet (pq/): 181 GB.
- Today's data (merged/, gzipped JSON) up to 9.65 million reports.
- Every number in each report nudged, so no two reports are alike.

## 1. Uploads arriving at once

| Test | Result |
|---|---|
| 20,000 uploads, no spread (worst case) | 4.1 s, about 4,443 uploads/s, 1,606 refused by S3 (SlowDown 503, 8%), p50 0.24 s, p99 2.0 s |
| 20,000 uploads on the app's 0–90 s spread, 4 rounds | 0 errors, 222 uploads/s, p50 0.03 s, p99 0.07–0.09 s |

- A rare connection drop (1–2 per round) happens; the app retries those.
- The app's spread is what makes this work. Without it, S3 refuses 8% (the app retries them).

## 2. Merge job

| Version | Load | Result |
|---|---|---|
| Original (512 MB, 300 s) | 98,394 uploads | Timed out, memory full (508 of 512 MB) |
| Streamed | same | 470 s at 1024 MB, 186 s at 1769 MB |
| Per minute, in parallel | same | 66.7 s, 235 MB at most |

- **Race bug found and fixed.** One minute kept 16,111 of 20,000 uploads: uploads that arrived
  while the merge was reading were lost. The merge now records which uploads it listed.
- **Certification run:** 20,000 Macs uploading every 2 minutes for 16 minutes.
  - Merge runs: 160.7 s (632 MB) and 114.0 s (794 MB).
  - Check: 27 minutes, 539,760 uploads, 539,760 merged, no minute off.

## 3. Compaction (JSON to Parquet)

- A whole 20,000-Mac day (7.95 million reports):
  - Read 7.31 GB before, 3.66 GB after the rewrite.
  - 141 s with duplicate removal, 129 s without. Same rows either way.
- Each hour (about 600,000 reports): 20–24 s and 0.28 GB.
- Reading only some days by file path: 345 MB instead of 3.66 GB.
  - An `OR` in that filter turns it off (4.27 GB vs 0.68 GB). The code uses one `>=` condition.

## 4. Pre-calculated daily stats (the rollups)

**Answer: yes.** At 20,000 Macs, a page that looks back 7 days or more cannot read the raw reports
within 28 s or the 10 GB a query may read. The daily rollups fix that.

- What they are: one row per Mac per company day (`macday`), and one row per app, process starter
  and crash per Mac per day (`appday`).
- When: the merge job writes them once a day is compacted.
- Pages read the rollups for whole days, and the raw reports for the days not rolled up yet.
- Size: about 11 MB a day (0.8 MB Macs, 10.7 MB apps), against about 500 MB of compacted reports.
- Time: about 20 s a day. Backfilling 348 days took 532 s (10 days per query, 4 at once).

### Accuracy (7 days, rollups against the raw reports, same days)

- Counts, sums, averages, latest values: identical.
- Medians (memory, latency): within 0.3%; latency within 6% (median of daily medians).
- 95th percentiles (start rate, app processor use): within 0.5–3.2%.
  - A day keeps 20 points of its spread; the console takes the 95th percentile of all of them.
  - First tried the highest daily value (+28%) and the median of daily values (−49%): both rejected.
- Power by Mac generation counted fewer Macs per group. That is the test data: its fake Macs
  change chip during a month, which real Macs don't. Energy totals are identical.

## 5. Page times

Cold (nothing cached), each page alone. "Call" = the longest single API call, which must stay
under 28 s. "Page" = until the answer is on screen, including asking again while it runs.

| Page | Original | Final page | Final longest call | Read |
|---|---|---|---|---|
| Overview 7 d | timed out | 22.9 s | 12.8 s | 5.7 GB |
| Overview 30 d | timed out | 23.1 s | 12.8 s | 5.7 GB |
| Overview 90 d | timed out | **29.8 s** | 22.0 s | 5.9 GB |
| Heat | 19.5 s | 5.1 s | 5.0 s | 0.9 GB |
| Heat by person | 26.1 s | 9.2 s | 9.1 s | 1.6 GB |
| Network | 11.3 s | 8.5 s | 8.4 s | 6.8 GB |
| Apps | timed out | 24.8 s | 18.7 s | 11.5 GB |
| Mac types | timed out | 17.1 s | 14.5 s | 5.6 GB |
| App impact | 24.5 s | 9.2 s | 9.2 s | 7.7 GB |
| Power 30 d | 14.3 s | 3.9 s | 3.4 s | 2.4 GB |
| Power 90 d | 20.2 s | 6.9 s | 6.5 s | 2.5 GB |
| Power 1 yr | timed out | 7.9 s | 7.6 s | 2.6 GB |
| Hardware 12 m | timed out | 6.6 s | 6.2 s | 1.6 GB |
| Hardware 24 m | timed out | 4.6 s | 4.1 s | 0.6 GB |
| Joiners | 10.6 s | 3.1 s | 2.9 s | 0.6 GB |
| Trends 12 m | timed out | **28.8 s** | 28.1 s query, 7.9 s call | 2.4 GB |
| Trends 24 m | timed out | **30.9 s** | 29.5 s query, 10.0 s call | 2.4 GB |
| Security | timed out | **43.9 s** | 41.5 s query, 1.1 s call | 6.8 GB |
| Urgent 1 h | timed out | 4.6 s | 4.3 s | 2.0 GB |
| Urgent 1 day | timed out | 12.1 s | 10.9 s | 1.5 GB |
| Person's Mac 7 d | error | 10.4 s | 10.3 s | 10.7 GB |
| Person's Mac 90 d | error | 8.5 s | 8.2 s | 19.4 GB |

- Original: 7 of 22 pages answered. Final: 22 of 22. Opened again within 10 minutes: under 5 s each.
- The 4 slow pages are slow because of the day not rolled up yet:
  - Security on rollups alone: 5.6 s. The rest is matching every app on today's 9.65 million reports against the security tool names.
  - So these pages are slowest late in the day, and fast just after midnight.
- Overview's answer is big at 20,000 Macs: 14.6 MB (gzipped) per open.

### Steps on the way (pages passing out of 22)

| Run | Change | Passed |
|---|---|---|
| 1 | Original code | 7 |
| 2 | Hourly compaction, reading by file path | 11 |
| 3 | Ask again while running (202), big answers by link (r/), read results as one file | 17 (Overview and Trends over the 10 GB or out of memory) |
| 4 | Daily rollups, API at 1769 MB | 21 (Overview 90 d timed out building its answer) |
| 5 | Leave building a big answer to the next call if less than 15 s is left | **22** |

## 6. Several admins at once

- 5 admins opening every page at the same moment (78 calls, about 250 queries):
  - First try: 63 of 78 failed. Athena runs 20 queries at once per account and refused the rest.
  - Fixed: a refused query is started when the console asks again.
  - After the fix: 78 of 78 answered; the last one after 238 s.
- One page sends up to 11 queries, so 2 admins opening heavy pages at once already queue.

## Fixes made

- Merge: streamed, per minute in parallel, 1769 MB, and the race bug.
- Compaction: rewrite that reads half as much; hourly compaction for today.
- Daily rollups (`lambda/merge/rollup.py`, tables `macday` and `appday`).
- API: 1769 MB; ask again while running (202); big answers by a one-day link (r/); results read as
  one file; queries Athena refuses are started on the next ask; big answers built on a fresh call.

## Not tested

- IAM Roles Anywhere sign-in at 20,000 Macs. Its quota is 20 sessions a second (L-A9D9612A).
  Recommend asking AWS to raise it before 20,000 Macs.
- Real device certificates and real Macs. Uploads came from Lambda.
- Real clock drift between Macs.
- Real reports compress about 28% better than the test data, so real storage and reads are smaller.
- Pages added after this test: **ISP performance** (`GET /api/isp`, reads each report's network
  minutes, like the Network page) was not timed at 20,000 Macs. Network checks read S3 directly,
  not Athena.

## Costs

- This test, from Cost Explorer so far (it lags by up to a day): about $18 (S3 about $17, mostly
  writing the dataset; Athena under $1).
- Running at 20,000 Macs (estimate, not measured): S3 upload requests alone are about $750 a month.
- Mismatch to fix: `setup-aws.sh` says about $75 a month at 2,000 Macs; the website says
  "about $25 a month".
