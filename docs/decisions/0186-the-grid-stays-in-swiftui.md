<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0186: The grid stays in SwiftUI, with one gesture per surface

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-48, on the measurements below

## Context

[ADR-0145](0145-the-calendar-grid-is-ours.md) starts in SwiftUI and moves a view to AppKit if
scrolling a busy week drops frames.

Measured with `CalendarGridRenderingTests/timings()` on a week of 172 events, in a 1,200 × 800
window, compiled with `-O`. The window was off screen and the Mac was busy with other builds.
The number is main-thread time per step: layout, view updates, drawing and commit. It leaves out
what the window server does, and it is not an Instruments recording.

| Step | 30-minute rows: median / p95 / max | 5-minute rows |
| --- | --- | --- |
| Scroll | 1.5 / 2.0 / 11.0 ms | 1.7 / 3.7 / 7.3 ms |
| Drag an event | 2.2 / 5.6 / 9.6 ms | 3.3 / 9.6 / 13.7 ms |
| Change the selection | 87 / 110 / 118 ms | 104 / 108 / 113 ms |

Opening took a median of 245 ms for the week, 200 ms for a month of 738 events, 490 ms for a year
of 8,969 and 610 ms for the twelve-month list. The same selection step measured 49 ms in an
earlier run, so these figures move by a factor of two with the load on the machine.

## Decision

- Scrolling and dragging stay under a 60 Hz frame of 16.7 ms, so every view stays in SwiftUI.
- Clicks, drags, drops and hover belong to one gesture on the whole surface. A pure function says
  what is under a point. Events have no gestures of their own.
- What the pointer is doing lives in `CalendarGridInteraction`. Only the drag's own small views
  observe it, so moving an event does not lay out the others.

## Consequences

- Hit testing and drag arithmetic are unit tests. The gestures are also tested with events sent to
  a hosted window.
- Selecting an event in a very busy week takes several frames. The profile shows SwiftUI resolving
  the text of events that did not change. Why it does so was not found.
- A new view has to describe its geometry as numbers as well as draw it.

## Alternatives considered

**An `NSView` that draws everything.** Faster to select and open, and we would write
accessibility, text layout, right-to-left and contrast by hand.

**A gesture on each event.** A drag then has to be handed between the event, the empty slots and
the all-day area, and Escape has to reach whichever one owns it.

## Revisit when

An Instruments recording on a real window shows dropped frames while scrolling, or holding an
arrow key in a real calendar feels slow.
