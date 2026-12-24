<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-47 — Calendar store

**v3 wave 1, no dependencies. Size: L.**

## Goal

Calendar objects are rows a view can observe by date range, and search can find.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/overview.md](../../architecture/overview.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md), including the measured table
- Your rows in [../../product/parity.md](../../product/parity.md#calendar)
- [ADR-0142](../../decisions/0142-calendar-objects-are-mirrored-whole-and-expanded-on-read.md), [ADR-0024](../../decisions/0024-fts-deletes-in-a-trigger.md), [ADR-0025](../../decisions/0025-rowid-tables-for-anything-observed.md), [ADR-0034](../../decisions/0034-the-store-returns-its-own-sequence.md)
- [../../reference/schema.sql](../../reference/schema.sql)

## You own

The calendar files of `NCMailStore/**`, the migration, and `schema.sql`.

## Build

- One migration named `calendarObjects`. Open branches already use `v5` and `v6`.
- `calendar` gains: sync token, enabled, sharing and publishing state, owner, delegator,
  source, transparency, default reminders, muted, last sync. The order is there already:
  `position` has held `calendar-order` since v2.
- `calendarObject`: calendar, href, ETag, UID, component, raw text, summary, status,
  `firstStart`, `lastEnd`, all-day, the user's own answer. Indexed by UID and by range.
- `calendarAttendee`: object, address, name, answer. The contact card reads it.
- `calendarSearch`: FTS5 over title, location, description and people, deleted by trigger.
- **Merge** the calendar list by URL. `replaceCalendars` deletes and reinserts today, which
  would now delete every event.
- An indexed invitation UID on the message side, filled from `schedulingJSON` for new and
  existing bodies, so threads and events join ([ADR-0148](../../decisions/0148-calendar-integrations-suggest-and-never-act.md)).
- `serverSnapshot`: one row per login with version, apps, capabilities, features a route
  refused since, and the time
  ([ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md)).
- Observations: server snapshot; calendars; objects overlapping a range; one object by UID; objects with an
  address. No GRDB type in a public signature.
- Queue rows owned by a mail account or a login, as
  [ADR-0149](../../decisions/0149-calendar-and-contact-writes-belong-to-the-login.md) says.
  The migration test carries over waiting, failed and conflicted rows of both kinds, in order.

## Acceptance

- The migration test matches `schema.sql` and keeps existing calendar rows and their ids.
- Range query on 10,000 generated objects, 500 of them endless: record the time.
- Removing a login removes its calendars, objects, attendees and search rows.

## Out of scope

Expanding recurrences (WS-45). Filling the tables (WS-49).

## Report

Also: the measured times and database size for the generated calendar.
