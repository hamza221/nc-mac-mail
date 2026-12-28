<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-59 — Calendar settings

**v3 wave 4, after WS-51. Size: M.**

## Goal

One page for everything the calendar lets the user choose: it works at once, it survives a relaunch,
and the web calendar follows where its server listens.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md)
- Your rows in [../../product/parity.md](../../product/parity.md#calendar): K3, K9, K34, K38, and the
  settings part of K17 and K44; the switch of I22 in
  [../../product/calendar-integrations.md](../../product/calendar-integrations.md)
- [ADR-0146](../../decisions/0146-calendar-preferences-are-local-and-written-through.md), which waits
  for this workstream, [ADR-0149](../../decisions/0149-calendar-and-contact-writes-belong-to-the-login.md),
  [ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md),
  [ADR-0204](../../decisions/0204-a-day-is-a-date-and-today-moves.md)
- The web client's `Settings.vue`, `store/settings.js` and `utils/alarms.js`, and the server's
  `Schedule/Plugin.php` and `EnablePlugin.php`

## You own

`NextcloudMail/Views/Settings/Calendar/**` and its tests. Elsewhere only the line where an option is
read, and the queue kinds that carry a choice to the server.

## Build

First commit: this brief and the screens in `docs/product/ux-spec.md`.

- `CalendarShell.change(_:)`: every option that the web has too, kept in `meta` and queued for every
  login in the same transaction. Nothing is sent that the user did not change.
- The display time zone: `CalendarClock` takes it, and has a midnight of its own then.
- Queue kinds for a setting, the default calendar and the birthday calendar, sent by the login's
  drainer.
- The Calendar page: time zone, appearance, tasks, editing, reminders on this Mac, one section per
  login, the legend, and the way to the shortcuts.

## Acceptance

- Every option survives a relaunch and changes what its surface shows.
- A choice made offline reaches the server later, and only once.
- The time zone is tested over a change of the clocks and at midnight.
- The page is tested for a server with the Calendar app and for one without.
- Live: one web setting saved and put back, the default calendar and the birthday calendar changed and
  put back.
- Pictures, light, dark and right to left.

## Out of scope

The settings of one calendar, sharing, delegation, import and the trash bin (WS-55). Booking (WS-57).

## Report

Also: which surfaces follow the time zone and which do not.
