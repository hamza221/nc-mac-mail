<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0211: A `VTIMEZONE` is read off the system's zone, as a rule where there is one

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-53, tested with every zone macOS has and with the dev server

## Context

RFC 5545 asks for a `VTIMEZONE` beside every `TZID`. Nothing in this app wrote one. Most clients know
the usual names, and Outlook and some servers read the object. The web client ships a file with a
`VTIMEZONE` for each zone. macOS has the data, but no text form of it.

## Decision

- `ICalendar.addMissingTimeZones()` adds one for each zone the object names, the system knows and the
  object does not carry. One that is there is never touched.
- The offset changes are found by asking the zone once a week and halving the week in which the offset
  differs. The system's call for the next change speaks of daylight saving only, and zones also move
  for good.
- A change that comes each year in the same month, at the same time, on the same weekday and within the
  same seven days is written as a yearly rule: "last Sunday", "second Sunday", or a weekday among seven
  dates. Everything else is a list of dates.
- It starts a little over a year before the event and covers at least 30 years, or until 2060 for a
  series without an end.

## Consequences

- All zones read back as themselves for 33 years, and those with rules for 50
  (`ICalTimeZoneWritingTests`).
- Zones whose changes have no such rule, such as Casablanca (the moon) and Cairo (a midnight that falls
  into the next month), are right until 2060.
- A `VTIMEZONE` costs 14 lines for most zones, and up to 2 KB for the irregular ones.
- The text depends on the zone data of the macOS that wrote it.

## Alternatives considered

**Shipping the web client's file.** 600 zones that get old with the app instead of with the system.

**Only the changes the event touches.** Then another client that makes the event a series reads the
wrong offset, and we would not replace what is there.

**Writing times in UTC.** A series would move by an hour with the clocks.

## Revisit when

Foundation can write a `VTIMEZONE`.
