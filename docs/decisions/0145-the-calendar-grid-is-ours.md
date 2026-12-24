<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0145: The calendar grid is our own component, with no mail or store types in it

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** v3 calendar plan, confirmed by WS-48 ([ADR-0186](0186-the-grid-stays-in-swiftui.md))

## Context

The web client uses FullCalendar. Neither SwiftUI, AppKit nor `NextcloudUI` has a day, week or
month grid. It is the largest visual piece of v3, and it can be built before any sync exists.

## Decision

- `NextcloudMail/CalendarGrid/` holds five views with the web's names: day, week, month, year
  and list.
- Input is plain values: items with id, title, start, end, all-day, colour, style and "can be
  moved". Output is intents: open, create in range, move, resize, drop. It never imports
  `NCMailStore`, so it can move to `NextcloudUI` later, as the editor was designed to
  ([ADR-0065](0065-native-rich-text-editor.md)).
- Layout (overlap columns, multi-day rows, "+N more") is a pure function with its own tests.
- SwiftUI first. If scrolling a busy week drops frames, that view moves to AppKit behind the
  same interface, with the measurement written down.
- Free/busy and the proposal time picker reuse the day and week views.

## Consequences

- Drag, keyboard selection and VoiceOver are ours to get right, not inherited.
- WS-48 can run in the first wave, against generated data.

## Alternatives considered

**FullCalendar in a WKWebView.** Parity for free, plus a scriptable web view to secure, a
JavaScript dependency, and a surface that ignores our theme, menus and drag types.

**A third-party Swift calendar view.** None was evaluated in depth; each would add a
dependency to the part of the app we most need to control.

## Revisit when

`NextcloudUI` ships a calendar grid.
