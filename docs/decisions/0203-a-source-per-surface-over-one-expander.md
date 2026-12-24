<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0203: Each calendar surface has its own events source, over one shared expander

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-51

## Context

The panel shows a day while the full view shows a month, and there may be more calendar windows. The
plan speaks of one events source. One source has one range.

## Decision

- `CalendarEventsSource` belongs to a surface: one range, one observation, one snapshot.
- `CalendarExpander` is one actor for the app. It keeps expansions by object, content version, zone
  and range. Colours, names and the user's answer are applied afterwards, so changing them parses
  nothing.
- Every request has a number, and only the answer to the last one is used. The snapshot on screen
  stays until then.
- The user's own answer is read from the occurrence's attendee line, matched with the login's
  addresses that the mirror stores. Without those the mirror's column for the whole object is used.
- A series with an unsupported rule, or one that was cut short, is reported in the snapshot and shown
  under the grid.

## Consequences

- The same object is expanded once for the day and once for the month.
- A series that was cut short says so on every page it could be on, even if nothing of it is there.
- The mirror's key for the addresses is spelled in two places until WS-49 is merged.

## Alternatives considered

**One range that covers every surface.** Paging the year view would expand twelve months for a panel
that shows one day.

**Expanding in the store.** The store does not know the rules of recurrence, on purpose.

## Revisit when

Expanding shows up in a measurement of paging.
