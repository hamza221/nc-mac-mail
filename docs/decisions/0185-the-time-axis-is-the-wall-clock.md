<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0185: The time axis is the wall clock, and a timed event of a day or more is a bar

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-48

## Context

A day is 23 or 25 hours long twice a year, and the grid draws seven days side by side against
one column of hours. An axis of elapsed time would put 09:00 on the changed Sunday an hour away
from 09:00 on the Saturday next to it.

A timed event can also be longer than a day. Drawn on the axis, a three-day conference is a
full-height column on each day, and halves the width of everything else on them.

## Decision

- The axis has 24 rows on every day, and an event is placed by its wall-clock times. The hour a
  day skips is hatched. The hour that happens twice is drawn once.
- An event that ends at an earlier wall-clock time than it started, because the clocks went back
  in between, is drawn at its real length from its start.
- Overlap is decided on what is drawn, not on instants. Two events in the two 02:30s do not
  overlap in time, but they would cover each other.
- Moving an event keeps its elapsed length; only its start is a wall-clock time.
- A timed event of 24 hours or more is drawn with the all-day bars, with its start time on it. It stays a
  timed event: dragging it moves whole days and keeps its times.

## Consequences

- Hours line up across a week, and hit testing is one division.
- On the 25-hour day an event of an hour from 02:30 to 02:30 is drawn at the minimum height. Its
  tooltip and VoiceOver label give the times, but they do not say which of the two 02:30s is meant.
- A long event on the axis cannot be resized to the minute by dragging. The editor can.

## Alternatives considered

**25 rows, or 23, on the changed day.** Right for a day view, and wrong next to six other days.
The web client keeps 24 rows too.

**Long timed events as full columns,** as the web client draws them. It costs the most width on
exactly the days that are busiest.

## Revisit when

Someone who works nights reports the repeated hour as unusable.
