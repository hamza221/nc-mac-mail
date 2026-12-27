<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0146: Calendar preferences live on this Mac and are written to the server, which cannot be read

**Status:** Accepted, confirmed and corrected by WS-59 (2026-12-27)
**Date:** 2026-12-24
**Decided by:** v3 calendar plan, confirmed by WS-59

## Context

Mail preferences are mirrored rows ([ADR-0088](0088-list-layout-preferences-follow-the-first-login.md)).
The Calendar app's cannot be: it hands them to its own web page and offers only
`POST /v1/config/{key}`. A GET answers 405, and so does the provisioning route (measured).
[ADR-0078](0078-flags-come-from-apis-or-default-on.md) rules out scraping the page.

Settings stored as DAV properties are not affected: visibility, colour, order, default
reminders, transparency, muting and the default calendar can all be read.

## Decision

- View, weekends, week numbers, density, event limit, tasks, declined events, simple editor,
  time zone and default reminders are kept on this Mac, starting from the server's documented
  defaults.
- When the user changes one here, it is also queued to every login whose server has the Calendar app, so
  the web follows ([ADR-0240](0240-calendar-choices-wait-in-the-logins-queue.md)). Only the setting that
  changed is sent.
- The view of the main window is sent like the web does it, under the web's name. The list of a year has
  none and stays here. The unscheduled-tasks panel belongs to a window and is not sent.
- Nothing is sent before the user changes something, so installing the app never resets the
  web calendar.
- Settings says that changes made in the browser do not appear here.
- The missing GET goes to `docs/feedback/server-findings.md`. It is a small upstream change.

## Consequences

- A setting that an older Calendar app does not know is answered 400 and then stays on this Mac.
- The default calendar for invitations is not one of these: it can be read, so it follows the server.
- The two clients can disagree after a change on the web, and we say so.
- Instance switches such as `disableAppointments` or `hideEventExport` cannot be read either.
  They count as on, and the server's refusal is shown, as ADR-0078 decided. Whether the
  Calendar app is there at all is checked first
  ([ADR-0151](0151-server-features-come-from-the-version-and-the-app-list.md)); without it nothing is sent.

## Alternatives considered

**Keep them purely local.** Simpler, but moving to this Mac would then never change the web.

**Scrape the page.** Ruled out by ADR-0078.

## Revisit when

The Calendar app offers a readable config route. These then become mirrored preferences.
