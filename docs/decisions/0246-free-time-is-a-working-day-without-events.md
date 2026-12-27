<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0246: Free time is a working day without events, and is for oneself

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-61

## Context

"Plan Time for This Message" needs the next free gap, and "Insert Free Times" the gaps of a day. The app
does not know when somebody works. The server has working hours (`calendar-availability`), which few users
set and this app does not mirror.

## Decision

- Busy is what ADR-0216 says, in every login. An all-day event that is not marked free takes the day.
- Working hours are 9:00 to 17:00 on the user's clock. Weekends are the ones of the user's region.
- A gap starts on the quarter hour and has half an hour at least. Planning takes the first half hour of the
  first gap within two weeks. Without one the editor opens without that time.
- Planned time invites nobody. The person who wrote the message is not asked to join the user's desk work.
- The gaps are read from the mirror when they are asked for. The events on screen may still be the last
  day's while a new day is being read.

## Consequences

- Somebody who works evenings gets the wrong suggestion, and changes it in the editor that opens anyway.
- Times picked by hand in the day may lie at any hour.

## Alternatives considered

**The whole day.** The next free half hour would be at midnight.

**Reading the availability from the server.** Worth it once Settings shows it. A second source would then
replace the two constants in `FreeTime`.

## Revisit when

The app mirrors the user's availability.
