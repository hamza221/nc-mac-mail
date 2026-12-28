<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0228: Whoever is to join a Talk conversation waits in a row

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-54

## Context

An event with a conversation keeps its people in it: whoever is invited is added. The web client does that
at the moment of saving. Here the event may be saved offline, and goes out with the queue.

## Decision

- After a save, the addresses of the guests go into one `serverResult` row per login, by conversation, and
  are sent when there is a connection, also after a restart.
- Users of the server are added as users. The others are added by email, to a public conversation only.
- Everybody leaves the row once they were added, one by one. The row is always changed in one transaction,
  because two events can be saved at the same time.
- No connection, 401, 429 and 5xx are worth another try. It comes after the waits of the mutation queue, two
  seconds to ten minutes, or when `Retry-After` says. A 5xx about one person or conversation does not stop
  the others; the rest ends the round.
- Nobody is taken out of a conversation when they are taken off the event, as on the web.
- Making a conversation needs a connection ([ADR-0068](0068-settings-commands.md)).

## Consequences

- The row is work to do and not an answer, unlike the others in that table. Emptying the table loses it.
- An address or a conversation the server refuses with any other status is dropped, not tried for ever.

## Alternatives considered

**An operation in the mutation queue.** The queue is about rows of the mirror and undoes them after a
failure. There is nothing here to undo.

## Revisit when

A second thing needs to wait like this.
