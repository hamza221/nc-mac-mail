<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0153: A contact moves with WebDAV MOVE, and a clone is a new card with its own UID

**Status:** Proposed
**Date:** 2026-12-24
**Decided by:** v3 contacts plan, measured on the dev server; to be confirmed by WS-65

## Context

The web changes a contact's address book with `MOVE` and clones with `COPY`. Measured on
Nextcloud 36: `MOVE` keeps the UID, the ETag and the favourite, honours `If-Match`, and is
refused with `no-uid-conflict` when the target already has that UID. `COPY` leaves the same
UID in both books, so two different cards then claim to be the same contact.

## Decision

- A new queue kind, `contactMove`. The local row changes book at once and keeps its id, so
  the selection survives. The request is `MOVE` with `If-Match`.
- A 412 fetches the new ETag and tries once more: where a card lives and what it says do not
  conflict. A UID conflict is parked with "This address book already has this contact".
- Edits and moves of one card stay in order. An edit queued after a move uses the new address.
- **Clone** is a `contactPut` of the card's text with a new UID and `REV`. It needs no new
  kind and works offline.
- **Add to address book**, for Recently contacted, is a move that then opens the editor, as on
  the web.
- Between two Nextcloud logins there is no `MOVE`: it is a put on one, and a delete on the
  other only after the put has succeeded.
- Move needs a writable target and the right to remove cards from the source. That is the
  `unbind` privilege, not "is the book writable": Recently contacted grants only that one.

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
