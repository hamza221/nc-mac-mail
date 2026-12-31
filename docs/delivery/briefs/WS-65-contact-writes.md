<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-65 — Contact writes: move, clone, shares, social setting

**v3 contacts wave 2, after WS-46, WS-50 and WS-62. Size: M.**

## Goal

A contact goes to another address book, and an address book is given, limited and taken back, offline
and without ever losing a card.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/offline-queue.md](../../architecture/offline-queue.md), "Contact writes", and
  [../../architecture/sync-engine.md](../../architecture/sync-engine.md), "contacts"
- [../v3-contacts-plan.md](../v3-contacts-plan.md), including the measured table
- C19, C20, C28 (moving in bulk), C30, C31 and C35 in
  [../../product/parity.md](../../product/parity.md#contacts-what-is-missing)
- [ADR-0153](../../decisions/0153-a-contact-moves-with-move-and-is-cloned-as-a-new-card.md),
  [ADR-0155](../../decisions/0155-address-book-shares-are-mirrored-and-can-be-ended.md),
  [ADR-0158](../../decisions/0158-the-social-picture-switch-is-the-servers.md)
- WS-50's writes in `NCMailSync/Calendar/Writes`: the same problems, solved for events

## You own

`NCMailSync/Contacts/**` except the search columns in `ContactMapping.swift` (WS-62), the contact kinds in
`NCMailSync/Operations/**`, the contact parts of `NCMailNet/DAV`, and the address book share rows of
`NCMailStore` with their migration.

## Build

- **`contactMove`.** The row changes book at once and keeps its id, favourite and picture. `MOVE` with
  `If-Match`, one retry with the fresh ETag, and `no-uid-conflict` parked with a stored reason.
  `DAVClient.move` exists for calendars: extend it.
- **Order.** Edits and moves of one card stay in order, and an edit after a move uses the new address.
- **Between two logins:** a put on one, and a delete on the other only after the put has succeeded, also
  when the app quits in between.
- **Clone:** a payload builder that makes a `contactPut` with a new UID and `REV`.
- **May a card leave its book:** the `unbind` privilege, mirrored per book.
- **Shares:** `oc:invite` in the listing the pass already asks for; per book the principal, name, person or
  group, read or read-write. Queue changing the access, removing, and leaving a shared book. The rows
  change at once and say that they wait. The unshare method for calendars exists: share the code.
- **Social pictures:** `enableSocialSync` read and written, mirrored per login, queued like the calendar
  settings.

## Acceptance

- Fake-transport tests for success and failure of each kind; for put-move, move-put, move-move,
  move-delete and delete after a move; for the discard of each; and for a sync pass in between.
- Queue rows of earlier versions still decode and are sent.
- Live against scratch books: move, move onto a taken UID, share, change to read-write, remove, leave, and
  the setting on and off.

## Out of scope

Every view (WS-63, WS-64, WS-66). `KIND:group` membership when a member moves.

## Report

Also: the calls the views need, with their signatures, and which view code still asks for a picture when a
contact is opened.
