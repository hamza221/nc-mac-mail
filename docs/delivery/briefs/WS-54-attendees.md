<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-54 — Attendees, free/busy, rooms, resources, Talk

**v3 wave 4, after WS-46 and WS-53. Size: L.**

## Goal

Type a name and the person is invited; see at once whether the time suits them; pick one that does.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md)
- Your rows in [../../product/parity.md](../../product/parity.md#calendar): K20 to K25, and the free
  times of I10 in [../../product/calendar-integrations.md](../../product/calendar-integrations.md)
- [ADR-0067](../../decisions/0067-server-results-are-rows.md),
  [ADR-0068](../../decisions/0068-settings-commands.md),
  [ADR-0072](../../decisions/0072-local-first-autocomplete.md),
  [ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md),
  [ADR-0172](../../decisions/0172-only-a-new-time-asks-people-again.md),
  [ADR-0210](../../decisions/0210-the-editor-writes-only-what-changed.md)
- The web client's `components/Editor/Invitees`, `FreeBusy`, `Resources`, `AddTalkModal.vue`,
  `services/freeBusySlotService.js` and `services/talkService.ts`

## You own

`NextcloudMail/Views/EventEditor/Attendees/**`, `EventPeopleSlot.swift`,
`NCMailSync/Scheduling/**`, and their tests.

## Build

First commit: this brief and the screens in `docs/product/ux-spec.md`.

- `SchedulingSync`, one per login: asks for free and busy times, principals, rooms, a person's absence
  and Talk conversations, and writes each answer into a `serverResult` row. Making a conversation is an
  online command. Views only read rows.
- Attendees: find people in the mirror first, then on the server; groups and teams with their members;
  any address. Role, request reply, answer. One line changes, the others stay byte for byte.
- The organiser: the calendar's owner in a delegated calendar, the user or the owner in a shared one.
- Free, busy and not known, for each person at the event's time; suggested times; a sheet with the
  grid's day and week to pick a time in.
- Rooms and resources, where the server has any: search, building, floor, capacity, features, free or
  booked.
- A Talk conversation, new or existing, and the attendees in it, where the server has Talk.
- Whether attendees may forward the invitation, from Nextcloud 34.

## Acceptance

- Typing a name finds a contact and a server user and adds them; the stored event has the right
  `ATTENDEE` and `ORGANIZER` lines; removing works; untouched lines are byte for byte the same.
- Busy, free and unknown look different, and not by colour alone. Unknown is never free.
- A suggested time changes the event's time.
- Every part hidden on a server without it, and shown on one with it.
- Live: invite somebody of the same server and ask for their time.
- Pictures of every state, light, dark and right to left.

## Out of scope

Free times and absence in the composer (WS-61), proposals (WS-57).

## Report

Also: what the dev server cannot show (rooms, Talk), and what WS-57 and WS-61 can call.
