<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0241: A chosen time zone is the whole calendar's, and has its own midnight

**Status:** Accepted, extends [0204](0204-a-day-is-a-date-and-today-moves.md)
**Date:** 2026-12-27
**Decided by:** WS-59

## Context

The web client shows its calendar in the browser's zone or in one the user picks. There the calendar is
one page. Here it is also in mail, in notifications and in widgets, and two of those disagreeing about an
hour is worse than either being wrong.

## Decision

`CalendarClock` takes the zone, and everything that asks it follows.

| Follows the choice | Stays on the Mac's clock |
| --- | --- |
| Every view and window, the agenda panel, titles, search | Mail's dates, Send later, Snooze, the autoresponder |
| The editor: a new event's zone, "on your clock" | Spotlight: macOS writes those dates itself |
| Invitation card, overlaps, the date found in a message, a task from a message | |
| Reminders: their texts, and when an all-day or floating one rings | |
| Quiet during meetings, for floating events | |
| Widgets, through the snapshot file | |

- macOS announces only its own midnight. With a chosen zone the clock waits for that zone's by itself, and
  looks again after the Mac's clock was changed.
- The first weekday, 12 or 24 hours and the language stay the system's.
- The widget file names the zone only when one was chosen, so an automatic one still moves with a Mac that
  travels while the app is closed.
- An identifier this Mac does not know counts as automatic.

## Alternatives considered

**Only the views.** The web's scope. A reminder would then name another hour than the event it is about.

**The whole app.** A setting on the Calendar page would change when a message says it arrived.

## Revisit when

Somebody asks for two zones side by side.
