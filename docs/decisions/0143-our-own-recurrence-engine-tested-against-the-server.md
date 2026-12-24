<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0143: Recurrence is our own code, tested against the server's expansion

**Status:** Accepted, refined by [ADR-0170](0170-the-rfc-wins-where-the-server-drops-part-of-a-series.md)
**Date:** 2026-12-24
**Decided by:** v3 calendar plan, to be confirmed by WS-45

## Context

Nothing in the app expands `RRULE` today. Foundation's `Calendar.RecurrenceRule` covers part
of RFC 5545 and none of what surrounds a rule: `EXDATE`, `RDATE`, `RECURRENCE-ID` overrides,
`RANGE=THISANDFUTURE` and custom `VTIMEZONE`s. EventKit asks for access to the user's
calendars and will not expand an arbitrary object.

## Decision

- A pure engine in `NCMailCore/Calendar`: rule parsing, expansion over a range, exceptions,
  time zones, and the edits "this", "this and future" and "whole series".
- **The server is the oracle.** `calendar-query` with `<c:expand>` returns sabre's occurrences
  (measured). The recorder stores each scratch series next to the server's expansion, and a
  test asserts that both give the same starts.
- A rule the engine does not support is never guessed: the first occurrence is shown with a
  "repeats in a way this app cannot show" note, and the rule is written back untouched
  ([ADR-0075](0075-lossless-raw-line-retention.md)).
- Expansion takes a limit and stops, so a hostile invitation such as `FREQ=SECONDLY` cannot
  hang the app.

## Consequences

- Bugs are ours, but each one can be reproduced against the server in a fixture.
- We agree with sabre where it differs from the RFC, because sabre decides reminders and
  free/busy for the same user. Each such difference is written up in server-findings.

## Alternatives considered

**A third-party Swift RRULE library.** A new dependency needs an ADR anyway, and overrides,
time zones and scoped edits would still be ours.

**`Calendar.RecurrenceRule`.** WS-45 may use it for date arithmetic if the oracle tests pass
with it. It does not replace the engine.

## Revisit when

A maintained Swift library covers exceptions and scoped edits, or Foundation does.
