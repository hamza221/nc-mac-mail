<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-63 — Contact card and editor

**v3 contacts wave 1, after WS-62. Size: L.**

## Goal

Everything web Contacts shows and edits on one contact can be seen and edited here, offline.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/overview.md](../../architecture/overview.md)
- [../v3-contacts-plan.md](../v3-contacts-plan.md)
- C14 to C25 and C45 in [../../product/parity.md](../../product/parity.md#contacts-what-is-missing)
- [../../product/ux-spec.md](../../product/ux-spec.md), "Contacts (WS-35)"

## You own

In `NextcloudMail/Views/Contacts/`: `ContactDetailView`, `ContactEditor`, `ContactDraft`,
`ContactPhoto`, `ContactsActions` and their tests. In `Views/People/`, the "more details" part
of `ContactCardPopover`.

## Build

First commit: the new card, editor and menus in `docs/product/ux-spec.md`.

- **Editor.** A new contact starts with the web's default fields. **Add more info** offers the
  common fields, then the rest; a field that may exist once and does is focused instead. The
  editor must not become a page of empty fields.
- **Fields:** a date picker with "No year"; menus for gender, time zone, language and
  relationship; coordinates for location; a contact picker for line manager, limited to the
  same address book, storing name and `UID`.
- **Types** as the web lists them, plus the card's own custom label, which can be edited.
- **Checks:** an email address or website that is not one is marked, and Save waits. A value
  the user did not touch never blocks saving.
- **Links:** `http` and `https` open; a website without a scheme gets `https://`; any other
  scheme in a URL or social profile is text. Shared address books hold other people's input.
- **Header:** every address and number in a menu, profile link, Talk (hidden without it), and
  "Edit profile" in the browser on the user's own card. "Last modified" at the bottom.
- **Menu:** save as `.vcf`, QR code without the picture, exclude from or add to the birthday
  calendar, picture from Nextcloud Files.
- **Repairs** are offered with one line and a Save button, never saved by themselves.
- **In mail**, the contact card opens to show the same properties, read-only.

Moving and cloning (C19, C20) arrive with WS-65. Do not build a placeholder for them.

## Acceptance

- C14 to C18, C21 to C25 and C45 `Done` with evidence.
- Live: a card with every property set here and read back by web Contacts, and the reverse.
- An edit of one field leaves every other line of that card untouched on the server.
- The QR code of a card with a long note either scans or says that it is too large.
- VoiceOver reads label, type and value of each row; the editor can be used by keyboard alone.

## Out of scope

Groups beyond the existing chips (WS-64). Address books (WS-66).

## Report

Also: which fields the web and this app show differently, and why.
