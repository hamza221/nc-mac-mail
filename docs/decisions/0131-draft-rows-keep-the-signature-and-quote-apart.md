<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0131: Draft rows keep the signature and quote apart from the editor, and reopened bodies are taken apart by their markers

**Status:** Accepted — amends [ADR-0089](0089-composer-keeps-signature-and-quote-outside-the-editor.md)
**Date:** 2026-12-24
**Decided by:** the signature audit's composer findings

## Context

ADR-0089 keeps the signature and the quote outside the editor. That held only while the window
lived. The draft row stored one joined body, so a restored composer imported all of it into the
editor: tables collapsed, remote images disappeared, and the signature became text that
changing From could not replace. An outbox edit and Edit as new did the same, and there a From
change added a second signature.

Rows written by the released app exist, some already flattened by an earlier relaunch.

## Decision

- **The row stores the pieces.** Migration `draftSignatureAndQuote` adds `signature`,
  `quoteHtml`, `quotePlain`, `signatureAboveQuote`, `replyBelowQuote` and
  `signatureFollowsFrom` to `draft`. `editorBody` holds the editor's content alone (its text in
  plain mode). `bodyHtml` and `bodyPlain` stay the joined message the server gets.
- **`signatureFollowsFrom` NULL marks a first-release row**, whose `editorBody` is the joined
  body. Nothing is converted by the migration; the composer takes the body apart when it opens
  the row, and the next edit writes the new form.
- **Bodies are taken apart by top-level markers** (`ComposedHTML`): `<div class="signature">`
  and `<div class="quote">`, the web client's own. The composer now writes the quote marker
  too. The two unmarked quote shapes the first release wrote are recognised as well. Pieces are
  cut out by offset, not re-serialised. Markers inside another element belong to a quoted
  message and are ignored.
- **What follows a signature block stays after it**, as the quote, even when it is not
  recognised as one. A quote with text on both sides stays in the editor.
- **No block, no signature.** When a reopened body has no signature block,
  `signatureFollowsFrom` is false and changing From adds nothing.
- **A restored row is not rewritten until its content differs** from what was loaded.
- **The signature preview uses the message web view.** Unlike a body, a signature is stored by
  the server as the user wrote it, without the purifier. The rest of the security model's
  layers apply unchanged and were checked one by one: `MessageHTMLRewriter` drops scripts,
  forms, frames, event handlers, `@import` and every URL that is not a `data:` image or on the
  signed-in server; JavaScript is off; the content rule list blocks every load but `ncmail:`;
  the asset context is `.none`, so the scheme handler serves nothing; every navigation is
  cancelled, and a clicked link does nothing.

## Consequences

- A restored composer sends the bytes the original would have, and From replaces the signature
  exactly in new, restored, outbox and Edit as new composers.
- A message whose signature cannot be found (plain text, another client, an already flattened
  row) keeps it when From changes. The user edits it by hand, as in any text.
- A message that never had a signature gets none on a From change after being reopened from the
  server. The composer cannot tell the two cases apart.
- Edit as new on somebody else's Nextcloud mail lifts their signature, and From replaces it.
- Remote images in a signature are sent but not shown in the preview.

## Alternatives considered

**Split the body again on every restore, with no new columns.** No migration, but the plain
part has no markers, the signature's source text and the placement would be guessed, and a
signature in the user's own pasted HTML would be taken for ours.

**Convert old rows in the migration.** Needs an HTML scanner in `NCMailStore`, for rows that
live as long as one open window.

**Add the new signature when no block is found.** What the web client does. It duplicates the
signature of every message whose markup was lost, which is the bug this fixes.

**The signature preview as an attributed string through `HTMLImporter`.** No web view, but the
importer's tag set has no tables, so it would again show something other than what is sent.

## Revisit when

The signature becomes editable per message (ADR-0089's trigger), or the server marks the
signature in a structured field.
