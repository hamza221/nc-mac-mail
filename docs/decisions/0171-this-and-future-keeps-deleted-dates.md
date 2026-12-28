<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0171: "This and future" keeps deleted dates deleted, and starts over on changed ones

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-45, from reading `createRecurrenceException` in `@nextcloud/calendar-js`

## Context

"This and future" ends the series before the chosen occurrence and makes a second object. The
web client removes every `EXDATE`, `RDATE` and override from the second one. So a meeting on
24 December that the user deleted comes back when they rename the series from 1 December on, and
invited people are asked to come.

## Decision

- Later `EXDATE`s and `RDATE`s move into the new object. When the start moved, `EXDATE` and
  `UNTIL` move by the same distance on the clock.
- Later overrides are not copied, as on the web: the edit is for all of them.
- The rest is the web's: new UID, `RELATED-TO;RELTYPE=SIBLING` on both objects, `SEQUENCE:0`, and
  a `COUNT` reduced to what remains. All-day series end with a date and others with UTC.
- Everybody but the organiser is asked to answer, because a new UID is a new invitation.

## Consequences

- The same edit made here and on the web can differ by the deleted dates. Ours has fewer
  meetings.
- An occurrence that was moved on its own loses that move, on both clients.

## Alternatives considered

**Exactly the web's behaviour.** Bringing back what somebody deleted is a bug to copy.

**Copy overrides too.** Then "this and future" would leave some future occurrences as they were.

## Revisit when

calendar-js keeps exceptions, or decides about overrides differently.
