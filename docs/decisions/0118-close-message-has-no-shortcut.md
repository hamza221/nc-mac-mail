<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0118: Close message is a button with no shortcut

**Status:** Accepted
**Date:** 2026-12-16
**Decided by:** parity work on nextcloud/mail#13912

## Context

nextcloud/mail#13912 adds a close button to the message header in the split layouts. It
clears the open message and moves focus to that message's row in the list. The web gives it
no keyboard shortcut.

[ADR-0049](0049-the-arrow-keys-stay-with-the-list.md) says every key we bind is a menu item.
So if Close message had a key, it would also need a menu item. The two obvious keys are
already taken. `Esc` is handled where the focus is: it clears search, closes thread headers,
cancels sheets and text fields (ux-spec.md#keyboard). A menu item's key equivalent is matched
before the first responder sees the key, so binding `Esc` there would take it from all of
those. `⌘W` closes the window, which is what it means in every Mac app.

## Decision

Close message is a borderless button with the close icon beside the thread subject, shown
only in the vertical and horizontal splits. It has no shortcut and no menu item.

The button calls `MessageListStore.closeMessage()`. That clears the selection and sets
`focusReturnId`. The list view then takes keyboard focus, scrolls to that row and clears the
request. Nothing is written: the message was marked read when it was opened, and closing it
does not change that.

## Consequences

- No new key to learn or to conflict with, and the web's behaviour is matched exactly.
- SwiftUI's `List` cannot place the table's keyboard cursor on a row without selecting it.
  So "focus returns to the row" means the list has focus, the row is scrolled into view and
  the store remembers it (`closedMessageId`). The next plain `↑` / `↓` / `←` / `→` moves from
  that row, not from the top of the list; after that every arrow is the list's again.
- If users ask for a key, give it a menu item under Message with a free key, not `Esc`.
