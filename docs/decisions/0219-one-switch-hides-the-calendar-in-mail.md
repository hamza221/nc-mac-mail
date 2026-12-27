<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0219: One switch hides the calendar in mail

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-56, from the rule in [ADR-0148](0148-calendar-integrations-suggest-and-never-act.md)

## Context

ADR-0148 promises one switch that hides the calendar in mail while the full view stays. WS-56 adds six
things to mail, and later workstreams add more. The question is what belongs to the switch.

## Decision

- The switch is `CalendarShell.showsCalendarInMail`, on by default and remembered on this Mac. Views ask
  `isInMail`, which is also false while no login has a calendar.
- Off: the agenda panel with its waiting invitations, the date chip, overlaps, the thread's event line,
  the messages in an event, and the meetings on a contact card.
- Not touched: the full calendar, and what mail did before there was a calendar. The invitation card
  with its answer buttons, itineraries and `.ics` import are part of reading a message.
- Not touched either: **Create event**, **Reply with meeting** and **Schedule meeting** in the menus.
  They are commands the user goes looking for, not something mail says by itself.
- Settings shows it (WS-59) through `setShowsCalendarInMail(_:)`.

## Consequences

- One rule for later workstreams: whatever appears by itself in mail asks `isInMail`.
- Hiding only the chip and keeping the panel is not possible.
- The panel remembers that it was open and is back when the switch is turned on again.

## Alternatives considered

**A switch per item.** Six rows in Settings that nobody will read, and six states to test together.

**Hide the invitation card too.** Then an invitation could not be answered, which it could in 1.0.

## Revisit when

Users ask to keep one of these and lose another.
