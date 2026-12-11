# Local scale observations

## Large-group re-measurement — measured 2026-12-09

Measured at `8dd41ee` (31 migrations, including recurrence end dates and the
receipt format widening). These are observations on one developer machine, not
supported limits, timing targets or device results. Machine: Windows 11, Intel
Core i7-11800H (16 logical CPUs), 31.7 GB RAM; Docker Desktop 29.7.2 (16 CPUs,
15.5 GiB) also running an unrelated developer app backend and other containers;
PostgreSQL 17.6; Supabase CLI 2.109.1; Node 24.22.1; Flutter 3.44.2 / Dart
3.12.2. `scripts/benchmark-local.mjs` and `scripts/benchmark-http-local.mjs`
were run unchanged from `8dd41ee` except where noted below; the HTTP benchmark's later
`OWELOOP_PERF_PAYLOAD_DIR` option only adds file output when set.

Four disposable stacks were used, one at a time. Run 1 is the documented
reproduction command, so its benchmarks ran after the whole Level 3 suite on the
same stack:

```powershell
.\scripts\check-local.ps1 -SkipInstall -DartIntegration -StorageAndFunctions -Benchmark
```

Runs 2 to 4 each started a fresh isolated stack the same way (unique project,
ports 60420+, migrations only, no seed) and ran `node scripts/benchmark-local.mjs`
followed by the HTTP benchmark, all against that stack.

### SQL fixtures (`benchmark-local.mjs`)

All 16 fixture executions (4 runs × 4 fixtures) reconciled, matched the
released oracle and rolled back. Every fixture is sparse: the owner pays each
1-minor-unit expense and one guest owes it, and every settlement runs from that
guest to the owner. Only those two members have non-zero balances (at the
largest fixture, 998 of the 1,000 balances are zero). Median of three
alternating warm reads, released → current balance function, in ms:

| Members / expenses / settlements | Run 1 | Run 2 | Run 3 | Run 4 |
| --- | ---: | ---: | ---: | ---: |
| 2 / 20 / 10 | 7.977 → 5.009 | 6.482 → 3.895 | 6.270 → 4.979 | 16.127 → 4.327 |
| 20 / 300 / 100 | 140.614 → 95.543 | 54.074 → 27.083 | 112.918 → 58.547 | 142.299 → 95.761 |
| 100 / 1,000 / 500 | 528.161 → 431.117 | 586.533 → 301.730 | 934.526 → 489.666 | 795.819 → 497.065 |
| 1,000 / 2,000 / 1,000 | 2,168.446 → 1,763.010 | 2,024.414 → 1,446.567 | 2,478.030 → 1,314.736 | 2,059.852 → 1,138.206 |

Single reads at the 1,000 / 2,000 / 1,000 fixture, in ms (Sprint III's two
runs gave 332.294 / 313.040 ms expense export and 31.938 / 25.017 ms settlement
export):

| Read | Run 1 | Run 2 | Run 3 | Run 4 |
| --- | ---: | ---: | ---: | ---: |
| First balance snapshot | 1,619.999 | 1,195.207 | 1,941.530 | 2,957.355 |
| Expense export snapshot | 4,773.592 | 642.171 | 665.118 | 417.193 |
| Settlement export snapshot | **117,378.964** | 39.550 | 47.745 | 21.706 |
| Membership snapshot | 6.121 | 6.860 | 8.908 | 3.464 |
| Notification page | 103.009 | 34.184 | 43.964 | 26.249 |
| Personal export (cumulative fixtures) | 221.290 | 136.113 | 131.650 | 101.961 |

Run 1's settlement export took almost two minutes for 1,000 rows, and its
expense export was 7 to 11 times slower than in runs 2 to 4. The functions
involved are unchanged since Sprint III. The same run's 100 / 1,000 / 500
settlement export took 433.321 ms against 4.897 to 8.552 ms in runs 2 to 4,
which matches the 393 to 552 ms "outliers" recorded in Sprint II and III.
Timings for these reads are not stable across runs; a plan change is suspected
but no plan was captured (`auto_explain` is not loadable in the local image).
History pages stayed bounded in every run: at the largest fixture the first
page took 1.292 to 2.336 ms and the next page 0.697 to 0.901 ms, with
`expenses_history_cursor` index-only scans returning 51 rows for the three
larger fixtures.

