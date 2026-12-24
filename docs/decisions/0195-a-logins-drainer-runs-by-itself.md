<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0195: A login's drainer runs by itself, and offline it does not try

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-50; supersedes [ADR-0181](0181-the-first-mail-account-drains-the-logins-rows.md)

## Context

[ADR-0149](0149-calendar-and-contact-writes-belong-to-the-login.md) gives each login a drainer of
its own. A mail account's drainer is called by its sync before every pass. A login has no such
pass, and may have no mail account at all.

## Decision

- `OperationDrainer(store:loginId:configuration:)` is the same type with another owner. It is an
  engine part of the login: `start()`, `stop()`, `apply(conditions:)`, `wake()`.
- Each drainer reads the rows of its owner and no others, so no row can have two senders. The query
  that gave a login's rows to its first mail account is gone.
- After each drain it sets one timer for the next `nextAttemptAt`. The time is in the row, so a quit
  loses nothing.
- Offline it does not try. A row that was never tried has zero attempts, and that is what lets
  folding say "the server never saw this".
- One task drains at a time, claimed before anything is awaited, and `stop()` waits for it. That holds
  for a mail account's drainer too, which sign-out now stops.
- The footer adds the logins' failures to the accounts', and its Retry reaches both.
- Signing out asks about the login's rows too, and uses the running drainer for the answer. A second
  one over the same rows would send them twice.

Mail preferences, text blocks and trusted senders stay with the login's first mail account. They
are settings of the Mail app and mean nothing without one.

## Consequences

- A login without a mail account can edit contacts and calendars.
- A login's drain no longer runs strictly before a sync pass. The syncs leave alone every path in
  `DAVWrite.hrefs`, so the order does not matter to them.
- Settings still builds its own drainer for a mail account
  ([ADR-0053](0053-settings-builds-its-own-short-lived-coordinators.md)).

## Alternatives considered

**Drain from the contacts or calendar sync**, as mail does. A pass is every ten minutes, and a
backoff of two seconds would become ten minutes.

**A separate type for logins.** Order, backoff, parking and the summary would exist twice.

## Revisit when

A third kind of owner appears.
