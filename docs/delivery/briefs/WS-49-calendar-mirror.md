<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-49 — Calendar mirror and feature check

**v3 wave 2, after WS-45, WS-46 and WS-47. Size: L.**

## Goal

Every calendar a login can see is in the database with everything in it, and stays current. The
app knows what each server can do.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/sync-engine.md](../../architecture/sync-engine.md), the contacts section
- [../v3-calendar-plan.md](../v3-calendar-plan.md), including the measured table
- Rows K35 and K44 in [../../product/parity.md](../../product/parity.md#calendar)
- [ADR-0076](../../decisions/0076-sync-truncation-is-a-flag.md), [ADR-0142](../../decisions/0142-calendar-objects-are-mirrored-whole-and-expanded-on-read.md), [ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md), [ADR-0176](../../decisions/0176-the-calendar-home-is-read-twice.md)
- Server findings 42 to 45 and 50

## You own

`NCMailSync/Calendar/**` except `Calendar/Writes/**`, and in `NextcloudMail/App/**` the lines
that build, start, stop and wake these engines.

## Build

- **The list** from `DAVClient.calendarHome`, with every column of `calendar`. Subscriptions
  too. What the server did not answer is not turned into support for it.
- **Delegated homes:** everybody who delegated to the login, each home merged on its own. A
  home that is no longer delegated is forgotten. One that cannot be reached costs nobody else
  their rows.
- **Objects:** `sync-collection` and multiget in batches of 100 for every calendar, hidden ones
  too, resumed by token. A calendar whose token did not move is skipped. A refused token means
  comparing everything by ETag, not deleting it.
- An object that cannot be read is skipped, counted in the log and not asked for again.
- Nothing with a waiting or parked write is overwritten or deleted
  (`MutationQueue.pendingDAVWrites(loginId:)`).
- A pass can be asked for one calendar only.
- **The feature check:** before the calendar first appears, at every launch for every login, and
  on request. A failed check changes nothing. A feature whose route answers 404, 405 or 501 is
  marked until the next check.
- Offline, wake and sign-out as `ContactsSync` does them.

## Acceptance

- Fake-transport tests on recorded answers: first sync, incremental, deletion, truncation,
  refused token, a subscription that refuses to sync, a waiting write, one home failing, a
  delegator removed, a failed check keeping the row.
- Live: a scratch calendar with a series, then an edit and a delete made with curl, and the rows
  compared.
- Time and memory of a first sync of at least 1,000 real objects.

## Out of scope

Queue kinds, sending and conflicts (WS-50). Anything on screen, including the Settings button
that asks for a check (WS-51, WS-59).

## Report

Also: the measured numbers, and what the server does differently from what findings 42 to 45 say.
