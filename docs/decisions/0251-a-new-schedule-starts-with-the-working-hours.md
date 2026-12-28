<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0251: A new appointment schedule starts with the working hours, and does not wait for them

**Status:** Accepted
**Date:** 2026-12-28
**Decided by:** WS-60, from the web client's `AppointmentConfig.createDefault` and the personal settings page

## Context

The web client starts a new schedule with the hours from Personal settings ▸ Availability, and with Monday to
Friday, 9 to 17, for whoever has set none. The hours are a `VAVAILABILITY` in a property of the scheduling
inbox. The app has to ask for it.

## Decision

- They are a `serverResult` row of the kind `workingHours`, asked for when a new schedule opens and kept for
  an hour.
- The sheet opens at once with what the row says, or with the usual hours. An answer that comes later takes
  their place only while nobody has touched the hours.
- Read is what the settings page writes: `AVAILABLE` parts that repeat weekly on some days, in one time zone.
  Anything else in it is left out. When nothing is left, the usual hours stay.
- The hours keep the time zone they were set in (ADR-0236).

## Consequences

- The first new schedule on a slow connection can change its hours a moment after it opened.
- Somebody who took all days away in the settings starts with the usual hours, not with an empty week. The
  web client starts with an empty one, in which nobody can book.

## Alternatives considered

**Waiting for the answer.** A sheet that opens after a second, for a value that rarely changes.

**Using them for "free times" as well (ADR-0246).** Those are offered to somebody outside, and the rule is
written next to the button. It can follow later without changing this.

## Revisit when

The server has a route for the availability, or lets clients write it.
