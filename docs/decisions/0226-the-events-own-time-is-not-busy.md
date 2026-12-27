<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0226: The event's own time is not busy, and unknown is not free

**Status:** Accepted, refines [ADR-0067](0067-server-results-are-rows.md)
**Date:** 2026-12-27
**Decided by:** WS-54

## Context

The server's answer about busy times does not say which event a stretch comes from. After an event is
saved, all its guests are busy at its time because of it. The web client shows them as busy. For addresses
the server does not know, and while offline, there is no answer.

## Decision

- A busy stretch with exactly the start and end the event was saved with is taken to be the event.
- Free, tentative, busy, away, asking and not known are separate states, each with a sign and words. Not
  known never becomes free: not in the summary, not for rooms, not in the filter "Free only".
- Times that suit everybody are worked out from those who are known, and the others are named.
- There is one row for each address and range. The range is the week shown and the one after it. A row
  is asked for again after 60 seconds.

## Consequences

- Another event at exactly the same time is hidden behind this one.
- Two events that touch become one longer stretch on some servers. It then counts as busy.

## Alternatives considered

**Leave the event out in the request.** Apple's `X-CALENDARSERVER-MASK-UID` does that. Neither sabre/dav nor
the server's `dav` app reads it.

**One row for the whole answer.** Adding a guest would ask about everybody again.

## Revisit when

The server can leave out one event.
