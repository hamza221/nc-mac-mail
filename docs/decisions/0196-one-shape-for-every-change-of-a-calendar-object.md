<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0196: Every change of a calendar object is one shape, and folding adds them up

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-50

## Context

Attendees get an email for every PUT. Somebody who edits, moves and edits a meeting on a train
should cause one. With a kind per action, each pair of kinds needs its own rule.

A write may also be cut off anywhere: between the two PUTs of "this and future", or between a MOVE
and what it leaves in the mirror.

## Decision

A change of an object is: objects to create first, then a MOVE, then a body to PUT. Each part is
optional. Create, update, move, "this and future" and an answer are this with different parts.

- **Folding** adds the later row's parts to the earlier row, which keeps its `before` and ETag. An
  edit, a move and an edit are one MOVE and one PUT. A move there and back sends nothing.
- **A row the server may have seen** still takes later edits, but not a second move, nor the deletion
  of something moved. Those wait as rows of their own.
- **Every step can be repeated.** New names are ours and random, so finding something there means an
  earlier attempt arrived. A MOVE answers 412 when it already happened (measured).
- **A lost answer is not a conflict.** The merge knows the bodies an earlier attempt may have
  written, and does not take them for somebody else's change.
- **The mirror changes in the queue's transaction**, when a row is queued, settled and discarded.
  Contacts still use a second one.
- A row waits while an earlier one about the same object, or about the calendar it is in, is unsent.
- Discarding a row discards what was built on it. What may have reached the server is deleted there.
- To another login: a create in one queue and a delete in the other, in one transaction. The delete
  waits until the copy's own drainer says it arrived. Discarding either discards both.

## Consequences

- One rule set, in `CalendarCollapse`, tested through the queue.
- Rows queued during a request get the new ETag when it succeeds, so they need no 412.
- 500 imported events: 0.6 s to queue and 1.0 s to drain against a test server that answers at once.

## Alternatives considered

**A folding rule per pair of kinds.** Ten kinds, and the wrong pairs would be found by users.

**Send every row.** One email per keystroke of indecision.

**Wait a few seconds before sending.** Hides the problem online and does nothing for a train.

## Revisit when

The server can be told not to email for one PUT.
