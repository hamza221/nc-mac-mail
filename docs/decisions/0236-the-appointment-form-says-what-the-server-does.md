<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0236: The appointment form shows the hours in their own time zone, and the two dates the web leaves out

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-57, from `AvailabilityGenerator.php`, `AppointmentConfigController.php` and the web client's form

## Context

Weekly hours are stored as moments with a time zone beside them, and the server offers the time of day
those moments have in that zone. The web client's form shows and edits them on the clock of the browser
and does not show the zone. On a Mac in another zone than the one stored, it shows other hours than the
ones people can book.

The server also keeps a first and a last moment for bookings. The web client's form has no field for them
and, because it does not know them, takes them away with every update. It also cannot empty "Max slots per
day" again.

## Decision

- Hours are shown and edited in the zone they are stored with. The zone is in the form. Changing it keeps
  what the clock says.
- First day and last day are fields. Days are counted in the zone of the hours.
- "Most bookings per day" can be emptied.
- What nobody touched goes back exactly as it came, seconds of a moment included.
- Hours that end before they start cannot be entered. Some that pass midnight exist, because the server
  takes them as moments; it never offers them. They can stay, and are marked.

## Consequences

- The form says what visitors will see, wherever the Mac is.
- Somebody who edits the same appointment on the web afterwards loses the two dates there. That is the web
  client's to fix.

## Alternatives considered

**The same as the web, field for field.** It would show wrong hours after a journey, with nothing on
screen that says why.

**Dropping the two dates as the web does.** An app that knows a value and deletes it is worse than one that
never knew.

## Revisit when

The web client shows the zone, or gets fields for the dates that mean something else.
