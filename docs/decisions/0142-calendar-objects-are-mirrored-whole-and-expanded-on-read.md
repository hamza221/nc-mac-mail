<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0142: Calendar objects are mirrored whole, and occurrences are computed on read

**Status:** Proposed
**Date:** 2026-12-24
**Decided by:** v3 calendar plan, to be confirmed by WS-47 and WS-49

## Context

The web client fetches calendar data by time range. [ADR-0003](0003-local-first-full-mirror.md)
says we do not fetch to render. A recurring event is one object with possibly infinite
occurrences, so "the events in March" is not a column.

## Decision

- Mirror every object of every calendar with `sync-collection` and `calendar-multiget` in
  batches of 100, the loop [ADR-0069](0069-contacts-same-database.md) set for contacts.
  Hidden calendars are mirrored too, so showing one is instant.
- `calendarObject` keeps the raw iCalendar text as the authority, plus extracted columns:
  UID, component, summary, status, and the range `firstStart` to `lastEnd` across all
  occurrences. `lastEnd` is NULL for a series without an end.
- A view asks for a range. The store returns objects whose range overlaps it, widened by a day
  on each side because all-day and floating times have no absolute instant. The engine expands
  them off the main actor.
- Expansions are cached in memory by object id and content version. No occurrence is stored.

## Consequences

- Any month, past or future, opens offline.
- Changing the display time zone needs no database work.
- Old series that never end are candidates for every range. WS-47 records the query and
  expansion time for a generated calendar of 10,000 objects, 500 of them endless.
- `calendar` rows can no longer be replaced wholesale on each list sync, because objects hang
  off them. They are merged by URL, as address books are.

## Alternatives considered

**Store occurrences in a rolling window.** Fast reads, but every edit rewrites rows, the
window needs a maintenance job, and jumping to 2031 shows nothing.

**Sync a time range, like the web.** Breaks offline browsing and search outside the window.

**Ask the server to expand.** A request per view change, which the invariant forbids.

## Revisit when

Expanding a visible month takes more than one frame on the generated calendar after caching.
