<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0217: A date is shown only when the message names one

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-56, on trying `NSDataDetector` with English, German and French sentences

## Context

A chip under the header names the date a message is about and moves the agenda panel there. A wrong one
is worse than none. `NSDataDetector` finds dates in many languages on this Mac, but it was made to
underline them, not to know which one matters, and it counts from now: "Thursday" in a letter from March
becomes this week's.

## Decision

- Only the subject and the sender's own words are read. Quoted messages, signatures, links and the
  headers above a forwarded letter are left out (`MessageOwnText`).
- The detector's answer is read by kind. A date with a month takes its year from the day of sending. A
  weekday and "tomorrow" are counted from that day. A time alone is no date.
- "Until 14 January", "before", "due": the detector returns the stretch from this moment to then. The
  date named is its end.
- Dates still to come come before those that are over. If more than one day is left, there is no chip.
  Two times on one day make the day.
- No chip for what can be read in two ways ("03/04/2027"), for a weekday that does not fit its date, for
  repetition ("every Thursday"), for "next Friday", which people mean differently, and for more than two
  years ahead.
- An invitation in the message is what it is about, whatever the text says.
- It runs off the main actor on at most 20,000 characters.

## Consequences

- Many messages that name dates show no chip. That is the intended side to be wrong on.
- English, German and French are tested. In other languages the detector may find a date with a month;
  weekdays and "tomorrow" are only as good as its own words.
- The text stays on this Mac ([ADR-0148](0148-calendar-integrations-suggest-and-never-act.md)).

## Alternatives considered

**A chip per date.** A newsletter would have twenty, and the panel can only go to one.

**The first date.** In "not the 14th but the 15th" it is the wrong one.

**The server's language model.** Mail would leave for a guess, and most servers have none.

## Revisit when

The system offers a detector that takes a reference date.
