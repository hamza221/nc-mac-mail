<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0216: Busy is what the server would call busy

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-56, from the server's free/busy report and the web client's calendar options

## Context

"Overlaps “Supplier meeting”" under an invitation, "You are free" beside a date: each is a claim about
the user's time. Every calendar on this Mac could count: a colleague's, a football fixture list, one
that was hidden because it is noise.

## Decision

- An event is in the way when somebody who asks the server for the user's free time would be told busy:
  it is not declined, cancelled or marked free, and its calendar is not set to never show the user as
  busy.
- Every login's calendars count together, those shared with the user included. Calendars of people who
  delegated to the user and subscriptions do not: that is somebody else's time.
- Hidden calendars do not count. Nobody can check a warning about something they cannot see.
- Tasks, and the event itself under its UID in any calendar, do not count.
- Ending when the other begins is no overlap.
- Of a series the next ten dates are looked at, and the line says for how many.
- Nothing is said until the calendars answered. "Free" and "not known yet" are different.

## Consequences

- It is one query over the mirror, so it works offline and follows every change.
- A tentative event counts as busy, as on the server.
- The server also counts hidden calendars. Here the two can differ, on purpose.
- An all-day event that is not marked free is in the way all day, as on the server.

## Alternatives considered

**Ask the server's free/busy report.** It names no events, knows one login, and needs a connection.

**Only the user's own calendars.** A team calendar shared with the user is where many of their meetings
are.

## Revisit when

Users ask to choose the calendars that count.
