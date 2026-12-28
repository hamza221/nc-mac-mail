<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-46 — CalDAV and Calendar app API surface

**v3 wave 1, no dependencies. Size: L.**

## Goal

Every request the calendar needs exists as a typed call with a recorded fixture.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/overview.md](../../architecture/overview.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md), including the measured table
- Your rows in [../../product/parity.md](../../product/parity.md#calendar)
- [ADR-0068](../../decisions/0068-settings-commands.md), [ADR-0076](../../decisions/0076-sync-truncation-is-a-flag.md), [ADR-0080](../../decisions/0080-recorder-scratch-lifecycles-and-send-to-self.md)
- [../../architecture/networking.md](../../architecture/networking.md), the DAV section

## You own

`NCMailNet/DAV/**`, `NCMailNet/Endpoints/Endpoints+Calendar.swift`, their models in
`NCMailCore/Models/Calendar/**`, and the calendar section of `Scripts/record-fixtures.sh`.

## Build

- **Calendar home** with the webcal header: sync token, enabled, order, colour, transparency,
  time zone, shares, sharing modes, publish URL, source, default reminders, muting. A missing
  property is reported as missing, never as "not supported": the two look the same.
- **Objects:** `MOVE`, and `If-None-Match: *` on create.
- **Collections:** create with components, subscribe, unshare, publish and unpublish, birthday
  calendar.
- **Trash bin:** list by REPORT, restore, delete, retention.
- **Principals:** addresses, schedule outbox, delegation groups in both directions, search for
  users, rooms and resources.
- **Free/busy** POST to the outbox, with a status per attendee.
- **Calendar app:** appointment configurations, proposals, `config/{key}`, publish email.
  **Talk:** list and create rooms, add participants.
- **Server snapshot** ([ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md)):
  capabilities and the user's app list in one call, and `ServerFeature`, the table of minimum
  versions and app checks from [server-features.md](../../reference/server-features.md).
- Series with their server expansion, for WS-45.

## Acceptance

- One decoding test per call against a recorded fixture. No hand-written ones.
- Every `ServerFeature` is tested on the release before it, on its first release, without its
  app, and with no snapshot at all. A failed snapshot keeps the previous one.
- A 429 from proposals or appointments maps to an error with its retry time.
- Live: each call once against the dev server, scratch objects removed afterwards. Talk and
  rooms are recorded only where the server has them, and the report says so.

## Out of scope

When to call any of this (WS-49, 50, 54, 55, 57).

## Report

Also: the first entry for the unreadable calendar settings in server-findings, with the smallest
upstream change that would fix it.
