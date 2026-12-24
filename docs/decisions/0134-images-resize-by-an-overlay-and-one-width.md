<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0134: Images resize through an overlay of handles, and a resize is one change of `width`

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** parity with the web composer's CKEditor image resizing

## Context

The web composer resizes an embedded image by dragging a corner, in pixels and in
proportion. The native model already has the result, `EditorImage.width`, which serialises
as `width="N"` ([ADR-0122](0122-image-alignment-is-a-figure-paragraph.md)), but nothing
could change it. `NSTextView.allowsImageEditing` is AppKit's own answer and is off here: it
changes the attachment without the model attribute, so the HTML would not follow.

## Decision

- A click on an image selects it. Exactly one selected image in rich text has an outline
  and four corner handles, drawn by a subview of the text view that takes no clicks.
- Dragging a handle swaps the attachment for one of another size and leaves `EditorImage`
  alone; mouse up puts the original back and calls `EditorDocument.setImageWidth(_:)`, the
  only place a width is set. That is one undo step, "Resize Image", and one revision. A
  draft saved during a drag has the old width. Escape abandons the drag.
- The new width is where the pointer's movement projects on the line the corner travels.
  A corner of a centred image moves half as far as its width grows.
- Widths are held between 16 px and the room the paragraph has (text width less indent).
- The image's context menu offers the same without dragging: Image Width ▸ 25 %, 50 %,
  75 %, 100 % of the original width, held to the same limits, and Reset Image Size, which
  removes the width.

## Consequences

- The handles' position comes from the layout, with a branch each for TextKit 2 and
  TextKit 1. `firstRect(forCharacterRange:actualRange:)` works in both but clips to the
  visible rectangle, which misplaces the corners of a partly scrolled image.
- Pressing on an image no longer starts a text selection or a text drag; Shift-click and
  selecting from the text beside it still work.
- An image wider than the text snaps to the text width when a drag starts, and every
  percentage above that width gives that width. Reset can still make it wider.

## Alternatives considered

**Drawing in `draw(_:)`.** TextKit 2 draws text and attachments in subviews, which cover it.

**Changing the model on every pointer move.** Simpler, but an undo step and a draft
revision per event, or special cases to merge them.

**An `NSTextAttachmentViewProvider` per image.** TextKit 2 only, and the view would replace
the attachment's drawing for one selected image.

## Revisit when

The web composer offers other resize units, or side handles.
