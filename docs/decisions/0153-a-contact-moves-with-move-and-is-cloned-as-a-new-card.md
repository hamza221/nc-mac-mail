<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0153: A contact moves with WebDAV MOVE, and a clone is a new card with its own UID

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** v3 contacts plan, measured on the dev server, confirmed by WS-65

## Context

The web changes a contact's address book with `MOVE` and clones with `COPY`. Measured on
Nextcloud 36: `MOVE` keeps the UID, the ETag and the favourite, honours `If-Match`, and is
refused with `no-uid-conflict` when the target already has that UID. `COPY` leaves the same
UID in both books, so two different cards then claim to be the same contact.

## Decision

- A new queue kind, `contactMove`. The local row changes book at once, in the transaction that queues
  it, and keeps its id, so the selection survives. The request is `MOVE` with `If-Match` and
  `Overwrite: F`, to a new random name.
- A 412 is one of three things (measured): the ETag is stale, the card is gone, or it is there
  already. The app asks which. A stale ETag is replaced and the move tried once more: where a card
  lives and what it says do not conflict.
- A UID conflict is parked ([ADR-0273](0273-a-contact-change-the-server-refuses-waits-with-a-reason.md)):
  "This address book already has this contact". One the mirror knows of is not queued at all.
  Servers before 32.0.13, 33.0.7, 34.0.2 and 35.0.0 do not refuse it (read in the tags) and would keep two
  cards with one UID.
- Edits and moves of one card stay in order. An edit queued after a move uses the new address.
  [ADR-0272](0272-what-a-card-says-and-where-it-is-are-folded-apart.md) says how.
- **Clone** is a `contactPut` of the card's text with a new UID and `REV`. It needs no new
  kind and works offline.
- **Add to address book**, for Recently contacted, is a move that then opens the editor, as on
  the web.
- Between two Nextcloud logins there is no `MOVE`: it is a put on one, and a delete on the
  other only after the put has succeeded. The favourite is set there by a request of its own. Both
  halves are queued in one transaction, and discarding one discards the other. An original that
  somebody has changed since is not deleted. Until the copy has arrived, the contact cannot be
  sent on to a third login.
- Move needs a writable target and the right to remove cards from the source. That is the
  `unbind` privilege, not "is the book writable": Recently contacted grants only that one. It is
  mirrored as `addressBook.canRemoveCards`. The server moves such a card by copying it, so it gets a new ETag
  and is rewritten as vCard 3.0 (measured). The next pass reads it back, and an edit before that merges.

## Consequences

- Moving keeps the star and the groups, and the card's identity for other devices.
- A clone differs from the web's: it has its own UID and is not a favourite.
- An interrupted move between logins can leave a duplicate, never a loss.

## Alternatives considered

**PUT into the new book, then DELETE.** Two rows, a new ETag, and the favourite is lost,
because it is not part of the card ([ADR-0092](0092-contact-favourites-are-a-dav-dead-property-refreshed-each-pass.md)).

**`COPY`, like the web.** Shared UIDs confuse merge, import and every other CardDAV client.

## Revisit when

The server gives a copied card a new UID.
