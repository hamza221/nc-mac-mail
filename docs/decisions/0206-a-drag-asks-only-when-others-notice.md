<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0206: A drag asks only when others notice, and can be undone

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-52

## Context

A drag is easily made by accident. The server emails every attendee when a meeting moves, and that cannot
be taken back. For an event nobody else is in, a question on every drag would be a nuisance.

## Decision

- An event that does not repeat and has no other attendees moves at once. Anything else asks once: how
  much of the series, and who will be emailed. The event is drawn in its new place behind the question.
- Who is emailed is read as the server does it: the attendees without the organiser and the user,
  nobody when the last date is over, nobody with `SCHEDULE-AGENT` other than `SERVER`.
- Every change can be undone, from a line under the grid and with `⌘Z`. Undoing writes the old text back
  through `CalendarWriter.save`, with a higher `SEQUENCE` and the old answers (ADR-0196). It merges, so
  what somebody else changed since stays; if they changed the time, undoing is refused.
- Undoing does not ask. A change that was not sent yet then causes no email, because the server sees no
  difference. One that was sent causes a second one, which the line says beforehand: "The attendees are
  emailed."
- `⌘Z` belongs to what the window shows. The calendar has stacks of its own. A change made in the agenda
  panel goes on mail's stack, among the archived messages, in the order things were done.
- Redo makes the change again on the event as it is then.

## Consequences

- The question is a sheet and not an alert. SwiftUI's alert shows three buttons and leaves out the
  others, and the fourth is Cancel (measured on macOS 26).
- Until an undo is sent, the old and new versions are one row in the queue.
- The stacks end with the app.

## Alternatives considered

**`MutationQueue.discard` for undoing.** Exact while nothing was sent, but it discards what was folded into
the row as well, which may be an edit from before.

**One stack for the whole app.** In the calendar `⌘Z` would bring back a message nobody sees.

## Revisit when

The server can be told not to email for one PUT.
