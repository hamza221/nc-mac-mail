<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0235: Appointments and proposals are read when the calendar opens, and a change is written from its answer

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-57, from the limits in the Calendar app's controllers and WS-46's recordings

## Context

Appointment configurations and meeting proposals live on the server and have no sync token, no ETag and
no push. Each proposal route allows ten calls a minute per user, whichever client makes them, and a 429
does not say when to come back (ADR-0175). The web client reads the proposals again after every change.

## Decision

`BookingSync`, one per login, keeps each list as one `serverResult` row (ADR-0067).

- A list is read when something that shows it opens: the full calendar, an opened proposal, and later the
  composer's menu. Never on a timer.
- Not twice within ten seconds, and after a 429 not before its window is over.
- A command (ADR-0068) writes the server's own answer into the row. The list is only read again when
  there was none, or when the answer was 404, which means that the list is wrong.
- An answer to a list that crossed a change is thrown away and asked for once more.
- A command is never held back because of an earlier 429: the window is an upper bound, and the user may
  try. The form says until when at the latest.
- The people's voting links, which the server sends the organiser, are not kept.

## Consequences

- Making and changing something costs one call of the ten, so a few changes in a row work.
- Votes are as old as the last opening. The web client is no better, and the server's notification says
  when somebody answered.
- Both lists can be read offline.

## Alternatives considered

**With the calendar's sync, every ten minutes.** Six calls an hour for a list most people never open.

**Reading the list again after each change, as the web does.** Two calls for each, and at the limit a
change that worked would look as if it had not.

## Revisit when

The server gives the lists an ETag or pushes changes to them.
