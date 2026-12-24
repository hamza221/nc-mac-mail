<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0197: A deleted calendar is hidden until the server agrees

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-50

## Context

Discard has to put back exactly what was there. For a deleted calendar that is every event in it,
and `calendarObject` rows go with their calendar.

## Decision

- `calendar.isRemoved`, in a migration of its own. No query returns such a calendar or its events.
- Deleting sets it, Discard clears it, and the row is deleted when the server has agreed.
- A list merge keeps the flag. The server still lists the calendar while the deletion waits.
- Edits still waiting inside the calendar are set aside, not folded in. They go when the deletion
  succeeds and wait again when it is discarded.

## Consequences

- Deleting and discarding cost one row whatever the size of the calendar.
- A new query over `calendar` has to leave removed ones out.

## Alternatives considered

**Copy the events into the queue row.** Ten megabytes of JSON for a large calendar, read again on
every pass.

**Fetch them again after a Discard**, as address books do. The events are gone until there is a
network, and edits that were still waiting are lost.

## Revisit when

Address books get the same treatment.
