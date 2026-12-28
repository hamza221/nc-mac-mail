<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0200: The full calendar covers mail instead of replacing it

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-51, from prototypes and hosted windows on macOS 26

## Context

[ADR-0141](0141-calendar-lives-in-mail-and-opens-full-from-a-button.md) promises that going back
from the calendar restores the mailbox, the message and the scroll position exactly. Mail's state is
in many places: two lists, a web view, the open thread, pictures allowed once, a half-typed search.

## Decision

- Mail stays in the window while the calendar shows: same views, same size, invisible, disabled and
  hidden from VoiceOver. The calendar is drawn over it. There is nothing to restore.
- The flag is `NavigationState.isShowingCalendar`. Selecting anything in mail clears it, so a
  clicked notification or link goes back by itself.
- `CalendarWindowBridge` does what SwiftUI cannot from outside a view: it hides mail's toolbar items
  and search field (every item without the `calendar.` prefix), sets the window title, and keeps the
  keyboard focus out of the lists underneath.
- The Calendar button is in the sidebar's part of the toolbar. That is the only part that stays in
  place in all three list layouts, with the sidebar hidden, and when mail's items go away.

## Consequences

- `CalendarShellHostedTests` compares scroll offsets, selection and focus before and after.
- Mail's observations go on while the calendar shows, and the first opening has two sets of views
  in memory.
- Resizing the window in the calendar also lays mail out again. The position then is as good as after
  any resize.
- A new toolbar item of the full calendar needs the prefix, or it is hidden with mail's.
- `disabled` and an opacity of zero do not take a table out of AppKit's Tab order. Found by a test;
  the bridge steps over them.

## Alternatives considered

**Swap the views and restore the state.** A web view has to load again before it can scroll, and
every state added to mail later would have to be remembered here too.

**Two split views in one window.** Both add their toolbar items.

**Put the button at the trailing end,** as the plan's sketch had it. The search field is the last
item, SwiftUI puts nothing after it, and before it the button moves when the field goes.

## Revisit when

SwiftUI can hide a toolbar item from outside, or the hidden half costs measurable time.
