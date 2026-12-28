<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0198: A calendar write the server refuses waits for the user

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-50

## Context

The queue drops a mail action that gets a 403 or a 404. The next sync corrects the mirror. For a
calendar object it does not: the ETag did not change, so the sync sees nothing to do, and the event
shows an edit the server never took.

## Decision

A calendar row is dropped only on success, or when the thing to delete, or the calendar to rename,
is gone. Everything a
retry cannot fix parks it, with a reason and, where there is one, the server's copy:

| Reason | When | `mine` | `theirs` |
| --- | --- | --- | --- |
| `time` | Both sides changed when it happens | My dates, both sides' details | Their dates, both sides' details |
| `deleted` | Edited here, deleted there | Create it again | Gone here too |
| `changedAgain` | A second 412 after the merge | Merge again | The server's copy |
| `duplicate` | The calendar has another object of that UID | Write mine onto it | Drop mine |
| `refused` | 403, a missing calendar, an unreadable object | Try again | Discard |

- For "this and future", `theirs` on `time` undoes the split. Half of it means nothing.
- Deleting an event that somebody else edited deletes it. The user wants it gone, and rewording it
  changes nothing about that.
- 429 is waited out without counting as a failure: an hour for creating calendars, else a minute.
- Discard shows the server's version when the conflict brought one, and otherwise the one before the
  edit. Discard and `theirs` then have the sync read the calendar's objects again, whatever its
  token says: the row put back can carry the ETag of a text it no longer has.

## Consequences

- Nothing a user typed into a calendar disappears without a decision.
- Until WS-52 and WS-53 show the choice, a parked row shows only as "1 action waiting", and Retry
  brings it back.

## Alternatives considered

**Drop it and force a full sync of the calendar.** Correct, and the edit is gone without a word.

## Revisit when

Contact writes get the same rule. They still drop on 403.
