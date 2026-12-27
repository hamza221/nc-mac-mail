<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0245: The message list reads its invitations at once, by the card's rules

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-61, on the measurements below

## Context

A row with an invitation says when it is, what the user answered and what is in the way. The invitation
card works that out from three things: the invitation, the other messages about the event, and the copy in
the calendar (ADR-0215). The list is the busiest view of the app and shows sixty rows and more. Most mail
is no invitation.

## Decision

- The chip is not part of the list's query. A second observation asks about every row on screen at once,
  by message id: `MailStore.observeInvitations(messageIds:)`.
- That query first reads which of the rows have an `invitationUID`. None has: it stops there, and it does
  not wake up when a calendar changes.
- The rows of one event share one reading. It is `InvitationReading`, the card's own, off the main actor.
- What overlaps is asked in one further query for all open invitations, by their times and not by the
  stretch between the first and the last. An invitation more than a year ahead says only its answer.
- While that is on its way the chip says "Needs answer", and never that the user is free.
- The chip has a line of its own under the preview. It says "Overlaps" and no title, which the tooltip and
  VoiceOver have. No chip in compact mode, when it is over, and for replies and other people's events.
- An answer from the row's menu goes onto the whole series. Single dates are answered on the card.

## Measurements

50,000 messages in memory, a debug build, best of five (`CalendarHintQueryTests`,
`PerformanceTests`, `CalendarPerformanceTests`):

| | Rows | Time |
| --- | --- | --- |
| The list, flat, before and after | 50 | 0.71 ms, 0.70 ms |
| The list, threaded, before and after | 50 | 1.14 ms, 1.12 ms |
| Invitations, none in the window | 60 / 180 | 0.14 ms / 0.27 ms |
| Invitations, one row in ten | 60 / 180 | 0.77 ms / 1.61 ms |
| What overlaps, two hours half a year apart, 10,000 events | | 4.2 ms |

## Consequences

- The list's own query is unchanged, so a message appears as fast as before and the chip follows.
- A row grows by a line when its chip arrives.

## Alternatives considered

**A join in the list's query.** Every row would pay for it, and every change in a calendar would read the
list again.

**The answer as a column of `message`.** Two writers for one fact: the calendar's sync and mail's.

**One observation per row.** Sixty of them while scrolling.

## Revisit when

A list shows thousands of rows without a window.
