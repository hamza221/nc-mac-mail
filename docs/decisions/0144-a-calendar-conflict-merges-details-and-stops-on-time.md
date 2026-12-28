<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0144: A calendar 412 merges details, and asks when both sides moved the event

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** v3 calendar plan, confirmed by WS-50 on the dev server

## Context

A contact write that meets a 412 reapplies the edited properties and the local value wins
([ADR-0082](0082-contact-writes-reapply-per-property.md)). An event is not a contact card: one
object holds several components, times depend on each other, and a PUT that changes them
emails every attendee. "Local wins" on a meeting the organiser just moved sends people to the
wrong hour.

## Decision

- The unit is a property of one component, named by UID and `RECURRENCE-ID`.
- On a 412, refetch and reapply our edited properties onto the server's object, then PUT once
  with the new ETag. Text, colour, reminders and similar: local wins, as for contacts.
- **Timing is one group:** `DTSTART`, `DTEND`, `DURATION`, `RRULE`, `RDATE`, `EXDATE`. If both
  sides changed it, the row is parked at once and the event shows both times to choose from.
- Attendees merge by address, so two people's answers do not overwrite each other.
- "This and future" is one queue row with two bodies. The new series is sent first, then the
  shortened original. Both PUTs are repeatable.
- Moving to another calendar of the same login is WebDAV `MOVE`, as the web does. Between
  logins it is a copy and a delete, and is refused when the event has attendees.
- Creating an event sends `If-None-Match: *`. ADR-0093's same-UID recovery stays, for
  answering an invitation only.

## Consequences

- Two people editing notes and time on one event both keep their change.
- A same-time conflict needs the user. That is rare, and guessing is what does the damage.
- An interrupted "this and future" can briefly show duplicates, never a gap.

## Alternatives considered

**Local always wins, as for contacts.** Silently reverses a reschedule, by email.

**Server always wins.** Throws away an offline edit without saying so.

## Revisit when

Parked time conflicts turn out to be common, or the server supports scheduling tags.
