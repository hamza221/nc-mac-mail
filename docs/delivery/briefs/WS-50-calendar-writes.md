<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-50 — Calendar writes

**v3 wave 2, needs WS-45, WS-46 and WS-47. Size: L.**

## Goal

Every calendar edit is drawn at once, survives being offline, reaches the server once, and never
silently undoes what somebody else did.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/offline-queue.md](../../architecture/offline-queue.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md)
- [ADR-0144](../../decisions/0144-a-calendar-conflict-merges-details-and-stops-on-time.md),
  [ADR-0149](../../decisions/0149-calendar-and-contact-writes-belong-to-the-login.md),
  [ADR-0181](../../decisions/0181-the-first-mail-account-drains-the-logins-rows.md),
  [ADR-0093](../../decisions/0093-a-calendar-write-whose-uid-exists-updates-the-servers-copy.md),
  [ADR-0171](../../decisions/0171-this-and-future-keeps-deleted-dates.md),
  [ADR-0172](../../decisions/0172-only-a-new-time-asks-people-again.md)
- The contact write handler, which is the pattern: `NCMailSync/Contacts/ContactWriteHandler.swift`

## You own

`NCMailSync/Operations/**`, `NCMailSync/Calendar/Writes/**`, the queue queries of `NCMailStore`, and
in the app only what a login's drainer needs.

## Build

- **A drainer per login**, started and stopped with the login's engines, sending its contact and
  calendar rows. The interim rule of ADR-0181 goes in the same change. A login without a mail
  account can queue and send. Waiting login rows show where mail's do.
- **Queue kinds:** create, update, delete, move, answer an invitation, "this and future" as one row
  with both bodies, calendar create, update, delete, leave, subscribe. Copy to another login as a
  copy and a delete, refused when the event has attendees.
- **Optimistic rows** in the queue's own transaction, and an exact revert on Discard: a deleted
  object comes back with its attendees and its search row, a deleted calendar with its objects.
- **412:** merge per property and component; time as one group parks the row and keeps both
  versions; attendees merge by address; one retry. An object deleted on the server is parked.
- **Collapse:** edits of one object made offline are one PUT. An edit folds into the create before
  it. Deleting what was never sent sends nothing.
- `ICalendar.reply` answers what the invitation is about, including a single date.
- One public entry point taking `ICalEdit`, documented for WS-53 and WS-56.

## Contract with WS-49

- Rows are made with `CalendarObjectWrite(calendar:ics:href:etag:ownAddresses:)`.
- `MutationQueue.pendingDAVWrites(loginId:)` shows every kind; `DAVWrite.hrefs` is every path a
  write covers, both paths of a move included. The mirror leaves those alone.
- After a successful write the queue stores the new ETag itself.

## Acceptance

- Fake-transport and store tests per kind: success, offline then drain, discard, a crash between
  the two requests of a split and of a move, 412 merged, 412 on time resolved both ways, attendees
  merged, one PUT for many edits, two mail accounts on one login, a login with none.
- Live: every kind once on a scratch calendar, with a real 412 made by an edit in between.

## Out of scope

Calendar sync (WS-49), any view, the editor (WS-53), sharing and publishing (WS-55).

## Report

Also: the public API for the editor and the invitation card, and what the server does on `MOVE`.
