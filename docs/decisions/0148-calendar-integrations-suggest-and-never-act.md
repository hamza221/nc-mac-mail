<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0148: Calendar integrations read the mirror, suggest, and never act on their own

**Status:** Proposed
**Date:** 2026-12-24
**Decided by:** product owner for going beyond the web (2026-12-24); the rules are proposed by the v3 calendar plan

## Context

The product owner wants the calendar woven into mail, also where the web clients have nothing.
There is no reference to copy, so there is also nothing to stop these features from becoming
slow, noisy or surprising. The catalogue is
[calendar-integrations.md](../product/calendar-integrations.md).

## Decision

- **Local first.** An integration is a query over the mirror, so it works offline and adds no
  waiting. The two that need the server (free/busy and a recipient's absence) are cached rows
  and simply stay hidden without an answer.
- **It suggests.** Nothing creates, changes, answers or sends without a click.
- **It is quiet.** One line at most per surface, no dialogs, never in the way of reading or
  sending. Without calendars in the account, mail looks exactly as it does today.
- **It can be turned off.** One switch hides the calendar in mail; the full view stays.
- **Mail text stays on this Mac.** Dates are found with `NSDataDetector`, not by a service.
- **The join is the UID.** A thread and its event are linked by the invitation's UID, which
  every mirrored body already holds. Events made from a message carry an `ncmail:` link, or
  the web's message link when the event has attendees.

## Consequences

- Most of the catalogue is cheap once objects are mirrored, because it is one more observation.
- Joining by UID needs a column: `schedulingJSON` is text today. WS-47 adds and backfills it.
- Date detection guesses wrong sometimes. A chip that can be ignored keeps that harmless.
- These rows have no web behaviour to compare with, so each one needs its own written
  acceptance in the UX specification before it is built.

## Alternatives considered

**Stop at the web's features.** Then the only gain over two browser tabs is speed.

**Let AI read messages and create events.** The server's `eventData` already helps to prefill
a meeting. Creating without asking is where trust is lost.

## Revisit when

Users ask for automation of a specific suggestion they always accept.
