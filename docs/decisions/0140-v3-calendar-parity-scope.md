<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0140: v3 is parity with the Nextcloud Calendar web client, integrated with mail and contacts

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** product owner (2026-12-24): calendar seamless in mail, with all the web features

## Context

[ADR-0064](0064-v2-parity-scope.md) scoped v2 to Mail and Contacts, with calendar only as it
appears inside a message. v3 adds the calendar itself. "Parity" needs a yardstick: here it is
the signed-in surface of `nextcloud/calendar` main at `49f09b9` (6.8.0-dev.1).

## Decision

Every surface a signed-in user has in the web calendar is in scope, plus the integration rows
of the parity matrix (invitations, events from messages, contacts, search, reminders).

Nothing a signed-in user can do on the web is dropped for size. Not built, each because it is
not such a feature or already has a native form:

- **Pages for visitors:** the booking page, the public and embedded calendar, and the public
  proposal answer page. Their users have no account here. We create, copy and open the links.
- **Editing tasks and Deck cards.** The web calendar hands both to their own apps. We show and
  move tasks as it does, and open the browser to edit.
- **Admin settings** and server-only behaviour (audit log, user migration, background jobs),
  as in ADR-0064.
- **Browser surfaces with a native equivalent:** the dashboard widget becomes a WidgetKit
  widget, the app-menu and contacts-menu entries become menu items and the contact card.

## Consequences

- "Done" is checkable, row by row, as it was for v2.
- Seventeen workstreams. The cost is mostly in recurrence, the grid and the editor.
- The app stops being only a mail client, which its name still says.

## Alternatives considered

**A read-only agenda.** Much smaller, but anyone who has to open the browser to move a meeting
keeps the browser open.

**Hand off to Apple Calendar.** It already speaks CalDAV to Nextcloud, but knows nothing of
our mail, Talk rooms, proposals, appointments, delegation or the trash bin.

## Revisit when

The web calendar gains a surface not listed in the matrix, or a native task editor is wanted.
