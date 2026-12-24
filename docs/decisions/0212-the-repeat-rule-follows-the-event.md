<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0212: The repeat rule follows the event to its new day

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-53; differs from the web client

## Context

The web client writes "weekly on Wednesday" when an event on a Wednesday is made weekly. Moving the
event to Thursday leaves the rule. The event then has one date on the Thursday and all others on
Wednesdays, and nobody asked for that.

The web client also writes the end date of a series as a moment on that day, so that the last date can
fall outside it, and keeps the changed dates of a series whose repetition is removed.

## Decision

- A part of the rule that names exactly the event's old day, month or position ("the second Wednesday")
  names the new one after a move. A part that says more, such as Monday and Wednesday, stays.
- It happens where the rule is saved with the time: for a new event, for the first date of a series, and
  for "this and future". For a later date alone there is no rule to follow.
- The last day of a series belongs to it. `UNTIL` is the last second of that day in the event's zone,
  or a plain date for an all-day event.
- "Never" makes one event: excluded, additional and separately changed dates go too.
- The same choices give the same text as the web client, down to the order of the parts.

## Consequences

- Moving a weekly event to another weekday does what it looks like.
- A weekly event on Wednesday that somebody moves to a Thursday on purpose, keeping the Wednesdays, needs
  Wednesday chosen again.

## Alternatives considered

**The web client's behaviour.** Two clients that agree on a surprise.

**Asking.** A question nobody needs in almost every case.

## Revisit when

The web client follows the start as well.
