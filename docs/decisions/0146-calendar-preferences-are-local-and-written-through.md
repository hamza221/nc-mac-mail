<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0146: Calendar preferences live on this Mac and are written to the server, which cannot be read

**Status:** Proposed
**Date:** 2026-12-24
**Decided by:** v3 calendar plan, to be confirmed by WS-59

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
- When the user changes one here, it is also queued to every login, so the web follows.
- Nothing is sent before the user changes something, so installing the app never resets the
  web calendar.
- Settings says: "Changes made on the web do not appear here."
- The missing GET goes to `docs/feedback/server-findings.md`. It is a small upstream change.

## Consequences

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