### Actual HTTP (`benchmark-http-local.mjs` fixture, 1,000 / 2,000 / 1,000)

The HTTP fixture has the same sparse shape: the owner pays all 2,000 expenses
for one guest and all 1,000 settlements run from that guest to the owner, so
998 of the 1,000 balances are zero and the other two are +1,000 and −1,000.

Response sizes were identical in every response that completed: balance
203,910, membership 138,937, expense export 2,350,000 and settlement export
436,000 UTF-8 bytes. Each cell is the median of three elapsed ms (request,
serialization and Node parse):

| Invocation | Balance | Membership | Expense export | Settlement export |
| --- | ---: | ---: | ---: | ---: |
| Run 1, unchanged script | 4,019.331 | 58.604 | **failed** | not reached |
| Run 2, unchanged script | 4,705.242 | 36.578 | 1,169.824 | **failed** |
| Run 3, unchanged script | 1,211.979 | 12.824 | 484.913 | 110.633 |
| Run 3, second invocation | 1,233.273 | 17.502 | 781.291 | 19.321 |
| Run 4, invocation 1 | 1,675.189 | 19.683 | 619.502 | 201.777 |
| Run 4, invocation 2 | 1,194.999 | 11.907 | 739.302 | 21.153 |
| Run 4, invocation 3 | 1,092.836 | 13.164 | 1,113.559 | 21.779 |

The later invocations used a copy of the script that differs only in printing
the HTTP status on failure; none failed, so the status of the two failures was
not captured. In these images the `authenticated` role has
`statement_timeout=8s`, and run 1's SQL settlement export exceeded that, so a
statement timeout is a plausible but unconfirmed cause. Each failure stops
`check-local.ps1 -Benchmark`.

In run 2 a separate read of a freshly seeded copy of the same fixture (one
sample per RPC) took 4,612.100 / 24.940 / 1,719.630 / 60.532 ms with
`last_autoanalyze` still `never` for the ledger tables, and 1,020.321 / 25.238 /
380.904 / 47.716 ms immediately after an explicit `ANALYZE` of `expenses`,
`expense_payers`, `expense_splits`, `settlements` and `group_members`. In run 4
`last_autoanalyze` was still `never` after three seeded copies (6,000 expenses).
The comparison confounds statistics with warm-up: the "before" samples are the
first reads of a fresh seed and the "after" samples are the second reads. The
autovacuum configuration was not checked, so the missing autoanalyze may be
specific to the local image. Stale planner statistics are a possible
contributor to the variance; this is one confounded comparison, not a proof.

Node RSS for run 3's unchanged script was 60,825,600 bytes before and
78,675,968 after the reads; maximum RSS 81,903,616. As in Sprint III this is the
Node client, not Flutter memory.

### Client-side decode, mapping and retained heap

`mobile/tool/large_group_measurement_test.dart` replays the four raw response
bodies through a real `SupabaseClient` (in-process HTTP transport, so no
network time) into the app's own repositories and domain code:
`GroupBalance.ordered`, `GroupBalanceSummary.fromBalances` and
`DebtSimplifier.suggest` for balances, the member snapshot mapping, and
`LedgerCsv` for both exports. Bodies over 10,000 bytes are decoded on
supabase's JSON worker isolate, as in the app. It is outside `test/`, so the
default `flutter test` run does not execute it. From `mobile/`:

```powershell
flutter test --enable-vmservice tool/large_group_measurement_test.dart --dart-define=OWELOOP_PERF_PAYLOAD_DIR=<folder>
```

