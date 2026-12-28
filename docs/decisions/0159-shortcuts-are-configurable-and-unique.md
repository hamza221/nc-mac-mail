<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0159: Shortcuts are configurable, kept per Mac, and never shared by two commands

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** issue #31

## Context

Every key was fixed in code. Users asked to change them
([#31](https://github.com/hamza221/nc-mac-mail/issues/31)), and noted that the sidebar had
none. [ADR-0049](0049-the-arrow-keys-stay-with-the-list.md) still holds: a key is always a
menu item's, and the list keeps `↑` and `↓`.

## Decision

- `ShortcutCommand` lists every command that can have a key, including the ones that have none
  by default. Settings ▸ Shortcuts edits that list; the menu bar, the tooltips and Help read
  the result from `ShortcutStore`.
- The choices are in `UserDefaults`, by command id, and only where they differ from the
  default. The web client has no such preference to sync with, and keyboards differ per Mac.
- **A key that is already used is refused**, naming the command that has it. It is not moved.
- If a later version brings a default the user already gave to another command, the user's
  choice keeps the key and the new command starts without one.
- Refused as well: keys macOS or the app needs everywhere (`⌘Q`, `⌘C`, `⌘Z`…), and, without
  `⌘` or `⌃`, the keys used to move around. Composer commands always need `⌘` or `⌃`, because
  a bare letter there is text.
- Editing keys such as `⌘⌫` and `⌃K` are allowed for message commands: `⌘⌫` is what Mail uses
  for Delete. AppKit offers those keys to the menu bar before the text view, so the commands that
  act on the list are disabled while another window is key or the search field has the caret.
  A disabled item lets the key through to the text.
- Toggle Sidebar is a command, `⌃⌘S` by default as in Finder and Mail.

## Consequences

- To swap two keys, one has to be removed first.
- The fixed list of reserved keys has to be extended by hand if the app binds another one
  outside `ShortcutCommand`.
- Function keys cannot be used: `NCKeyboardShortcutGlyphs` has no glyph for them.

## Alternatives considered

**System Settings ▸ Keyboard ▸ App Shortcuts.** It exists already, but it matches menu items by
title, needs each title typed exactly, and does not tell our tooltips or Help.

**Take the key from the other command.** The other command loses its key without the user
asking for that, and it may be off screen in the settings.

**A `focusedSceneValue` on the main window to tell when the list has the keys.** Tried first.
With it next to the composer's own value, `⌘S` still went to the composer after a click back to
the message list. `KeyWindow` follows AppKit's notifications instead.

**The `KeyboardShortcuts` package.** It is made for global hot keys, and would be a dependency
for one text field.

## Revisit when

Nextcloud Mail on the web makes its shortcuts configurable.
