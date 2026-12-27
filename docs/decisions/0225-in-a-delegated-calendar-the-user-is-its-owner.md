<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0225: In a delegated calendar the user acts as its owner

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-54

## Context

A delegate edits the calendar of somebody else. The server sends an invitation only when the organiser is
the owner of the calendar the event is in, and answers only for that owner. The editor wrote the user as
the organiser there, and offered to answer with the user's own line in the delegator's copy.

## Decision

- In a delegated calendar the organiser is the delegator, with the address the calendar sync has mirrored
  and the name of the calendar's owner.
- An event is somebody else's when its organiser is neither the delegator nor the user, or when the
  delegator is a guest of it. The answer goes to the delegator's line.
- A delegator without an address cannot invite anybody, and the section says so.
- When the addresses have not been read yet, the event stays editable, as before.
- In a shared calendar the organiser stays the user, who can choose the owner instead.

## Consequences

- Moving a new event between calendars changes its organiser, and drops one that was chosen.
- A server that never says the address looks like a delegator without one.

## Alternatives considered

**`SENT-BY` with the user's address.** The standard has it. Neither the server nor the web client reads or
writes it.

**The user as organiser.** The server then sends nothing, and nobody would notice.

## Revisit when

The server reads `SENT-BY`.
