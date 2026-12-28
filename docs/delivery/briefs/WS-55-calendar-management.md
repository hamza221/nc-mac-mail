<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-55 — Calendar management

**v3 wave 4, after WS-46, WS-50 and WS-51. Size: L.**

## Goal

Everything one does with a calendar rather than with an event: make, subscribe, arrange, change,
share, publish, hand to a delegate, export, delete, and get back what was deleted.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md)
- Your rows in [../../product/parity.md](../../product/parity.md#calendar): K26 (reorder), K27 to K33,
  K35 (adding and revoking)
- [ADR-0067](../../decisions/0067-server-results-are-rows.md),
  [ADR-0068](../../decisions/0068-settings-commands.md),
  [ADR-0149](../../decisions/0149-calendar-and-contact-writes-belong-to-the-login.md),
  [ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md),
  [ADR-0197](../../decisions/0197-a-deleted-calendar-is-hidden-until-the-server-agrees.md),
  [ADR-0222](../../decisions/0222-calendar-files-and-links-are-reviewed-first.md)
- The web client's `CalendarList/**`, `EditCalendarModal/**`, `Subscription/**`, `Trashbin.vue` and
  `SettingsDelegationSection.vue`

## You own

`NextcloudMail/Views/CalendarManagement/**` and its tests, the entry points in
`NextcloudMail/Views/CalendarSidebar/**`, and new files in
`NCMailSync/Calendar/Management/**`.

## Build

First commit: this brief and the screens in `docs/product/ux-spec.md`.

- A menu on every calendar, by right click and by a button, and the same in the menu bar.
- Queued, through `CalendarWriter`: new calendar with or without tasks, subscription, name, colour,
  busy, reminders, order, delete and leave. A deletion waits ten seconds in the queue, with Undo.
- Online commands (`CalendarManager`): share, unshare, publish, unpublish, email the link, delegates,
  restore, delete for good, empty the trash bin. After each the server is asked what it has now,
  because it skips a share it does not allow without saying so.
- Rows (`serverResult`): people to share with, the trash bin, the delegates.
- The web app's list of public holiday calendars, bundled.
- Export from the mirror. Import through `CalendarIntake`.

## Acceptance

- Tests: every command when it works, when it is refused and offline; the sidebar follows the
  database; every feature hidden without its server.
- Hosted: the sidebar and the sheets are clicked and typed into.
- Live once: create, rename, recolour, share with somebody to read and then to edit, unshare,
  publish, unpublish, delete an event and restore it, export, delete the calendar.
- Pictures of every sheet, light, dark and right to left.

## Out of scope

Settings (WS-59), the birthday calendar's switch included. Appointments (WS-57).

## Report

Also: what WS-59 can put into Settings.
