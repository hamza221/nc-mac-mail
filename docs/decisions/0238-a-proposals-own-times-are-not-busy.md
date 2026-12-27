<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0238: The times a proposal holds do not make its people busy

**Status:** Accepted, extends [ADR-0226](0226-the-events-own-time-is-not-busy.md)
**Date:** 2026-12-27
**Decided by:** WS-57, from `ProposalService.php`

## Context

The form of a proposal shows when its people are busy, from the rows an event uses (WS-54). Once a proposal
is sent, the server puts a tentative event with all its times into the calendars of the participants who are
its users. Opened again, a proposal would find all of them "maybe busy" at each of its own times.

## Decision

- A stretch that is one of the sent proposal's times, or several of them that touch or overlap, is taken to
  be the proposal. The times as they were sent count, not those being typed.
- Every participant is asked about, those outside the server too. The web client leaves them out without a
  word; here they are "not known".
- The week shown and the one after it are asked about, again when the people or the week change. A time on
  another day says that it has to be shown first.
- A group or team is added as its members. The server emails every participant, and nothing reads the
  address of a group.

## Consequences

- Something else at exactly a proposed time is hidden behind it, as with an event.
- Where a held time overlaps a real event, the rest of it is still drawn as a "maybe".

## Alternatives considered

**Asking about every proposed day.** Times months apart would each be a request, for days nobody looks at.

**Asking only about users of the server, as the web does.** We know who is one from the system address book,
which an administrator can hide. Somebody could then be busy without being shown.

## Revisit when

The server can leave out one event when it is asked.
