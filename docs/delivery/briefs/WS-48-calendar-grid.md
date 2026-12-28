<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-48 — Calendar grid

**v3 wave 1, no dependencies. Size: XL.**

## Goal

The five calendar views as one reusable component that knows nothing about mail or CalDAV, and
that also works as the narrow day view beside a message.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/overview.md](../../architecture/overview.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md), including the measured table
- Your rows in [../../product/parity.md](../../product/parity.md#calendar)
- [ADR-0145](../../decisions/0145-the-calendar-grid-is-ours.md), [ADR-0141](../../decisions/0141-calendar-lives-in-mail-and-opens-full-from-a-button.md)
- [../../reference/ui-components.md](../../reference/ui-components.md) and [../../product/ux-spec.md](../../product/ux-spec.md)

## You own

`NextcloudMail/CalendarGrid/**` and its tests.

## Build

First commit: the views, states and gestures in `docs/product/ux-spec.md`.

- Values in, intents out, as ADR-0145 lists them. Importing `NCMailStore` is a review failure.
- Day, week, month, year and list, plus a **compact day** at 260 points wide for the agenda
  panel, with a dashed "proposed" style for an invitation not yet answered.
- Overlap columns, multi-day rows, "+N more", all-day area, now line, week numbers, optional
  weekends, density, first weekday from the system.
- Create by dragging, move, resize from both ends, drop from outside. Escape cancels.
- Every event style in the web's legend, each with a non-colour cue.
- Keyboard: arrows move, Shift extends a range, Return opens or creates. VoiceOver reads day,
  then events in order with title and time.
- A playground scene, debug builds only, with a generated busy year.

## Acceptance

- Layout tests: ten overlapping events, one crossing midnight, a multi-day over a weekend,
  and a daylight-saving day of 23 and of 25 hours.
- Scrolling the busy week: record the frame time in Instruments.
- Right-to-left, dark mode and increased contrast checked in the playground, with screenshots.

## Out of scope

Real events (WS-52), the panel around the compact day (WS-51), the editor (WS-53).

## Report

Also: whether SwiftUI was enough, with the numbers.
