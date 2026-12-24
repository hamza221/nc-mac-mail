<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0133: The signature editor speaks the web editor's HTML

**Status:** Accepted — extends [ADR-0065](0065-native-rich-text-editor.md) and [ADR-0073](0073-editor-canonical-html.md)
**Date:** 2026-12-24
**Decided by:** Hamza, asking for parity with the web signature editor; what the web keeps was
recorded from a live server (`web-editor-html.json`)

## Context

A signature is stored, and edited from both clients. ADR-0073's tag set is right for what a
person types into a message and wrong here: opening a signature made on the web dropped its
tables, remote images, font stacks, point sizes and nested lists, and saving made that
permanent.

What the web keeps was measured rather than read off its CKEditor configuration: table
structure with editable cells (but no table styling), images from anywhere with size and
alignment, any CSS value for font, size and colour on `span`, link attributes, `h1`–`h6`,
`hr`, nested lists. It writes `margin:0` on every paragraph.

## Decision

`EditorDocument` has a dialect. The composer and text blocks stay `canonical`, unchanged. The
signature editor is `web`, with its own importer and serialiser.

- **Tables are AppKit's.** Each cell's paragraphs share an `NSTextTableBlock`; the table's
  markup hangs off the `NSTextTable`. Typing, Enter, Tab and pasting stay in the cell. Rows and
  columns cannot be added, as on the web.
- **CSS values are kept as written** beside what they were drawn as, and reused only while the
  text still looks that way. A toolbar change needs to know nothing about them.
- **Paragraphs are written with `margin:0`**, an empty one as `&nbsp;`, and spaces a browser
  would collapse as `&nbsp;`.
- **We keep more than the web where it is cheap**: cell and table attributes, and text styling
  written on a paragraph, a cell or a `strong`. Attributes come from a list, and any CSS that
  could fetch or run something is dropped. Links keep every scheme but the ones that execute.
- **A remote image is a labelled box.** It is stored and sent as it is and never fetched: views
  do not reach the network, and fetching would report the reader to the image's host. The
  composer's preview blocks it for the same reason.

## Consequences

- A document in the web dialect runs on TextKit 1, because TextKit 2 does not lay out tables,
  and TextKit 1 leaves list markers to us (`ListMarkerLayoutManager`).
- The composer's "nothing fetchable" property is untouched. The signature never enters its
  editor (ADR-0089).
- A `<style>` element, embedded media and nested quotes are still lost, after the warning of
  ADR-0132.

## Alternatives considered

**A `contenteditable` web view for signatures.** Exact parity for free, at the price of a second
scriptable web view and a second toolbar, and ADR-0065's reasons still hold.

**Widening ADR-0073's tag set for everyone.** The composer imports quoted mail; keeping remote
images there would forward other people's tracking pixels.

**Tables as opaque blocks.** Simple, but the name in a table signature could not be corrected.

## Revisit when

TextKit 2 lays out tables, or the web composer's own table support makes the canonical dialect
worth widening.