`<folder>` holds `balances.json`, `members.json`, `expenses.json` and
`settlements.json`, the raw bodies of the four RPCs. To capture them, create an
empty folder outside the repository, given as an absolute path, and run the
HTTP benchmark against a disposable isolated check stack with
`OWELOOP_PERF_PAYLOAD_DIR` set. The benchmark saves the first sample of each
RPC under those names. Before it signs up or seeds anything, it refuses a
folder that does not exist or is not empty, and it never overwrites a file.
`check-local.ps1` passes the variable through to its benchmark step, which runs
after the rest of that helper's checks, so the folder check also happens only
then. From the repository root:

```powershell
$env:OWELOOP_PERF_PAYLOAD_DIR = '<absolute folder>'
.\scripts\check-local.ps1 -SkipInstall -Benchmark
Remove-Item Env:\OWELOOP_PERF_PAYLOAD_DIR
```

Then run the replay command above from `mobile/`. This `check-local.ps1`
route was not executed end to end for this measurement; the capture option was
proved on 2026-12-11 by running the benchmark directly against an isolated
stack set up the same way (unique project, migrations only, no seed), before
the empty-folder and no-overwrite checks were added; those checks were proved
against a local mock API, not a stack. A failed benchmark leaves a partial
folder, which the replay must not use because bodies from two seeds can still
pass its row counts. Empty it, or use a new empty folder, before retrying.

The bodies measured here were captured on 2026-12-09 by a separate script that
seeded the same fixture on run 2's stack, before this option existed; they were
kept outside the repository and are not committed. A new capture can differ in
size: the guest's display name (`HTTP fixture <n>`) belongs to whichever
fixture member sorts first by ID and appears in every export row. One seed's
expense export was also smaller than name length explains; that body was not
kept, so the other per-row formatting difference was not identified.

The client-side figures below were re-measured on 2026-12-11 on the same
machine, at the same commit, by the tool as it stands in this change, replaying
those same 2026-12-09 bodies (expense export 2,350,000 bytes). Three runs were
made from `mobile/` with the replay command above; the table uses runs 2 and 3.
Run 1 is excluded because a separate Node script was running on the machine
for its first 23 seconds; its figures are not reported here.

Retained sizes are VM-service heap deltas after two forced full collections,
held while measured. Instrument controls in runs 2 and 3 read 656 to 14,080
bytes when holding nothing and 8,389,904 to 8,396,576 bytes when holding an
8 MiB buffer (8,388,608 bytes). The tool fails the run when the VM service is
unavailable, when the "nothing" control exceeds 64 KiB, or when the 8 MiB
control is off by more than 1%. The noise floor of up to 14,080 bytes is a
material share of the smaller retained figures (members' domain list in
particular).

Runs 2 and 3, five repetitions each; medians in ms as run 2 / run 3, retained
bytes as the range of the three samples in each of the two runs. This is the
host `flutter test` VM (JIT, x64), not an Android or iOS device:

| Snapshot | JSON decode ms | Repository + domain ms | Decoded JSON retained | Domain retained | CSV retained |
| --- | ---: | ---: | ---: | ---: | ---: |
| Balances (1,000) | 2.167 / 1.071 | 6.833 / 6.259 | 698,784–720,880 | 108,496–119,040 | n/a |
| Members (1,000) | 2.029 / 2.567 | 3.917 / 3.286 | 616,384–620,080 | 56,112–60,320 | n/a |
| Expense export (2,000) | 19.085 / 17.240 | 81.684 / 77.004 | 7,760,480 | 1,040,112–1,041,072 | 700,192–702,896 |
| Settlement export (1,000) | 2.304 / 2.164 | 14.920 / 12.854 | 1,256,288–1,259,536 | 264,112–265,104 | 233,200–235,632 |

The bodies come from the sparse HTTP fixture, so `DebtSimplifier.suggest` ran
over 1,000 balances of which 2 were non-zero, giving one debtor, one creditor
and one suggestion; its cost with many non-zero balances was not measured.

