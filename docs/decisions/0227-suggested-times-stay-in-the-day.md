<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0227: Suggested times stay in the day, and nothing moves by itself

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-54

## Context

"When is everybody free" has thousands of answers, most of them at night.

## Decision

- Tried are the time the event has, the same time of day on the next days, and the moment somebody becomes
  free after it, rounded up to a quarter of an hour.
- Kept is what is between 8:00 and 20:00, or in the event's own hours when those are longer, within 8 days,
  not over, and not on a weekend unless the event is on one.
- An all-day event gets other days. An event with times over several days gets no suggestion.
- The quick editor shows three and Find a Time six. A click changes the time in the editor. Nothing changes
  the time without one, a meeting made from mail included.

## Consequences

- A team that works at night has to move the event there first.
- Weekends are those of the Mac's calendar settings.

## Alternatives considered

**The working hours of every guest.** The server gives them as `BUSY-UNAVAILABLE`, which counts here
already. For everybody else they are not known.

**Start a meeting made from mail at the first free time.** People pick a time from the mail, and it would
change under them when the answer comes.

## Revisit when

The app has working hours of its own.
