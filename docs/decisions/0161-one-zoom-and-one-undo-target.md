<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0161: One zoom for message bodies, and one target for Undo

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** issue #47

## Context

The accessibility section promised ⌘+ and ⌘−, and only a pinch on HTML bodies existed. Edit ▸
Undo was always enabled, and in a composer with nothing left to undo it was not clear whose
history it meant.

## Decision

- `MessageZoom` holds one scale for both renderers and every window, kept across launches.
  Someone who needs larger text needs it in the next message too. A pinch stays temporary.
- The commands are enabled when the key window shows a message body, found through `KeyWindow`
  and not `focusedSceneValue`, which left composer commands live in the list.
- ⌘= also zooms in, through an event monitor: a menu item has one key, and SwiftUI cannot hide
  a second item. It gives way as soon as the user binds ⌘= or moves Zoom In.
- `EditHistory` picks the undo stack: the focused text's, else the mail actions' in the list
  window or a sheet on it, else none. The items are grey when that stack is empty.
- The editor owns its `UndoManager`. The window's is shared with Subject, whose edits would
  have enabled the body's Undo.
- A flag toggled on a selection across accounts goes one way for all of it, so that the title
  can say which way.

## Consequences

Zoom is not per window. Menu state follows the focus after each event, not through SwiftUI.
