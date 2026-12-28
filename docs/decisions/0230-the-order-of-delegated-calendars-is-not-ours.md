<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0230: The order of delegated calendars is not ours to change

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-55

## Context

`calendar-order` is a property of a calendar for the user in whose home it is. A calendar shared with the
login has an entry in the login's own home, so its order there is the login's. A delegated calendar is
the delegator's own, and so is its order.

## Decision

- The calendar list can be ordered within a group: own, shared, Deck, tasks, subscriptions. By dragging,
  and with "Move Up" and "Move Down" for the keyboard and VoiceOver.
- A move writes one numbering over all calendars in the login's own home, group after group, and only for
  those whose number changes. It is queued like every edit.
- Delegated calendars cannot be moved. They keep the order the delegator gave them.

## Consequences

The web client shows the same order, since it sorts by the same property.

## Alternatives considered

**Order delegated calendars as well.** It would rearrange the delegator's own list, in the web client too.

**Keep their order on this Mac.** A second kind of order that no other client knows.

## Revisit when

The server keeps an order per delegate.
