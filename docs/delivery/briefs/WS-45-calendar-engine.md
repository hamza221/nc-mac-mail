<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-45 — iCalendar engine

**v3 wave 1, no dependencies. Size: XL.**

## Goal

Given an iCalendar object and a date range, say exactly when it happens; given an edit and a
scope, produce the right object or objects.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/overview.md](../../architecture/overview.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md), including the measured table
- Your rows in [../../product/parity.md](../../product/parity.md#calendar)
- [ADR-0143](../../decisions/0143-our-own-recurrence-engine-tested-against-the-server.md), [ADR-0142](../../decisions/0142-calendar-objects-are-mirrored-whole-and-expanded-on-read.md), [ADR-0075](../../decisions/0075-lossless-raw-line-retention.md)
- `NCMailCore/Calendar/ICalendar.swift` and `ICalEvent.swift`: extend these, do not replace them

## You own

`NCMailCore/Calendar/**` and its tests.

## Build

- **Times.** UTC, zoned, floating and all-day, resolved in a display zone the caller passes.
  `TZID` through the system database first, then the object's own `VTIMEZONE`.
- **Rules.** Parse and write `RRULE`: every `FREQ`, `INTERVAL`, `COUNT`, `UNTIL`, `WKST`, the
  `BY…` parts and `BYSETPOS`. Anything unsupported is a value of its own, not an error.
- **Expansion.** `occurrences(in:displayZone:limit:)` over `RRULE`, `RDATE`, `EXDATE` and
  `RECURRENCE-ID` overrides, for events and tasks. An occurrence carries its recurrence id.
- **Bounds.** First start and last end of an object, for the store's columns; nil when endless.
- **Scoped edits.** This occurrence, this and future (returns two objects), whole series, for
  change and delete, with the web's rules: a series edit from a later occurrence keeps the
  series' times, and the first occurrence only offers the series scope.
- **Significant changes** raise `SEQUENCE` and reset other attendees to `NEEDS-ACTION`.
- **Alarms.** Read and write `VALARM`; the trigger times of an occurrence.
- **Free/busy.** Build a `VFREEBUSY` request; read the reply.
- `replaceEvent` matches by UID alone today, so an override would overwrite its series. Match
  by UID and `RECURRENCE-ID`.

## Acceptance

- For every recorded series, our starts equal the server's `<c:expand>` starts. The set covers
  both daylight-saving changes, 29 February, `BYSETPOS`, an override moved outside the range,
  `UNTIL` in another zone, and all-day.
- Untouched lines stay byte-identical after each scoped edit.
- `FREQ=SECONDLY` without an end returns at the limit. Record the time.

## Out of scope

Fetching, storing, any view. Recording needs a recorder section: ask for it in WS-46.

## Report

Also: each place where the server and RFC 5545 disagree, and which one we follow.
