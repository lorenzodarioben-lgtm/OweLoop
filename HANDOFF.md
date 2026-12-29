# OweLoop engineering handoff

## Batch 1 on master — 2026-12-07

Four pull requests followed PR #8 (`a14fd85`) into `master`; PR #12's merge
`a2a86b6` closes the set. No deployment, release or hosted data operation
occurred. This section supersedes the Sprint III checkpoint's statement that
PDF/WebP receipts and schedule end dates are omitted.

- **Session-bound expense entry**
  ([PR #9](https://github.com/lorenzodarioben-lgtm/OweLoop/pull/9), `ee94da7`).
  Builds on the `authenticatedSession` token from `0db57d6`. Schedule, template,
  recurring-draft and void-and-duplicate entry is bound to the session that
  rendered it; a tap from an earlier session, including A to B to A, is refused,
  and an unbound route value is treated as stale. Add Expense closes on any
  session change, including a same-account profile reload, and stale Post and
  draft actions do nothing.
- **Remaining confirmation dialogs**
  ([PR #10](https://github.com/lorenzodarioben-lgtm/OweLoop/pull/10), `fa6c6e7`).
  The void, settlement, group settings, group detail, guest claim, invitation
  and account deletion dialogs refuse stale taps, bind to the opening session and
  recheck after they return. After the server confirms a deletion, local cleanup
  clears only the deleted account's own stores, whatever session is current.
- **Schedule end dates**
  ([PR #11](https://github.com/lorenzodarioben-lgtm/OweLoop/pull/11), `5601abb`,
  [ADR 0019](docs/decisions/0019-recurrence-end-dates.md), migration
  `20261203000000_recurrence_end_dates`). An optional, inclusive end date in the
  schedule's timezone; discovery and the next date skip later dates. A changed
  end date must be today or later. Changing only the end date never rewrites
  discovered occurrences, pending proposals or their request identities; a
  cadence, anchor or timezone change in the same edit still skips future pending
  proposals, as calendar edits did before end dates. New RPC overloads carry
  `p_end_date`; the ADR 0015 signatures stay.
- **WebP and PDF receipts**
  ([PR #12](https://github.com/lorenzodarioben-lgtm/OweLoop/pull/12), `0c42bbb`,
  [ADR 0020](docs/decisions/0020-receipt-pdf-webp.md), migration
  `20261203010000_receipt_pdf_webp`). The gateway checks the structure of
  still-image (non-animated) WebP and PDF files (no PDF content scan); WebP shows in the app and PDF opens through
  the system share sheet, never rendered in OweLoop. A file refused locally, or
  by the gateway before reservation, gets a notice; a rejected retry keeps the
  selection and ID; any other upload error stays an unknown outcome with same-ID
  retry. Receipt actions are bound to the session. On Android, OweLoop deletes
  `share_plus`'s cache copy of a shared file together with this account's own
  file.

Validation on `a0e57ec` (2026-12-07, Windows), whose tree equals `a2a86b6`:
`dart format` 212 files, 0 changed; `flutter analyze` clean; `flutter test` 706
passed, 5 skipped (the four live-gated `test/live/financial_transport_test.dart`
tests, and one symlink test in `receipt_plugin_copy_test.dart` that skips on
Windows). `.\scripts\check-local.ps1 -SkipInstall -DartIntegration
-StorageAndFunctions` passed: 31 migrations, 571 pgTAP tests in 19 files, clean
lint, 6 deletion and 13 receipt/native-checkpoint Node tests, 20+11 and 26+5
populated upgrades, 66 HTTP assertions, 9 local Edge gateway assertions, 19 private
Storage/gateway receipt assertions and 4 live SDK tests.

Not verified: no Android emulator or device run covers this set, including the
`share_plus` copy cleanup (tested against a simulated share transport and a host
temporary folder standing in for the app cache only). The post-merge native integration run on `master`
stopped during Gradle setup on a Maven Central HTTP 429 before any test ran; it
is not evidence either way. Physical Android, iOS, native picker/share
destinations and the other release gates below remain open. ADR 0019 asks the
owner to confirm that extending a past end date may discover dates in the 90-day
window, and notes the populated-upgrade check has no schedule rows. Durable
selected receipt bytes remain out of scope (ADR 0020).

## PR #8 stabilization — 2026-11-30

Schedule create/edit dialogs could retain unsaved input across an account
switch when the screen stayed mounted. Comparing account IDs also allowed an
old dialog result through after a return to the original account. Schedule and
template dialogs now close when their authenticated session ends. Late writes
cannot navigate, refresh, or show feedback in the next session. Widget
regressions cover direct and round-trip account switches and delayed writes.
The existing Android workflow now also runs when these screens or their
session guard change. Live exact-head CI and merge state are tracked in
[PR #8](https://github.com/lorenzodarioben-lgtm/OweLoop/pull/8).

## Sprint III completed checkpoint — 2026-10-28

Started from clean/synchronized `8c3a1af06033f47c0e5f163e3870ec731956685b`
on `codex/functional-completion` while
[PR #8](https://github.com/lorenzodarioben-lgtm/OweLoop/pull/8) was still draft. No merge,
deployment, release or hosted/production data operation occurred. Existing human
Git identity is preserved. A tracked document cannot contain its own final SHA;
resolve `git rev-parse HEAD`, `git rev-parse origin/codex/functional-completion`
and PR #8's head/checks after fetching. See the Sprint III report (removed; see
`git show a939b8b:docs/SPRINT_III_REPORT.md`) and the Git-generated changed-file
manifest (removed; see `git show a939b8b:docs/SPRINT_III_FILES.txt`).

Delivered: serialized account recovery and original-ID retry; actual unsent-draft
process restart/isolation; an Android worker-thread secure-store disk fence before
send/save confirmation; four calendar cadences of review-only recurring proposals;
private bounded PNG/JPEG receipts with trusted upload/delete/cleanup; actual TCP
loss before send/after commit; actual local deletion gateway checks; aggregated
balance validation with unchanged financial results. Plain Material UI remains.
ADRs [0015](docs/decisions/0015-bounded-review-only-recurrence.md),
[0016](docs/decisions/0016-private-receipt-gateway.md),
[0017](docs/decisions/0017-android-secure-storage-durability.md) and
[0018](docs/decisions/0018-aggregate-balance-validation.md) own these contracts.

Final local checks: formatting/analysis; 205 ordinary Flutter tests with four
configured live skips; 29 migrations, 483 pgTAP assertions/17 files and lint;
populated 20+9 and 26+3 upgrades; 58 financial/recurrence HTTP assertions; nine
actual deletion gateway checks; fourteen real private Storage/gateway assertions;
four separately configured live SDK tests; thirteen Node tests. Disposable stack
cleanup stops only its own project. Two independent warm SQL comparisons require
identical ordered rows and show 13–38% lower medians; actual HTTP response sizes
and Node RSS are in [performance](docs/performance.md), not device-memory evidence.

`43700d6` passed [API35 native integration](https://github.com/lorenzodarioben-lgtm/OweLoop/actions/runs/40532675974):
the schedule create/review/explicit-post journey and all six process checkpoints
with the real disk fence. Earlier native failures exposed test setup and a draft
resume type error; source inspection independently found asynchronous Android
storage acknowledgment. The fence addresses durability; it is not proof of the
type error's sole cause. Final exact-head Mobile/Database/native results and URLs
are recorded in PR #8 and the delivery report. Earlier registry rate-limit
failures happened before database tests; they are not passing test evidence.

Optional fresh local receipt setup: `npm run dev:start -- --storage --configure-mobile`,
then `flutter run --dart-define=OWELOOP_RECEIPTS_ENABLED=true` from mobile.
Existing config/env are preserved; ordinary builds hide receipt controls.
A temporary source-folder rehearsal reused installed CLI dependencies and passed
initial/repeated start, env preservation and own-stack stop; it was not a cold
clone/package-cache rehearsal. See [START_HERE](START_HERE.md).

Release gates remain physical Android/iOS, native picker/share destinations,
TalkBack/VoiceOver, actual platform network transitions/callbacks, signing,
hosted gateways/SMTP, backup/restore and staffed privacy/support processes.
Mailpit callback instructions are documented, not an executed native result.
PDF/WebP, schedule end dates, persistent selected receipt bytes, notifications,
localization, OCR/payments and full offline sync are deliberately omitted.

The historical checkpoints below remain evidence from their original revisions.
The current single next action at the end supersedes their former task queues.

Updated 2026-10-25, Australia/Sydney. New developers first open
[START_HERE.md](START_HERE.md); this is the authoritative continuity record.

The former Final developer-onboarding pass, Delivery state, Working functionality
and Verification and environments sections are in
[handoff history](docs/archive/handoff-history.md).

## Boundaries the next developer must preserve

Financial logic lives outside widgets. Group-member UUIDs are durable ledger
identities; claiming/deleting/removing accounts never replaces them. SQL uses
fixed search paths, current caller authority, RLS/grants, stable group locks and
validated exact totals. There is no mobile service-role credential or direct
financial DML escape hatch. Read snapshots avoid PostgREST row-cap truncation.

Pending operations are account-scoped encrypted saved payloads, written before
send. Keep every unresolved request and thirty recent outcomes. Status is
pending/unknown/confirmed/rejected. Absent lookup never proves rejection. Only an
explicit SQL rollback on the first attempt can reject; a rejected retry cannot
erase previous uncertainty. Never auto-generate an ID to bypass unresolved work
or silently retry in the background. Account switches cannot submit another
account's payload. Drafts and templates never carry financial operation IDs.

Owner reopen changes only archive state and appends an audit event; private
transaction guards are inaccessible to clients. Operator ownerless recovery
requires a staffed support procedure and consent/identity checks. Deletion
requires zero membership balances and no active group ownership. Reopen, settle,
transfer/archive, then delete. Preserve descriptions/financial audit snapshots;
this technical retention policy still needs a published privacy notice.

Sharing writes UTF-8 with explicit MIME to an account-private temporary folder,
rejects >20 MiB and deletes cancellation/error files. Files older than 24 h are
eligible for cleanup on that account's next share. That cleanup is best effort: a
file it cannot delete stays, unreported, and the share continues. The explicit
cleanup attempts every file, then reports one error if any failed. Only one share
runs at a time (ADR 0020).
Successful/unknown handoffs retain files so the destination can read.
A share sheet result never proves import. Clear exports/drafts must not clear
unknown operations. Notification read markers never grant source access.

ADRs 0009-0014 record money, persistence, lifecycle, templates/export and inbox
contracts. `share_plus` 13.3.1 adds native sharing; direct `path_provider` 2.1.6 was
already transitive. `http` 1.6.0 is dev-only for real SDK wire regressions, already
transitive; no runtime package upgrade is implied.

## Remaining work in priority order

1. First action: fetch origin, run `git status --short`, confirm the branch/head
   and inspect PR #8 checks. Read the exact native result in the Sprint II record.
   The Android emulator journey/process-death run passed. Next verify physical
   Android Keystore, network-loss,
   back/callback, account-switch, draft restart, share destination/cancellation,
   large-text/TalkBack and release-signing checks. Emulator success is narrower.
2. On macOS build/run iOS, verify Keychain, share sheet/iPad origin, callbacks,
   signing, VoiceOver and equivalent process recovery. Windows cannot do this.
3. On deliberately selected beta infrastructure, rehearse backup/upgrade/restore,
   deploy/test the trusted deletion Edge gateway and configure SMTP/deep links.
   This assignment did not authorize deployment; do not reuse local credentials.
4. Staff ownerless recovery/support, publish privacy/retention/consent notices,
   establish incident ownership and crash-reporting decision, then complete the
   private-beta checklist before distribution.
5. Profile large-group Flutter UI/memory on actual devices; local SQL/HTTP
   measurements are complete, but exports/memberships/balances/personal JSON still
   materialize whole responses. Do not infer a supported size from local fixtures.
6. Private PNG/JPEG receipts and review-only recurrence are delivered locally.
   Native picker validation, optional formats/end dates/localization/reminders
   remain separately scoped. No automatic financial jobs or payment integrations.

Unknown-email invitations/claims remain unbound: revoke/resend after signup.
There is no identity directory. Template removal/edit permissions remain SQL
controlled; shared templates from deleted creators are admin-maintainable.
No placeholder is counted as a finished feature.

## Single next action

PR #8 and Batch 1 (PRs #9 to #12) are merged; start new work from the
source repository's `master` (`origin/master` in a direct clone,
`upstream/master` in a fork; see [CONTRIBUTING](CONTRIBUTING.md)). Follow the [roadmap](docs/roadmap.md): the P0 device, hosted and
operational gates come first (physical Android, now including WebP/PDF picker,
share-sheet handoff and the `share_plus` copy cleanup, then iOS); then P1
large-group validation on real devices; then the remaining P2 items, each
independently scoped.
