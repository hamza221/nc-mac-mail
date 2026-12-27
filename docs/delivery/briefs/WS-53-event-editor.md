<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-53 — Event editor

**v3 wave 3, after WS-50 and WS-51. Size: XL.**

## Goal

One editor for every event, wherever it is opened from: small beside the event or the message, full
when the details matter, and never writing a line the user did not change.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md)
- Your rows in [../../product/parity.md](../../product/parity.md#calendar): K10 to K19, and new, save,
  delete and duplicate of K39
- [ADR-0141](../../decisions/0141-calendar-lives-in-mail-and-opens-full-from-a-button.md),
  [ADR-0144](../../decisions/0144-a-calendar-conflict-merges-details-and-stops-on-time.md),
  [ADR-0171](../../decisions/0171-this-and-future-keeps-deleted-dates.md),
  [ADR-0172](../../decisions/0172-only-a-new-time-asks-people-again.md),
  [ADR-0196](../../decisions/0196-one-shape-for-every-change-of-a-calendar-object.md),
  [ADR-0198](../../decisions/0198-a-refused-calendar-write-waits-for-the-user.md)
- The web client's `EditorMixin.js`, `EditSimple.vue`, `EditFull.vue` and
  `store/calendarObjectInstance.js`

## You own

`NextcloudMail/Views/EventEditor/**` except `Attendees/**` (WS-54), and its tests. May extend
`NCMailCore/Calendar/**` where the engine lacks something. Replaces
`App/Calendar/CalendarEventSummary.swift`.

## Build

First commit: this brief and the screens in `docs/product/ux-spec.md`.

- `EventEditing`: `shell.editor`, `CalendarViewState.newEvent`. A popover on the event, a place in
  the agenda panel, and a sheet for all details; an option to go straight to the sheet.
- Every field of the web's editor: title, calendar by login, start and end with a zone each, all-day,
  repeat, location, description, status, visibility, free or busy, categories, colour, reminders,
  attachments.
- Duplicate, export, copy link, delete. Read-only, attendee and cancelled states. An attendee's
  answer.
- Saving asks the scope as the web does and says who is notified. Two versions of an event are shown
  side by side. Closing with changes asks.
- `VTIMEZONE` for every zone an object names and does not carry.
- `EventSeed` for whoever opens the editor on something: a message, a contact, an `.ics`.

## Acceptance

- Tests: every field round-trips with untouched lines byte for byte the same; each scope; repeat
  rules equal to the web's text and expanded by the engine; the written `VTIMEZONE` equals the system's
  zone over both changes; all-day to timed and back; permissions; closing and conflicts; seeds.
- Hosted: typing into the editor changes the mirror's row.
- Live once: create, each scope, move, attachment, delete.
- Pictures of the quick and the full editor in each state, light, dark and right to left.

## Out of scope

Finding attendees, free/busy, rooms and Talk (WS-54). Dragging in the grid and tasks (WS-52). Where
the preferences are set and sent to the server (WS-59).

## Report

Also: the slot and the properties WS-54 attaches to, and what WS-56 needs to replace its two sheets.
