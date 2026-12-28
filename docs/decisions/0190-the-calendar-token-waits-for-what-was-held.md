<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0190: A calendar's sync token does not move past a change that was held back

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-49

## Context

The mirror leaves every object alone that a waiting write covers. The server lists a change once.
If the token moves on while a change is held, and the user then discards their edit, the row goes
back to the old version and nothing ever brings the new one.

## Decision

- A round that left something out because of a waiting write does not store its new token. The
  next pass asks from the old one and skips by ETag what it already has.
- The same holds for an object the server could not deliver (an error 500, or an answer that is not
  XML). It is not asked for again while the app runs, and once more after the next launch.
- An object that arrived and cannot be parsed does not hold the token. It would never be better.
- Waiting writes are read again right before every batch is written. An answer that was on its way
  when the user edited is dropped, also when the edit has been sent in the meantime.
- After a discard or a resolved conflict, `CalendarSync.refresh(calendarIds:)` reads every object
  of those calendars again, whatever the token and the ETags say.

## Consequences

- A parked conflict makes every pass send one small request more for its calendar. On a first sync
  it is a listing of the whole calendar.
- A refresh costs one multiget per 100 objects. Discards are rare, and objects that turn out the
  same are not written.

## Alternatives considered

**Store the token and remember the held paths.** One more list to persist and to keep in step with
the queue.

**Store the token anyway, as `ContactsSync` does.** It has exactly this hole.

**Let the queue name the objects to refresh.** Cheaper, and it needs every place that can put an old
row back to be complete.

## Revisit when

Refreshing a large calendar is noticed, or contacts move to the same rule.
