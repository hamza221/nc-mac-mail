<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0276: A merged contact is deleted only after the result is saved

**Status:** Accepted
**Date:** 2026-12-29
**Decided by:** WS-66. Extends [ADR-0096](0096-address-book-import-and-merge-are-queued-card-writes.md), point 4

## Context

A merge was a `contactPut` over the kept card and a `contactDelete` of the other, queued one after the
other. They are about two cards, so nothing made the second wait for the first. When the server refused the
merged card, since [ADR-0273](0273-a-contact-change-the-server-refuses-waits-with-a-reason.md) the write waits
for the user, and the deletion went ahead: what came from the other card was then only in a queued write, and
**Discard** threw it away.

## Decision

- `ContactWriter.merge` queues the write, the favourite when only the other card had it, and the deletion, in
  one transaction. The deletion names the row of the kept contact (`mergedInto`).
- The deletion waits while the merged card has not been saved, in whatever order the folded rows end up, and
  also while a later deletion of the kept card waits.
- Discarding the merged card brings the other one back, and those that had been merged into it.
- An other card that changed on the server since is not deleted. It waits as `changedSinceCopied`, like the
  last step of a move to another login: the merged card does not have what is new there.
- When one of the two is not any more what the choices were made from, nothing is queued and the sheet asks
  again. A contact still on its way from another login is not merged.
- A `404` for a card's `PUT` means that its address book is gone. It parks like the `409` does. It used to
  drop the write, which would have let the deletion go.
- Another address book for the result is a move queued after the merge.

## Consequences

- A refused merge leaves two contacts, never one with half of the data.
- The mirror hides the other contact at once, as before. If the server refuses, the footer says so.
- An address book cannot be deleted while a card in it waits for the result of a merge.

## Alternatives considered

**The token of a move to another login** ([ADR-0153](0153-a-contact-moves-with-move-and-is-cloned-as-a-new-card.md)).
It ties one copy to one original. Two merges into one card, or a merge of a merge, would need several.

**Delete when the user comes back online and the write is known.** That needs the app to be running then.

## Revisit when

CardDAV gets a request that writes one card and deletes another.
