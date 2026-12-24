<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0205: A dragged series moves as a whole, and its rule goes along

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-52, from the web client's `eventDrop.js` and WS-45's engine

## Context

Dragging one date of a series on the web always changes that date alone. Here the user is asked, with
the scopes of `ICalendar.scopes`. Two of them need an answer the engine did not have:

- `changing(_:to:scope: .series)` from a later date keeps the series' times on purpose: whoever renames
  the third meeting does not mean to start the series there. For a drag that would do nothing.
- A rule names its days. A weekly `BYDAY=MO` series whose `DTSTART` moves to a Tuesday has one Tuesday
  and then Mondays.

## Decision

- `ICalendar.moving(_:to:scope:)` is for a change of time only. "All events" moves every date by the
  distance this one was moved on the clock, with `EXDATE`, `UNTIL` and the slots of dates that were
  changed on their own.
- The rule follows. Weekdays and days of the month move by the same distance. "The first Monday"
  becomes "the first Tuesday", as in the web's editor.
- Where the rest cannot follow, only "this event" is offered: `BYSETPOS`, `BYWEEKNO`, `BYYEARDAY`, dates
  listed with `RDATE`, a day of the month that would pass the 28th while single dates are deleted or
  changed. Another hour on the same day is always fine, unless the rule names hours.
- The first date offers all events and nothing else, as `scopes` says. If those cannot follow, the drag
  is refused in words.
- `ICalendar.retimed(_:start:end:isAllDay:displayZone:)` writes a new time the way the old one was
  written: each end in its own zone, floating, or a day. An all-day event that gets a time is written
  in UTC, because its object has no `VTIMEZONE` to name.

## Consequences

- The web can do less here: it changes one date, and has no question.
- The editor can use both functions. For anything besides the time it needs `changing`.
- The first working day of the month can be moved by a day only one month at a time.

## Alternatives considered

**Only this date, as on the web.** Moving a weekly meeting for good is what people do most, and it would
need the editor.

**Leave the rule and drop the days it names.** Right for a weekly rule on one day, and it loses Wednesday
of a rule on Mondays and Wednesdays.

## Revisit when

The editor (WS-53) gets rules for a changed start date. There should be one set.
