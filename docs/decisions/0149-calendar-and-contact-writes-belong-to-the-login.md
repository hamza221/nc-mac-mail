<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0149: Calendar and contact writes belong to the Nextcloud login, not to a mail account

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** product owner, 2026-12-24

## Context

Calendars and address books belong to a Nextcloud login ([ADR-0069](0069-contacts-same-database.md)).
Their queued writes do not: `pendingOperation.accountId` must name a mail account, so
`AccountEngine.contactsQueue(sessionId:)` borrows the login's lowest-numbered one. Two things
follow. Removing that mail account deletes waiting calendar and contact edits with it, and a
login without a mail account cannot edit anything.

## Decision

- A queue row belongs to exactly one owner: a mail account, or a login. `accountId` becomes
  optional, `loginId` is added, and a check allows exactly one of them.
- Every CalDAV and CardDAV operation is a login's. Mail operations stay with their account.
- Each login has its own drainer, started and stopped with the login's engines
  ([ADR-0084](0084-the-shell-starts-logins-before-accounts.md)).
- The migration moves waiting DAV rows to the login named in their payload, keeping their
  order. SQLite cannot relax `NOT NULL` in place, so the table is rebuilt in one transaction.
- The calendar works for a login with no mail account at all.

## Consequences

- Removing a mail account no longer touches calendar or contact edits.
- Mail and calendar no longer wait for each other in one queue.
- The most sensitive table is rebuilt once. The migration test carries over waiting, failed
  and conflicted rows of both kinds.
- Code that assumes every operation has an account has to say what it means by it. The
  compiler finds these places, because the property becomes optional.
- WS-47 owns the table, WS-50 the drainer. Contacts move over in the same change; two rules
  for the same kind of write is not a state to ship.

## Alternatives considered

**Keep borrowing a mail account.** Works until the user removes the wrong one.

**A second queue table for DAV.** No rebuild, but two copies of ordering, backoff, conflict
rows and the waiting-actions footer.

## Revisit when

A third kind of owner appears.
