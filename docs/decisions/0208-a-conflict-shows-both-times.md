<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0208: A conflict shows both times, on the event and in the footer

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-52; the interface for ADR-0144 and ADR-0198

## Context

A calendar write that needs the user is parked with both versions. Until now it showed as "1 action
waiting", and Retry parked it again.

## Decision

- The event has a warning sign, and its summary leads to the choice. The footer names the number and lists
  all of them. It comes before the footer's other lines, because nothing else there waits for the user.
- Shown are the times, "Yours" and "On the server". For a series it is the first date the two disagree on,
  and how many more there are.
- The buttons say what happens: Keep Mine, Use the Server's, Create Again, Try Again. Closing the sheet
  decides nothing.
- Details other than the time are not compared. They are merged either way (ADR-0144).

## Consequences

- Every reason of ADR-0198 has words and two choices, a change to a calendar itself included.
- A different repeat rule with the same start is said in words, "Repeats on other dates", and not drawn.
- An event nobody can open, because it was deleted here or its calendar is hidden, is only in the footer.

## Alternatives considered

**Ask at once, in a dialog.** The row is parked whenever the network comes back, which may be in the middle
of writing a message.

**Draw both versions in the grid.** Clear for one conflict on one page, and the other time is often on
another page.

## Revisit when

The editor can summarise a rule in words (K14).
