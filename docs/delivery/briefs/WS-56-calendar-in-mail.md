<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-56 — Calendar in mail

**v3 wave 3, after WS-49, WS-50 and WS-51. Its create flow also needs WS-53. Size: L.**

## Goal

A message that is about a time knows the calendar, and the calendar knows the message.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md), "Calendar in mail"
- Your rows in [../../product/calendar-integrations.md](../../product/calendar-integrations.md):
  I1, I2, I4, I5, I6, I7, I10 (the entry), I18
- [ADR-0141](../../decisions/0141-calendar-lives-in-mail-and-opens-full-from-a-button.md),
  [ADR-0148](../../decisions/0148-calendar-integrations-suggest-and-never-act.md),
  [ADR-0149](../../decisions/0149-calendar-and-contact-writes-belong-to-the-login.md),
  [ADR-0172](../../decisions/0172-only-a-new-time-asks-people-again.md),
  [ADR-0199](../../decisions/0199-an-answer-goes-onto-the-event-the-calendar-has.md)
- WS-34's section in [../../product/ux-spec.md](../../product/ux-spec.md#calendar-in-the-message-view-ws-34)

## You own

`NextcloudMail/Views/Calendar/**` and its tests, the slot on top of the agenda panel, one entry
point each in `Views/Message/**`, `Views/Composer/**`, `Views/Contacts/**` and the contact card, and
the store queries these need.

## Build

First commit: the acceptance text in `docs/product/ux-spec.md`.

- The invitation card on the mirror, by UID: the answer given on any device, what it overlaps with,
  an answer for the whole series or a single date, and what an older, updated or cancelled
  invitation says. Answers go through `CalendarWriter.answer` and nowhere else.
- `AgendaFocus` follows the message: its invitation, or the one date its text names.
- A date chip under the header, with free or busy.
- Waiting invitations of every login on top of the panel, with answer buttons.
- The thread header names its event, and the event lists its thread.
- What changed on a reschedule, and who has answered.
- "Create event" and "Reply with meeting" from a message, "Schedule meeting" from the composer and
  the contact card, and a message dropped on the agenda or the grid. All of them end in
  `EventEditing.edit(_:)`.
- Next and last meeting on the contact card.
- One switch that hides the calendar in mail, stored here and shown in Settings by WS-59.
- WS-34's meeting sheet goes. Task sheet, itinerary cards and `.ics` import stay on the writer.

## Acceptance

- Tests: the overlap rules, an answer for a series and for a date, an older `SEQUENCE`, finding
  dates in English, German and French with things that only look like dates, the panel's focus, the
  thread join, the drop, and mail without calendars.
- Live: alice invites admin on the dev server, the card shows the clash, admin accepts, alice's copy
  says ACCEPTED. An answer given on the server appears on the card.
- Pictures of the card in every state, the chip, the waiting list and the contact card, in light,
  dark and right to left.

## Out of scope

The editor (WS-53). List chips, snooze, send later and hints in the composer (WS-61). Answering an
invitation the user is not on (nextcloud/mail#14578, pull request #22): the address that answers is
chosen in one function, `CalendarInvitation.me(on:addresses:)`, so that it can be merged.

## Report

Also: what WS-53, WS-54, WS-59 and WS-61 can call.