On 2026-12-09, earlier versions of the tool replaying the same bodies gave
expense export repository + domain medians from 78.787 to 249.148 ms. Host
load was not measured and no cause is assigned to that spread.

Decoded JSON retains 2.9 to 4.5 times the UTF-8 body size; the mapped domain
lists retain 9 to 21% of the decoded JSON (runs 2 and 3). For balances,
"Domain retained" also includes the summary and the `DebtSimplifier`
suggestions. The test process's maximum RSS was 283,750,400 bytes in run 2 and
279,035,904 bytes in run 3; it includes the test framework and is not an app
figure.

### Where large groups materialize in memory (from the code)

- Each snapshot is one complete response: one `String`, the decoded
  `List<Map>` on the JSON isolate, its copy to the main isolate, then the domain
  list. Balance and membership controllers keep the domain list; the export
  screen keeps the CSV text.
- The balance section builds one `ListTile` per member inside a single `Column`
  (`mobile/lib/features/balances/presentation/group_balance_section.dart:122`). It is one item of
  the group screen's lazy `ListView`, so all 1,000 balance rows are built and
  laid out together; the member rows below it are lazy.
- `RepaymentSuggestionsSection` runs `DebtSimplifier.suggest` over all balances
  in `build` on each rebuild.
- The same section renders every suggestion eagerly in one `Column`
  (`mobile/lib/features/repayments/presentation/repayment_suggestions_section.dart:46-58`).
  It is item 2 of the group screen's `ListView`
  (`mobile/lib/features/groups/presentation/group_detail_screen.dart:220-221`),
  directly after the balance `Column`.
- The export screen keeps the whole CSV in state and renders it in one
  `SelectableText` (`mobile/lib/features/groups/presentation/group_export_screen.dart:156`); 2,000
  fixture expenses give a 700 KB string.

### Not measured

No Android emulator or device profile was taken. The `Pixel_10` emulator booted
headless, but the app reads its backend from `mobile/.env`, which points at the
developer app backend rather than an isolated check stack holding the large
fixture, so scrolling, frame timing and on-device memory for a 1,000-member
group remain unmeasured. iOS was not available.

## Sprint III — measured 2026-10-28

Migration 29 retains all authorization, per-expense allocation validation,
settlement validation, individual bigint checks and group zero-sum checks. It
aggregates payer/split totals once and computes canonical member rows once,
replacing per-expense lateral rescans and the second canonical-row calculation.
Seven additional corruption/removed-identity assertions fail closed as before.

Two independent disposable PostgreSQL 17.6 stacks ran identical bounded fixtures.
For each fixture the benchmark copies the released public read function into a
temporary, test-only namespace, performs three alternating warm reads of each
implementation and requires identical ordered financial/member rows. The original
26 migrations remain unchanged. The first read is after fixture insertion; it
does **not** represent a cold OS/database data cache. No caches were forcibly cleared.

| Members / expenses / settlements | Run 1 released → current median ms | Run 2 released → current median ms |
| --- | ---: | ---: |
| 2 / 20 / 10 | 5.807 → 3.628 | 3.202 → 2.048 |
| 20 / 300 / 100 | 103.447 → 68.194 | 94.013 → 70.533 |
| 100 / 1,000 / 500 | 497.130 → 401.850 | 505.447 → 430.482 |
| 1,000 / 2,000 / 1,000 | 1,899.726 → 1,614.612 | 1,975.233 → 1,719.795 |

Observed median improvements were 13–38%, with substantial variance/outliers.
This supports retaining the smaller aggregate query; it establishes no latency
target or production capacity. The history plans retain bounded index-only scans.
Raw timing samples and all summary observations are in
[SPRINT_III_BENCHMARK.json](SPRINT_III_BENCHMARK.json).

The same helper also seeds one **committed fictional fixture only in its uniquely
named disposable stack**, then measures actual Auth/PostgREST responses, including
serialization and Node JSON parsing. Its own stack cleanup removes the data.

