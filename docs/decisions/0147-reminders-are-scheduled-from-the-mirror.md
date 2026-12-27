<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0147: Reminders are scheduled on this Mac from the mirror, not relayed from the server

**Status:** Accepted — confirmed by WS-58 ([ADR-0220](0220-reminders-ring-for-whom-the-server-rings.md))
**Date:** 2026-12-24
**Decided by:** v3 calendar plan, to be confirmed by WS-58

## Context

The server turns a `VALARM` into a Nextcloud notification or an email. We already poll server
notifications, for the Mail app only ([ADR-0098](0098-new-mail-notifications-gate-on-the-inbox-enumeration.md)).
Relaying calendar ones the same way would be late by up to a poll and silent offline, which is
when a reminder matters most.

## Decision

- The app expands alarms from the mirror and hands the next 48 hours, up to a fixed cap, to
  `UNUserNotificationCenter`. They fire on time, offline, and when the app has quit.
- The plan is recomputed after a sync that changed events, a local edit, a wake, a time zone
  change, and once a day.
- Only `DISPLAY` and `AUDIO` alarms. `EMAIL` alarms belong to the server.
- No reminder for a declined or cancelled event, a completed task, or a calendar with
  `disable-alarm-notifications`.
- Calendar notifications from the server are not shown as banners, so nothing appears twice.
- Actions: Join (when the event has a call link), Snooze, Open.

## Consequences

- With the app closed for more than 48 hours, later reminders do not fire on this Mac. The
  server's still reach the user's other devices.
- Snoozing is local. Web and phone still ring.

## Alternatives considered

**Relay the server's notifications.** Late and online only.

**A login item that is always running.** Covers the closed-app case at the cost of a second
process with credentials. Not before someone needs it.

## Revisit when

Users miss reminders because the app was closed, or the server adds push for them.
