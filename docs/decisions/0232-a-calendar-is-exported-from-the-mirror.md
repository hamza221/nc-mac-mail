<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0232: A calendar is exported from the mirror

**Status:** Accepted, follows [ADR-0003](0003-local-first-full-mirror.md)
**Date:** 2026-12-27
**Decided by:** WS-55

## Context

The web client downloads `?export` from the server. The app has every object of every calendar it shows,
as the server stores it.

## Decision

- The file is written from the mirror. It has every object with all its properties, unsent changes
  included, each time zone once, and the calendar's name and colour.
- A calendar that was never synced is refused, since its file would look complete and be empty.
- An object that cannot be read is left out, and the app says how many were.

## Consequences

Export works offline and starts no request. It is as old as the last sync.

## Alternatives considered

**Download `?export`.** It needs a connection, a download outside the sync engine and a second way to
fail, for the same content.

## Revisit when

The mirror stops keeping whole objects.
