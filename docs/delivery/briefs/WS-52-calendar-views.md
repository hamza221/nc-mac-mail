<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-52 — Calendar views

**v3 wave 3, needs WS-48, WS-49, WS-50 and WS-51. Size: XL.**

## Goal

The full calendar is a place to work in: events are created, moved and resized where they are drawn,
tasks and Deck cards sit among them, everything can be searched, and a conflict is settled where it
shows.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md)
- Your rows in [../../product/parity.md](../../product/parity.md#calendar): K1 to K8; I24 in
  [../../product/calendar-integrations.md](../../product/calendar-integrations.md)
- [ADR-0141](../../decisions/0141-calendar-lives-in-mail-and-opens-full-from-a-button.md),
  [ADR-0144](../../decisions/0144-a-calendar-conflict-merges-details-and-stops-on-time.md),
  [ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md),
  [ADR-0171](../../decisions/0171-this-and-future-keeps-deleted-dates.md),
  [ADR-0172](../../decisions/0172-only-a-new-time-asks-people-again.md),
  [ADR-0196](../../decisions/0196-one-shape-for-every-change-of-a-calendar-object.md),
  [ADR-0198](../../decisions/0198-a-refused-calendar-write-waits-for-the-user.md)
- The web client: `fullcalendar/interaction/**`, `eventSourceFunction.js`, `UnscheduledTasksList.vue`,
  `DeckCardPopover.vue`

## You own

`NextcloudMail/Views/CalendarBrowser/**` and its tests, in place of `App/Calendar/CalendarFullView.swift`.
Small edits in `CalendarSurface`, `CalendarEventEntry.item` and the calendar queries of `NCMailStore`.

## Build

First commit: the screens in `docs/product/ux-spec.md`.

- All six views on real events, with the display options in one value that WS-59 can write.
- Create by dragging, which opens the editor through `EventEditing`; move; resize from both ends. Who
  may: the web's rule. How much of a series: `ICalendar.scopes`. Who is emailed is said before. Undo.
- Drops from outside as an `EventEditorRequest` with a seed.
- Tasks: open and completed, the unscheduled ones in a panel to drag from, a click opens the Tasks app.
- Deck cards: a popover from the mirrored task, with Open in Deck.
- Search in the calendar, and events in mail's search over everything.
- The choice for a parked write, from the event and from the footer.
- The grid has the keyboard when the calendar opens.

## Acceptance

- Tests: permissions, scopes, each drag as the exact `ICalEdit` queued, undo, tasks, any term in title,
  place, description, organiser or attendee, a conflict resolved both ways.
- Hosted: gestures from the drag to the mirror row.
- Live, once: move, resize, "this and future", a real conflict.
- Pictures of each view, the tasks panel, the scope question, a conflict and search, in light, dark and
  right-to-left.

## Out of scope

The editor (WS-53), calendar management (WS-55), Settings (WS-59), Spotlight (WS-58).

## Report

Also: what others need from `CalendarHistory` and the display options.
