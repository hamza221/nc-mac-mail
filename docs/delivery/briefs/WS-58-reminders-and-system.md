<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-58 — Reminders and the calendar in macOS

**v3 wave 3, after WS-49, WS-50 and WS-51. Size: L.**

## Goal

Events reach the user outside the window: a reminder on time and offline, a widget, Spotlight, and
every file, link or selection that can become an event.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md)
- Your rows in [../../product/parity.md](../../product/parity.md#calendar): K40, K41, K42
- I21, I22, I23, I24 (Spotlight) and I25 in
  [../../product/calendar-integrations.md](../../product/calendar-integrations.md)
- [ADR-0147](../../decisions/0147-reminders-are-scheduled-from-the-mirror.md),
  [ADR-0071](../../decisions/0071-widgets-read-snapshot.md),
  [ADR-0098](../../decisions/0098-new-mail-notifications-gate-on-the-inbox-enumeration.md),
  [ADR-0100](../../decisions/0100-app-group-and-extension-targets.md),
  [ADR-0148](../../decisions/0148-calendar-integrations-suggest-and-never-act.md)

## You own

`NextcloudMail/Notifications/**`, `NextcloudMail/System/**`, `NextcloudMailWidgets/**`,
`NextcloudMailShared/**`, `NextcloudMailShare/**`, `NextcloudMail.xcodeproj/**`, and their tests.

## Build

First commit: the screens in `docs/product/ux-spec.md`.

- Reminders planned from the mirror for 48 hours with a fixed cap, and replanned after a sync, a
  local edit, a wake, a time zone change and once a day. Join, Snooze, Open, Open thread, Running
  late.
- Quiet during meetings, off by default.
- Widgets: upcoming events, and Today with the next event and unread mail.
- Spotlight finds events.
- `.ics` files, `webcal:` and `webcals:` links, the web calendar's event links.
- Services and Share: selected text or a file becomes an event.
- The options stored where WS-59 can put switches on them (`CalendarAlertSettings`).

## Acceptance

- Tests with an injected clock and notification centre: planning, the cap, the difference between
  two plans, each exclusion, all-day and floating alarms when the clocks or the zone change, snooze,
  release after a meeting, hostile links, malformed and oversized files, a UID that exists.
- Pictures of the widgets and the import window.
- Once, live: a scratch event with an alarm gives the right plan.

## Out of scope

Settings screens (WS-59). The event editor (WS-53): it is opened through `EventEditorRequest`.

## Report

Also: the names of the options, and whether macOS made this build the handler of anything.
