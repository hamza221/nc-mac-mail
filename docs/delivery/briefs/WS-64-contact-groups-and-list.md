<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-64 — Contact groups and list

**v3 contacts wave 1, after WS-62. Size: L.**

## Goal

A contact group is something the user can make, fill, rename, email and remove, offline.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/overview.md](../../architecture/overview.md)
- [../v3-contacts-plan.md](../v3-contacts-plan.md)
- C26 to C29 in [../../product/parity.md](../../product/parity.md#contacts-what-is-missing)
- [ADR-0154](../../decisions/0154-a-contact-group-lives-on-its-cards.md), [ADR-0082](../../decisions/0082-contact-writes-reapply-per-property.md), [ADR-0096](../../decisions/0096-address-book-import-and-merge-are-queued-card-writes.md)

## You own

`NextcloudMail/Views/Contacts/Groups/**`, and in `Views/Contacts/`: `ContactsListView`,
`ContactsListing`, `ContactsBrowser`, `ContactsSidebarSection` and
`AddressBooks/ContactBatchActions`. In `NCMailSync/Contacts/ContactMerge.swift`, the
`CATEGORIES` rule. `ContactsScope` in `App/SidebarSelection.swift`, one case.

## Build

First commit: groups, drag and drop and the batch pane in `docs/product/ux-spec.md`.

- **Group menu** in the sidebar: Add contacts, Rename, Export, Send email, Send email as BCC,
  Delete. **New group** beside the groups. People are chosen in a searchable list that leaves
  out members and read-only contacts.
- **Drop** one or several contacts on a group to add them.
- **Email** opens our composer with one address per member, the preferred one. People without
  an address are named before the composer opens, not dropped silently.
- **Not grouped** scope, saved and restored like the others. An older app version that reads
  the saved selection must fall back, not fail.
- **Batch:** Add to groups. Delete and Add to groups work on the contacts that allow it and say
  how many are left out. Moving in bulk (the other half of C28) arrives with WS-65.
- **Second line** of a row as on the web: organisation, else address, else phone.
- Search uses WS-62's columns.
- `CATEGORIES` merges per value on a 412.

## Acceptance

- C26, C27 and C29 `Done`, C28 `Done` except moving, with evidence.
- Offline: create a group of three, rename it, add a fourth by dropping, delete it. After
  reconnecting, web Contacts shows no such group and four unharmed contacts.
- A group added in the browser to a card whose other group is being renamed here survives.
- A group name with a comma, a semicolon or an emoji round-trips.
- Renaming a group of 200: time to queue and time to drain, recorded.
- Discarding one contact's rename leaves the others renamed.

## Out of scope

`KIND:group` cards. Teams and admin-managed groups (WS-67).

## Report

Also: how the waiting-actions footer looks with 200 writes in it, and whether that is usable.
