<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0234: A share counts when the server lists it

**Status:** Accepted, extends [ADR-0068](0068-settings-commands.md)
**Date:** 2026-12-27
**Decided by:** WS-55

## Context

The server answers 200 to a share it did not make, when sharing is limited to groups or the person is not
allowed (`dav-calendar-share-ignored-ws55.txt`). The web client shows such a share until the next reload.

## Decision

- After every share, change, removal and publication the app asks for that one calendar again and writes
  the answer into the mirror. The sheets read the mirror.
- When the answer lacks the share, the command failed, and the sheet says that the server did not share.
- A calendar is asked for by itself, and then names no owner. A published one lists its owner among the
  people, who is recognised by the calendar's address and left out.

## Consequences

One more request per change. What the sheet shows is what the server has.

## Alternatives considered

**Trust the 200.** It tells the user that somebody can see a calendar who cannot.

**Wait for the next sync.** The sheet would stand still for up to a minute.

## Revisit when

The server refuses such a share with an error.
