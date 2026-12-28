<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0199: An answer goes onto the event the calendar has

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-50; amends [ADR-0093](0093-a-calendar-write-whose-uid-exists-updates-the-servers-copy.md)

## Context

ADR-0093 writes the invitation from the mail over the server's copy. Answering an old mail therefore
wrote the old details back. It named the mirror as the place to fix that, and now there is one. The
answer also covered the whole object, so an invitation to one date could change the series.

## Decision

- If a writable calendar has the UID, the answer is put onto that event. "Save to" is for new ones.
- Part by part, named by UID and `RECURRENCE-ID`, the newer version is kept: by `SEQUENCE`, then
  `DTSTAMP`. The user's own reminders stay.
- Only the parts the invitation is about are answered.
- When the mirror does not know the event yet and the PUT answers 409, the same is done with the copy
  the 409 names, against its ETag. The optimistic row moves to that path.
- The recovery is for answers only. Importing updates an event the mirror knows, and otherwise a 409
  is a `duplicate` for the user.
- `ICalendar.reply` answers every part of an invitation and keeps its `RECURRENCE-ID`.

## Consequences

- Answering last week's mail no longer undoes yesterday's change.
- An answer drains in one PUT when the mirror has the event, instead of a 409 and a second PUT.
  Sabre sends the organiser a reply for the refused one too (ADR-0093).
- Rows queued by 1.0 as `calendarPut` are still sent, as answers.

## Alternatives considered

**Keep overwriting.** Known to lose details.

**Always keep the calendar's version.** A calendar that missed an update would answer to the old
time.

## Revisit when

Invitations with several UIDs turn up.
