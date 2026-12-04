# 0019: Optional inclusive recurrence end dates

- Status: Proposed
- Date: 2026-12-03
- Amends: 0015

## Context

ADR 0015 shipped review-only recurrence without an end-date control, so a
schedule that should stop (a lease, a term) had to be cancelled by hand. The
roadmap's recurrence extension requires that a future end date preserves stable
occurrences, revision boundaries and explicit financial confirmation.

## Decision

`expense_schedules.end_date` is an optional calendar date, inclusive, in the
schedule's IANA timezone. Null is open-ended and behaves exactly as ADR 0015.
Due discovery and the derived next date skip any date after the end date. An
occurrence on the end date is due; the next calendar date is not.

The end date must be on or after the anchor date, from 2000-01-01 through
2100-12-31. Both RPCs reject a violation with `Invalid schedule configuration`,
and a table constraint enforces the same bound on every write path, including a
calendar edit that would move the anchor past an existing end date.

Setting, changing or clearing the end date is a schedule edit: creator or admin
only, under the group lock, checked against the expected revision, and it bumps
the revision. A changed end date must be today or later in the schedule's
timezone, so no date up to today is newly excluded from discovery. An unchanged
past end date does not block an unrelated edit, such as a rename or a cancel. Extending or clearing a past end date
lets discovery find the newly covered dates inside the 90-day window, as resuming
a paused schedule does.

An end-date edit never rewrites, deletes, skips or re-dates an occurrence.
Discovered proposals keep their date, state, pinned payload, revision and any
expense link; a pending proposal after a new end date stays pending and
reviewable, so a persisted financial request for it keeps its original
identity. Unique `(schedule_id,due_date)` identities are unchanged. Nothing posts
without explicit review; no job runs.

New overloads `create_expense_schedule(...,p_end_date)` and
`update_expense_schedule(...,p_enabled,p_end_date,p_cancel)` take a required
`p_end_date` (null is open-ended). The ADR 0015 signatures stay for clients that
do not send it: create stays open-ended, edit leaves the end date unchanged.
Because `p_end_date` has no default, named PostgREST calls resolve to exactly one
function. Grants match the originals: execute for `authenticated` only. SQL
callers must pass typed arguments (for example `null::date`): eight positional
arguments ending in an untyped `NULL` are ambiguous between the two edit
overloads.

## Alternatives considered

- **Exclusive end date or occurrence count.** An inclusive calendar date matches
  how people state a lease or term and needs no counting across clamped months.
- **Replace the functions with a defaulted `p_end_date`.** A client that does not
  know end dates would then clear one on every edit.
- **Skip or hide pending proposals after a shortened end date.** It would alter
  proposals that may carry a persisted request identity.
- **Allow past end dates on edit.** It would retroactively suppress undiscovered
  dates up to today, which calendar edits already refuse.

## Consequences

Schedules can end without cancellation and the upcoming date reads none after
the end. Two overloads per mutation exist until older clients are retired. A
client must send `p_end_date` explicitly (the Flutter repository always does) to
change it; the mobile form validates the same bound before sending.

## Follow-up actions

- Retire the ADR 0015 overloads once no supported client calls them.
- Confirm with the owner that extending a past end date may discover dates in
  the 90-day window, matching resume.
- The populated-upgrade check (`scripts/test-migration-upgrade.mjs`) has no
  pre-existing schedule rows, so adding `end_date` and its constraints is not yet
  proven against populated schedules; pgTAP and the live journey cover new rows.
