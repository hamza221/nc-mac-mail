<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0122: An aligned image is an image alone in its paragraph, serialised as the web's `figure.image`

**Status:** Accepted
**Date:** 2026-12-16
**Decided by:** the parity drift row for nextcloud/mail#13509, from the web's
`ImageDowncastPlugin` and its output, captured by running that plugin's own test harness at
nextcloud/mail 0ce4d5b9f

## Context

nextcloud/mail#13509 lets the web composer align an image left, centre or right with
CKEditor's image styles `alignBlockLeft`, `alignCenter` and `alignBlockRight`. Those are
**block** image styles: CKEditor turns an inline image into a block image to apply one,
splitting the paragraph around it. The sent HTML is a `figure`, keeping CKEditor's class
(reopening reads the alignment from it) and adding inline styles for mail clients that drop
classes and figures:

```html
<figure class="image image-style-align-center" style="margin-left:auto;margin-right:auto;text-align:center;">
<img style="display:block;margin-left:auto;margin-right:auto;" src="…"></figure>
```

(one line in reality). An image inside a paragraph next to text stays inline and unaligned.

The native editor's tag set (ADR-0065) and canonical form (ADR-0073) have `img` only as an
inline run inside `p`. An attributed string has no block-level image; alignment in TextKit
is a paragraph property.

## Decision

- `EditorImage` gains `alignment: EditorImageAlignment?` (left, center, right; raw values
  are the three CKEditor classes). The model attribute is the source of truth.
- An image **alone in a plain paragraph** (not a heading or list item, quoted or not) with
  an alignment serialises as the web's figure, byte for byte: `class="image <style class>"`,
  then the figure style `margin-left;margin-right;text-align;`, then the img with
  `style="display:block;margin-left;margin-right;"` before `src`, and `width` after it when
  known. Anywhere else the alignment does not reach the HTML; the image is inline, as on
  the web.
- The importer treats `figure` as a paragraph block and takes the alignment from the class
  only, as CKEditor does. A figure without one of the three classes is unaligned, so the
  web's bare `figure.image` (which it sends with left-aligned inline styles) comes back as
  `<p><img></p>`, not as a left-aligned figure.
- In the editor the image's paragraph draws with the matching paragraph alignment. Setting
  an alignment on an image that shares its paragraph splits the image into a paragraph of
  its own, as CKEditor does; text alignment applied to an aligned figure paragraph moves
  the image too (justify and natural clear it), so what is drawn is what is sent.
- The command is reached from Format ▸ Left Aligned / Centred / Right Aligned Image and the
  image's context menu; the active item clears.

This extends ADR-0073's canonical form with one block, `figure.image`, and does not change
any existing spelling: `<p style="text-align:center"><img></p>` is still a fixed point and
still text alignment.

## Consequences

- Each alignment is a fixed point in both directions: our output is exactly what the web
  writes, and the web re-reads and re-writes it unchanged (checked against the web's
  plugin, width included).
- A resized width stays the img's `width` attribute. The web writes a resized block image
  as `class="image image_resized"` with `width:Npx` in the figure style; we do not, because
  the native model has one width and the web keeps `width="N"` on a figure image as is.
- Inline formatting around an aligned image (a link, a colour) is not serialised in the
  figure; the web does not offer linked images either.
- Text typed into a figure paragraph makes it a normal paragraph: the image goes out
  inline and the text carries the paragraph's `text-align`.
- The canonical form now has a block that is not a paragraph kind; a later editor that
  needs captions (`figcaption`) builds on this record.

## Alternatives considered

**Alignment as paragraph alignment only** (an image alone in a centred paragraph is a
centred figure). No new attribute, but it changes the meaning of an existing canonical
form — today's `<p style="text-align:center"><img></p>` would come back as a figure, and
drafts written by earlier builds would change on reopen.

**A new block kind `.figure(alignment)` on `EditorBlock`.** Truer to CKEditor's model, but
every block operation (headings, lists, quote, typing a newline) would have to learn what
a figure paragraph does with text, for a block that only ever holds one character.

**CKEditor's wrap-text styles** (`image-style-align-left/right`, floats). The web
composer does not offer them; matching the three it does is the parity target.

## Revisit when

The web composer adds caption, wrap-text or linked-image styles, or starts writing a
resized block image differently.
