<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0231: A deleted calendar waits ten seconds in the queue

**Status:** Accepted, extends [ADR-0005](0005-offline-mutation-queue.md)
**Date:** 2026-12-27
**Decided by:** WS-55

## Context

The web client asks for no confirmation, hides the calendar, and sends the request after seven seconds.
Closing the page in that time loses the deletion. Leaving a share and ending a subscription cannot be
taken back on the server, and a trash bin may be switched off.

## Decision

- The app asks first, and says what is lost and for whom: how many events, who loses access, whether a
  public link stops, and what the trash bin keeps.
- Then the calendar is hidden and the deletion queued at once, with its first attempt twelve seconds
  ahead: ten for the line with "Undo", two so that a late click is still in time.
- "Undo" takes the row out of the queue and shows the calendar again, in one transaction that does nothing
  when the drainer has claimed the row. Nothing was sent.
- When the time is over, "Undo" says so and points at the trash bin.

## Consequences

Quitting in the ten seconds deletes the calendar at the next launch. Undo does not survive a quit.
It works offline as every queued write does.

## Alternatives considered

**Send at once and undo by restoring from the trash bin.** Everybody it was shared with sees it go. There
is no such way back for a share or a subscription.

**Undo without a question.** Ten seconds are too short to notice that other people lose something.

## Revisit when

Another queued write needs an undo with a time of its own.
