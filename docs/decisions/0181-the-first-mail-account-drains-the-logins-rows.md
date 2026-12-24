<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0181: Until the login has a drainer, its first mail account's drainer sends its rows

**Status:** Superseded by [ADR-0195](0195-a-logins-drainer-runs-by-itself.md)
**Date:** 2026-12-24
**Decided by:** WS-47

## Context

[ADR-0149](0149-calendar-and-contact-writes-belong-to-the-login.md) moves contact and calendar
rows to the login. The table changes in WS-47 and the login's own drainer arrives with WS-50.
In between, no edit may be lost or stand still.

## Decision

- Contact and calendar writes are stored under the login from now on, and the migration moves
  the waiting ones.
- The drainer of the login's first mail account (lowest local id) reads its own rows and the
  login's, in one `id` order: `MailStore.pendingOperations(drainedByAccount:)`. It is the drainer
  that sent them before.
- "First" is decided on every read. When that account is removed, the next one takes over at its
  next pass.
- A login without a mail account is still refused a write (`noAccountForLogin`), rather than given
  a row that nobody sends.

## Consequences

- Removing a mail account no longer loses contact or calendar edits, already now.
- Discard, Retry and the waiting-actions footer keep working on both kinds.
- WS-50 deletes the query and the refusal, and starts a drainer over
  `pendingOperations(loginId:)`. Until both happen in one change, two drainers would send the same
  row.

## Alternatives considered

**Store new rows under the account until WS-50.** Two owners for one kind of write, and a second
migration.

**Let any account of the login send them.** Two drainers would claim the same row.

## Revisit when

WS-50 lands. It supersedes this record.
