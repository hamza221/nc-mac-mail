<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0204: A day is a date without a time, and "today" is not a day but a rule

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-51

## Context

The panel and the full view remember which day they show. Kept as the instant of its midnight, 14
January in Berlin is 13 January after a flight west. And a panel left open overnight should be on the
new day, unless the user chose the old one.

## Decision

- A remembered day is a `CivilDay`: year, month and day. It becomes an instant in the zone of the
  moment.
- A surface is on a chosen day or on `today`. The second moves at midnight.
- `CalendarClock` is the one place that hears about midnight, a new time zone and a new locale. The
  first weekday is the system's.
- A relaunch restores that the calendar was showing, and its view, and opens on today. The day is not
  kept.

## Consequences

- Showing the day that happens to be today, in the full view, means "today" and moves at midnight.
  In the panel a picked day stays, because the user chose it for the open message.
- Tests move the clock and the zone without waiting.

## Alternatives considered

**Restoring the day.** Right after a quick restart, wrong on every other morning.

## Revisit when

WS-59 adds a fixed display time zone. Then the clock takes its calendar from there.
