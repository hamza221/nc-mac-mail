<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-61 — Calendar-aware mail

**v3 wave 4, after WS-52, WS-53, WS-56 and WS-57. Size: L.**

## Goal

Mail knows when you are busy: in the list, while you triage, while you write, and before you go away.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md), "Calendar in mail"
- Your rows in [../../product/calendar-integrations.md](../../product/calendar-integrations.md):
  I3, I8, I9, I11, I12, I13, I14, I15, I16, I17, I19, I20, I26
- [ADR-0148](../../decisions/0148-calendar-integrations-suggest-and-never-act.md),
  [ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md),
  [ADR-0215](../../decisions/0215-the-card-shows-the-event-the-calendar-has.md) to
  [ADR-0219](../../decisions/0219-one-switch-hides-the-calendar-in-mail.md)
- [WS-56](WS-56-calendar-in-mail.md), whose readings, busy rule and event seeds you use

## You own

`NextcloudMail/Views/CalendarHints/**` and its tests, one entry point for each hook in the catalogue, the
store queries these need, and the `absence` kind of server result.

## Build

First commit: the acceptance text in `docs/product/ux-spec.md`.

- **List.** The chip of an invitation, read for the whole window at once and never per row, by the rules
  of the invitation card. Answers in the row's menu.
- **Triage.** Snooze until after a meeting or until the morning of an event. Plan time: the editor at the
  next free gap.
- **Files.** A message's files go onto the event it is about, through the editor.
- **Composer.** A day beside the text with times to pick, the text they become, the line about a clash,
  the line about somebody who is away, booking links, proposals, and send-later times around a meeting
  with a recipient.
- **People.** A meeting with a team. A birthday leads to the contact.
- **Away.** An all-day away event and the autoresponder offer each other, for the same days.

## Acceptance

- Each row works in a hosted test through its real entry point, says nothing when it does not know, and is
  gone when the calendar is hidden in mail.
- The message list's queries measured before and after with 50,000 messages.
- The absence decoded from a recorded answer, shown on a server that has it and hidden on one that does not.
- Pictures of every addition in light, dark and right to left.

## Out of scope

Free times of other people (WS-54): only the user's own calendars are looked at. Settings (WS-59).
Appointments and proposals themselves (WS-57).

## Report

Also: what the list costs, and which rows are partial.
