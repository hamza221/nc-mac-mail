<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-66 — Address books, import, merge

**v3 contacts wave 2, after WS-65. Size: L.**

## Goal

The user sees who has their contacts and can take them back, brings contacts in from any file, and puts
two cards together or somewhere else without losing a line.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/offline-queue.md](../../architecture/offline-queue.md), "Contact writes"
- [../v3-contacts-plan.md](../v3-contacts-plan.md)
- C30 to C35, and the views of C19, C20 and C28, in
  [../../product/parity.md](../../product/parity.md#contacts-what-is-missing)
- [ADR-0153](../../decisions/0153-a-contact-moves-with-move-and-is-cloned-as-a-new-card.md),
  [ADR-0155](../../decisions/0155-address-book-shares-are-mirrored-and-can-be-ended.md),
  [ADR-0156](../../decisions/0156-every-import-format-becomes-vcards-on-this-mac.md),
  [ADR-0158](../../decisions/0158-the-social-picture-switch-is-the-servers.md),
  [ADR-0273](../../decisions/0273-a-contact-change-the-server-refuses-waits-with-a-reason.md)

## You own

`NextcloudMail/Views/Contacts/AddressBooks/**` except `ContactBatchActions`, and new files beside it for
moving and cloning. WS-63 and WS-64 own the card, the editor, the list and the batch pane: each of their
files gets one line at most.

## Build

First commit: the screens in `docs/product/ux-spec.md`.

- **Sharing.** Who a book is shared with, **Can edit**, **Remove**, what still waits, and what the server
  refused. **Unshare from me** with its own question, never called Delete. A `+` in a group's name reaches
  the server as a `+`.
- **Book details.** Description, number of groups, the CardDAV addresses for other apps and for Apple
  devices. A "Contacts" book is created when no book can be written to, as on the web.
- **Import.** Several files, each with its own target. vCard, jCard and xCard. **New address book** as a
  target, created first in the same queue. **Update** or **Skip**, with the number concerned before
  anything starts. From Nextcloud Files, and from Finder, which only opens the sheet. The app is never
  made the default for these files.
- **Merge.** Every property of both cards, labels and favourite included, and a choice of the address book
  the result stays in. A property neither side shows survives too.
- **Social pictures.** The server's switch. The local one and its request on opening a contact go.
- **Moving and cloning** for one contact and for a selection, saying what stayed and why. **Add to address
  book** for Recently contacted.
- **Refused changes** with their reason and **Discard**, where waiting changes are shown.

## Acceptance

- Tests: merge (every property, labels, favourite, both directions), import (mixed files, one of them
  unreadable, duplicates skipped and updated, a new book), principals, the wording of skipped moves.
- Live through the queue: share, change, remove, leave, a jCard into a new book, merge, move ten contacts,
  clone, each read back from the server.
- Pictures of every changed surface.

## Out of scope

Creating or editing the description of a book, which the web does not offer either. `KIND:group` cards
that name a merged contact.

## Report

Also: the lines added to files of WS-63 and WS-64.
