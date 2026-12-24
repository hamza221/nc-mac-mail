<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0132: The signature editor never loses text silently, and typing keys belong to text

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** the signature fixes, reproducing issues 34 to 37 against a live server

## Context

The Signature page showed an empty editor, saved the old text and said nothing. Its document
was replaced on load while the text view kept drawing the first one. Behind that sat choices
that needed making: whose text wins when a refresh brings another version, what happens to
the user's text when the server refuses it, and what to do with web-made markup the editor
cannot represent ([ADR-0073](0073-editor-canonical-html.md) accepts that loss for "Edit
quoted text", where nothing stored is overwritten).

Two menu decisions also broke typing everywhere in the app.
[ADR-0049](0049-the-arrow-keys-stay-with-the-list.md) registered `←` and `→` as menu items,
and AppKit matches those before the focused view: once the list had rows, no text field
could move its caret sideways. [ADR-0051](0051-triage-owns-its-undo-manager.md) gave `⌘Z`
to mail actions only.

## Decision

- **Unsaved text always wins.** An untouched editor follows the store; an edited one stays,
  with a note that the signature changed elsewhere. A refused save leaves the text in the
  editor, unsaved again, while the mirror goes back to what the server has.
- **An unedited signature is never rewritten**, and saving an edit of one the editor cannot
  fully represent asks first.
- **Settings reports this save.** The queue has no toasts by design, but this is an explicit
  button on a page the user is looking at, so the outcome is shown there.
- **The signature is stored as HTML in both writing modes**, as the web client does.
- **`←` and `→` are bound on the message list**, not in the menu bar. The shortcut window
  lists them with `↑` and `↓`.
- **`⌘Z` goes to the focused editable text**, and to the last mail action otherwise. Text with
  nothing left to undo does not fall through to mail actions.

## Consequences

- `←` and `→` do nothing while the focus is in the message body; click the list first.
- Undo and Redo are never greyed. Focus moving does not re-evaluate the menu, and a stale
  greyed item would swallow the key.
- Tables and remote images still cannot be edited here. The warning says so.

## Alternatives considered

**Disable the arrow items while text has focus.** SwiftUI does not re-evaluate `Commands` on
an AppKit first-responder change, so the items would be stale in exactly the case that matters.

**Teach the editor tables and remote images.** A much larger change to the fixed tag set and
to its "nothing fetchable" property, for content that can be edited on the web.

## Revisit when

The editor's tag set gains tables, or the queue gets a general place to report failures.
