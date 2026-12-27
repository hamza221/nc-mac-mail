<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0224: The widget snapshot carries twenty events, and the widget works out the rest

**Status:** Accepted, extends [ADR-0071](0071-widgets-read-snapshot.md) and
[ADR-0099](0099-spotlight-indexes-the-newest-window-of-the-mirror.md)
**Date:** 2026-12-24
**Decided by:** WS-58

## Context

Unread mail changes when the app syncs. A list of events changes by itself: the meeting ends, the day
does, the Mac lands in another zone. The app may be closed all that time.

## Decision

- The file gets up to 20 events of two weeks, which is what the web dashboard looks at, with title,
  place, times, colour and calendar name, and the number of unread messages.
- The widget shows 7 of them at most. It has a timeline entry for every start, end and midnight, and
  drops what is over.
- An all-day event is stored as a day and becomes a moment in the zone of the widget.
- The version stays 1. The new keys are optional, so the old and the new app read each other's file.
- Titles, places, senders and subjects are marked private in all four widgets.
- Spotlight has the events of a year back and a year ahead, one item per event and not per date. A
  series has no date there.
- Both follow the signed-in logins and the shown calendars, not the rows, which stay after a sign-out
  that keeps the local copy.

## Consequences

- Up to 20 titles and places are in the group container, readable by the user only.
- After two weeks without the app the widget says "No upcoming events".

## Alternatives considered

**Expand series in the widget.** It would need the calendar engine and the objects.

**One Spotlight item per occurrence.** A daily stand-up would be 730 results.

## Revisit when

WidgetKit limits what the timeline may hold.
