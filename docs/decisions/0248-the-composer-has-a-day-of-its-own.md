<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0248: The composer has a day of its own, and its hints cannot stop a message

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-61

## Context

The agenda panel of the main window follows the message there, and has the one event editor (ADR-0213).
Beside a composer it would follow the wrong message, and two of them would fight over the editor.

## Decision

- `ComposerDay` is a second panel over the same parts: month, day navigation and grid. It has its own
  `AgendaFocus`, so it moves on its own and nothing in the main window moves with it.
- It changes no calendar. A drag picks a time for the text, and an event can only be looked at. Whatever
  opens the editor or a proposal brings the main window forward.
- Picked times that touch become one. They are listed under the day, each with a button to take it away:
  a click on one in the grid selects it, as everywhere in the calendar.
- The times are written with their zone, and each with its offset when the clocks change between them. They
  are plain text that the user can change.
- What the text collides with is only said for one certain time (ADR-0217), 0.6 seconds after the last key,
  and never for the event of the message that is answered. Being free is not said.
- All of this is in `ComposerHints`, which `ComposerWarning` does not know. A warning can hold a message
  back, and a hint can not.

## Consequences

- `ComposerHints` holds no shell while the calendar is hidden in mail, and then every part is empty.
- Free times of other people are not looked at. That is the event editor's.

## Alternatives considered

**One panel for both windows.** Shared state, and a jump in one window for a click in the other.

**Picked times as events marked tentative.** They would be in the user's calendar, and on other devices,
for a message that may never be sent.

## Revisit when

People ask for the picked times to be held in the calendar.