| Actual HTTP RPC, 1,000 members / 2,000 expenses / 1,000 settlements | Rows | UTF-8 bytes | Three elapsed ms |
| --- | ---: | ---: | --- |
| Balance snapshot | 1,000 | 203,910 | 1,290.115 / 1,202.489 / 1,155.403 |
| Membership snapshot | 1,000 | 138,937 | 15.139 / 12.768 / 13.974 |
| Expense export snapshot | 2,000 | 2,350,000 | 362.949 / 362.254 / 381.756 |
| Settlement export snapshot | 1,000 | 436,000 | 125.942 / 26.538 / 27.716 |

Node RSS before/after reads was 40,079,360 / 63,639,552 bytes; process maximum RSS
was 74,358,784 bytes. Startup, GC and full response materialization affect these
figures. **No Flutter/Android/iOS memory, scrolling or production load result is
claimed.** Different fixtures/statistics explain why HTTP and SQL timings differ.

Reproduce with `./scripts/check-local.ps1 -SkipInstall -DartIntegration -StorageAndFunctions -Benchmark`.
SQL fixtures roll back; HTTP fixtures are confined to the helper's own stack.
The helper restores its process environment and stops only that stack.

Resource policies remain explicit: history/occurrences use 50+lookahead pages;
schedule discovery is 90 days/100 schedules; receipts are 4 MiB/4096px/20 active
per expense with 6 MiB gateway bodies and 50-item stale-cleanup batches. Native
CSV/JSON sharing remains capped at 20 MiB. Complete ledger/personal exports and
memberships/balances still materialize whole responses. They are not streaming
exports or a supported group-size guarantee. Native profiling remains a release
engineering task; integrity checks must not be weakened to satisfy a timer.

## Historical Sprint II observations

Measured 2026-10-25 on the Windows Docker Desktop local Linux engine,
PostgreSQL 17.6, through `scripts/benchmark-local.mjs`. These are individual
warm/local SQL observations, not production latency targets, device/UI timings
or an HTTP load test. Fixture insertion, assertions and reads use a single
rollback-only transaction. No hosted endpoint is accepted.

```powershell
.\scripts\check-local.ps1 -SkipInstall -Benchmark
```

For an already-running disposable local stack, set `OWELOOP_DB_CONTAINER` to
its local database container and run `npm run benchmark:local`. The script
checks local Docker context, complete member/export counts, canonical zero sum,
and prints bounded EXPLAIN ANALYZE/BUFFERS history plans. No credentials are
required in benchmark arguments.

| Members / expenses / settlements | Balance ms | First history ms | Expense export ms | Settlement export ms | Inbox ms | Personal export ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 2 / 20 / 10 | 6.657 | 2.828 | 2.548 | 0.797 | 3.891 | 1.352 |
| 20 / 300 / 100 | 112.861 | 0.746 | 15.847 | 1.127 | 3.670 | 3.852 |
| 100 / 1,000 / 500 | 518.683 | 1.470 | 77.265 | 551.912 | 12.224 | 26.734 |
| 1,000 / 2,000 / 1,000 | 1,700.208 | 1.298 | 393.135 | 46.144 | 58.073 | 130.643 |

All four fixtures passed. The 551 ms settlement observation is an outlier in
this single run; do not infer a scaling curve from it. Personal exports include
previous fixtures in the same transaction and are cumulative. At the largest
fixture, next/filtered history took 0.627/0.766 ms, membership snapshot 5.622 ms,
and safe activity 1.388 ms. History used `expenses_history_cursor` index-only
scans with 51 returned rows for all but the smallest fixture (sequential scan).

History widgets are lazy and keyset paged; export snapshots, memberships,
canonical balances and personal JSON are still materialized in memory.
Balance validation is the main measured large-fixture cost. Do not weaken its
invariants to improve a timing. Profile the whole Android/iOS journey, memory,
scrolling and network payloads before setting supported group-size limits.
Export sharing currently rejects documents larger than 20 MiB. Notifications
derive current authorization from source records; revisit their source-query
plans as audit history grows.
