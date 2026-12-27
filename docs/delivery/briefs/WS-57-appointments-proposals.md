<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-57 — Appointments and meeting proposals

**v3 wave 4, after WS-46, WS-48 and WS-53. Size: L.**

## Goal

Let other people pick the time: a page where anybody books an appointment, and a proposal where a few
people vote on dates. Both are made and read here; the pages for visitors stay in the browser.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md)
- Your rows in [../../product/parity.md](../../product/parity.md#calendar): K36 and K37, and I16 of
  [../../product/calendar-integrations.md](../../product/calendar-integrations.md), which WS-61 finishes
- [ADR-0067](../../decisions/0067-server-results-are-rows.md),
  [ADR-0068](../../decisions/0068-settings-commands.md),
  [ADR-0140](../../decisions/0140-v3-calendar-parity-scope.md),
  [ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md),
  [ADR-0175](../../decisions/0175-a-rate-limited-route-carries-its-window.md)
- The web client's `AppointmentConfigModal.vue`, `AppointmentConfigList.vue`, `ProposalEditor.vue`,
  `ProposalResponseMatrix.vue` and `ProposalList.vue`, and the app's `AppointmentConfigController.php`
  and `ProposalService.php`

## You own

`NextcloudMail/Views/Appointments/**`, `NextcloudMail/Views/Proposals/**`,
`NCMailSync/Booking/**` and their tests. One section in the calendar's sidebar and one button in its
toolbar.

## Build

First commit: this brief and the screens in `docs/product/ux-spec.md`.

- `BookingSync`, one per login: reads both lists into `serverResult` rows when a calendar opens, and
  runs the commands. A change is written into the row from the server's own answer, so it costs one
  request of the ten a minute, not two.
- Appointment schedules: list, new, edit, duplicate, delete, preview, copy link. Every field of the
  web's form, and the first and last day the server also knows.
- Meeting proposals: list, new, edit, delete, who answered what, and making the meeting. Times are
  picked in our own week or day grid among the user's events, or typed.
- For WS-61: the booking links of a login, and a new proposal with given people.
- Offline: both lists and all details can be read; the forms are disabled and say why.

## Acceptance

- Tests: every field from and to the server's shape on the recorded answers; the checks of the web and
  of the server; list, new, edit, delete with a failure, a 429 and no connection; hidden without the
  Calendar app, and proposals before Nextcloud 32.
- Hosted: typing in the forms and pressing Save sends that command.
- Live once: one schedule and one proposal, made, changed, read back and deleted, nothing left behind.
- Pictures of the sidebar, both forms and the answers, light, dark and right to left.

## Out of scope

The pages for visitors (ADR-0140). Finding attendees and when they are busy (WS-54): the people field
is the composer's, behind one small view. The button in the composer (WS-61).

## Report

Also: what WS-61 calls, and where WS-54's people field and busy times go in.
