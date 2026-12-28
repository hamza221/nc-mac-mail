<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-51 — Calendar shell

**v3 wave 2, after WS-47 and WS-48. Size: L.**

## Goal

The calendar beside the message and the full calendar one button away, in the window mail is
already in, without costing the user their place in the inbox.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/overview.md](../../architecture/overview.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md)
- Your rows in [../../product/parity.md](../../product/parity.md#calendar): K2, K26, K39
- [ADR-0141](../../decisions/0141-calendar-lives-in-mail-and-opens-full-from-a-button.md),
  [ADR-0145](../../decisions/0145-the-calendar-grid-is-ours.md),
  [ADR-0148](../../decisions/0148-calendar-integrations-suggest-and-never-act.md),
  [ADR-0149](../../decisions/0149-calendar-and-contact-writes-belong-to-the-login.md)
- The grid's section in [../../product/ux-spec.md](../../product/ux-spec.md#calendar-grid-ws-48)

## You own

`NextcloudMail/App/**` (not `AccountEngine.swift` or `EngineFactory.swift` while WS-49 and WS-50
are changing them), `Views/Agenda/**`, `Views/CalendarSidebar/**`, `Commands/**`, and their tests.

## Build

First commit: the screens in `docs/product/ux-spec.md`.

- `CalendarEventsSource`: mirrored objects of every login in a range, expanded off the main
  actor, cached by object, version, zone and range, as `CalendarGridItem`s in the web's styles.
  It says which series were cut short or cannot be expanded.
- `AgendaPanel` and `AgendaFocus`: mini month, day navigation, compact day, a slot on top for
  WS-56's waiting invitations. Beside the message, or over it where it does not fit.
- The full calendar as a flag on `NavigationState`; the Calendar button, View ▸ Calendar, `⌘⌥C`;
  view picker, previous, next, today, title; File ▸ New Calendar Window and option-click.
- `CalendarSidebar`: mini month and the calendars by login, then mine, shared, delegated and
  subscriptions. Showing and hiding goes through `CalendarVisibilityWriting`.
- Commands: one menu item per key, following what the window shows.
- Midnight, a changed time zone and the first weekday, all from the system.

## Acceptance

- Tests: every style, all-day and floating times, two logins, a slow expansion that must not
  replace a newer one, the flag and exact restoration, `AgendaFocus`, command routing in both
  modes, the width rule.
- Hosted screenshots: panel in a wide and a narrow window, with an unanswered invitation, week
  and month in full, the list with two logins, dark, right-to-left, no calendars.
- The existing shell, triage command and navigation tests pass.

## Out of scope

Drag, tasks and search in the full view (WS-52). The event editor (WS-53). The invitation card,
and finding a date in a message (WS-56). Settings (WS-59).

## Report

Also: the call site that WS-50's `enabled` write connects to, and the width at which the panel
stops fitting on real windows.
