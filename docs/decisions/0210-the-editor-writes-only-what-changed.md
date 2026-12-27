<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0210: The event editor writes only what changed, and keeps a time as a clock reading

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-53, from the web client's editor and the merge rules of ADR-0144

## Context

An event has lines from many clients. An editor that writes the whole event from its fields loses
what it has no field for, and makes everything look edited, which the 412 merge and the server's
emails then believe.

A time in the editor is not a moment. Somebody who types 10:00 and then picks Tokyo means 10:00 in
Tokyo, not the moment that was 10:00 in Berlin.

## Decision

- The editor holds an `EventDraft`, read from the component, and writes the difference between the
  draft and what was read. A line nobody edited stays byte for byte.
- Two versions of an event are joined the same way: the fields edited here go onto the other version.
- `ICalEventTimes` holds two clock readings, each with a zone. A reading is a `Date` as if the clock
  were in GMT, so a date picker set to GMT shows it. Another zone does not move the clock, as on the
  web.
- A `DURATION` stays one while the length is the same.
- An all-day event that gets a time gets it in the Mac's zone. The web client makes it floating, which
  is at another moment for everybody who travels.
- An event that ended at midnight becomes one all-day event, not two. The web client makes two.

## Consequences

- Reminders, colours and categories of other clients survive an edit of the title.
- A field the editor cannot read is shown as it is and written only when the user picks another value.
- The clock that springs over 02:30 lets the user type 02:30. It is read as 03:30, as RFC 5545 says.

## Alternatives considered

**Moments (`Date`) and a zone.** Every change of the zone then has to move both ends back, and a
picker in another zone than the event's is wrong by hours when somebody forgets.

**Writing all fields.** Shorter, and wrong for the reasons above.

## Revisit when

The editor gets a field that spans several lines.
