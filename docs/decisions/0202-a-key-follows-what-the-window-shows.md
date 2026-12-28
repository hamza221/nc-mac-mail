<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0202: One menu follows the window, and a key is resolved when it is pressed

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-51, on a measurement of SwiftUI's menus on macOS 26

## Context

The web calendar uses single letters that mean something else in mail: `J` is Junk here and the next
page there, `C` is New Message and new event. The plan asks for one menu item per key whose title and
action follow what is showing.

SwiftUI rebuilds the items of a menu when the menu opens, not when their state changes. Measured with
`performKeyEquivalent`: after switching to the calendar, `J` still ran the Junk item, and an item that
had been disabled stayed disabled, until the menu was opened once.

## Decision

- The third menu is Message while mail shows and Calendar while a calendar is in front.
- No item acts on its own. It asks `MenuRouter` what its key means at that moment, so an old Junk
  item in the calendar turns the page.
- `CalendarCommandCenter` knows the calendar in the key window. When that changes it asks SwiftUI to
  rebuild the menus.
- While the calendar covers mail, mail's commands are off, also when Settings or a composer is the
  key window.
- `J` and `K` page, `T` is today, `D` `W` `M` `Y` `L` choose the view, `C` is New Event. The web's
  second letters and digits (`N`, `P`, `1` to `5`) are not bound: a command has one key.

## Consequences

- A stale menu can show the wrong title for a moment. It cannot do the wrong thing.
- The arrows and Return belong to the grid and are not in the menu
  ([ADR-0049](0049-the-arrow-keys-stay-with-the-list.md)).
- `⌘N` stays New Message everywhere. It is not one of the web's keys.
- Configurable shortcuts have to know that a key may be used once in mail and once in the calendar.

## Alternatives considered

**Both menus at once.** Two items would hold `J`, and AppKit runs the first.

**`@FocusedValue`.** Its value is read when the menu is rebuilt, which is the problem.

## Revisit when

SwiftUI updates menu items when their state changes.
