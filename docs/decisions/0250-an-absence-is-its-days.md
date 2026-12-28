<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0250: An absence is its days, from one route

**Status:** Accepted, supersedes the route in ADR-0247
**Date:** 2026-12-28
**Decided by:** WS-60, on the answers of Nextcloud 36

## Context

Two parts of the app asked for the same absence in two ways. The event editor read
`outOfOffice/{userId}`: the first and the last day, whenever that is. The composer read
`outOfOffice/{userId}/now`: two instants, and only while the absence is on. There were two types, two
endpoints and two rules for "is away".

The instants are midnights where the person who is away lives. Written as a date elsewhere, 23:59 of the
12th in Auckland is the 12th at noon in Berlin, and 23:59 of the 12th in Honolulu is the 13th.

## Decision

- `outOfOffice/{userId}` is the only route, `PersonAbsence` the only type.
- The days are read on the reader's clock, as an all-day event is. Somebody is away on the first day, on the
  last, and on those between.
- The composer says nothing about an absence that is over or still to come. The event editor compares it with
  the day of the event.

## Consequences

- "Away until 12 January" is the 12th for everybody.
- Around midnight, somebody in another zone can be called away some hours early or late.
- The rows stay two: the composer's by user, the editor's by address with the time zone beside it.

## Alternatives considered

**Only `/now`.** It cannot answer for a meeting next week.

**Both, behind one type.** The two shapes have no field for the time in common.

## Revisit when

The server keeps more than one absence for a person.
