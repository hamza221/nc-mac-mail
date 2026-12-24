<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0201: The agenda panel stands beside the message while that keeps 420 points

**Status:** Accepted, corrects the width in [ADR-0141](0141-calendar-lives-in-mail-and-opens-full-from-a-button.md)
**Date:** 2026-12-24
**Decided by:** WS-51, on hosted windows of 1,000 to 1,440 points

## Context

ADR-0141 let the panel slide over the message under 1,100 points and asked for a check. With the
first widths, a sidebar of 240, a list of 320 and a panel of 280, a window of 1,100 leaves the
message 260 points. Its minimum is 420. In the two-column layouts the same window leaves 580.

## Decision

- The panel stands beside the message if the message then keeps at least 420 points, and slides over
  it otherwise. What is before the message is measured, so the rule follows the layout, dragged
  dividers and a hidden sidebar.
- With the first widths that is a window of 1,260 points in three columns and 940 in two.
- The panel is 260 to 400 points wide. 260 is what the compact day was designed for.

## Consequences

- On a 13-inch screen a full-width window has room for the panel, a half-width one does not.
- Dragging the list wider can turn the panel from beside to over.
- Over the message, it covers the message's trailing edge until it is closed.

## Alternatives considered

**A fixed width of 1,260.** Wrong in the two-column layouts and with a hidden sidebar.

**Shrinking the list first.** Opening the panel would then move three things instead of one.

**SwiftUI's `inspector`.** It has no way to lie over the content on macOS.

## Revisit when

People close the panel to read a message in windows where it slides over.
