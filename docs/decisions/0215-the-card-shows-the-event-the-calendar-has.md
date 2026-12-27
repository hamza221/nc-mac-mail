<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0215: The invitation card shows the event the calendar has

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-56, on the mirror of calendar objects (WS-47, WS-49). Supersedes
[ADR-0101](0101-an-answered-invitation-shows-its-buttons-again-once-sent.md)

## Context

ADR-0101 let an answered invitation show its buttons again once the answer was sent, because the event
was not on this Mac. Now it is. But there can be three descriptions of one event: this message's, the
calendar's, and that of a later message whose change the calendar has not heard of.

## Decision

- The card looks the event up by the message's UID in the login's calendars and among the other
  messages about it, and follows both. `InvitationReading` decides what it says, without a view.
- The highest `SEQUENCE` is described, and the calendar's copy on a tie. When that is not this message's
  version, the card says the message is out of date.
- The answer shown is the one on the event in the calendar, wherever it was given. It counts for the
  described version only if that happens at the same time, by the rule of
  [ADR-0172](0172-only-a-new-time-asks-people-again.md): yes to 10:00 is not yes to 15:00.
- A cancellation counts as soon as either the calendar or a message says so.
- A copy that does not name the user, such as one in a calendar shared by the organiser, is not used.
- An invitation to one date of a series is compared with that date, not with the series.
- What changed is the difference to the version before: title, place, and the first time it happens.
- Nothing is shown until the calendars were read, so no button turns into an answer under the pointer.
- An answer is a queued write like any other
  ([ADR-0199](0199-an-answer-goes-onto-the-event-the-calendar-has.md)), and the card changes because the
  mirror did. One the server refused is said on the card, with **Try again** and **Discard**.

## Consequences

- An answer given on the web or on a phone appears here with the next sync, and stays.
- An old mail in the archive tells the truth about today.
- A card cannot say more than the mirror has: until the first sync of a new login it shows the message.
- Two messages with the same `SEQUENCE` and different texts are not told apart. Senders that do not
  raise it break the standard, and the calendar's copy is right then.

## Alternatives considered

**Always show this message, and only take the answer from the calendar.** Then the user accepts a time
that is no longer the event's.

**`DTSTAMP` as a second key.** It changes with every message the server sends, also when the event does
not.

## Revisit when

A server sends updates without raising `SEQUENCE`.
