<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0233: The holiday calendars are the web app's list, and the administrator's own list is left out

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-55

## Context

The web client offers holiday calendars from a file in its source, `src/resources/holiday_calendars.json`.
It names feeds of Thunderbird by country. Administrators can add calendars with the setting
`publicCalendars`. The server puts that list only into the state of the web page
(`CalendarInitialStateService.php`). No API answers it.

## Decision

- The app ships the file unchanged, from nextcloud/calendar at `c5844405a`: 86 calendars,
  AGPL-3.0-or-later, "2023 Nextcloud GmbH and Nextcloud contributors", recorded in `REUSE.toml`.
- Subscribing is the usual queued subscription. The server downloads the feed, not the app.
- The administrator's list is left out. This is an exception to parity (ADR-0140).

## Consequences

The file ages with the app. A feed that moved shows as a subscription that cannot be refreshed. It should
be compared with the web app's before each release.

## Alternatives considered

**Read the administrator's list out of the page.** The page needs a browser session, and its state is no
interface.

**Fetch the file from GitHub.** A request to a third party for a list that changes once a year.

## Revisit when

The Calendar app answers `publicCalendars` through an API.
