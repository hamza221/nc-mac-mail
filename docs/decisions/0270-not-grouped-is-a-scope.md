<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0270: "Not grouped" is a scope, and an older app opens somewhere else

**Status:** Accepted, supersedes [0102](0102-no-not-grouped-contacts-entry.md)
**Date:** 2026-12-28
**Decided by:** WS-64

## Context

ADR-0102 left "Not grouped" out until somebody needs a list of who is left to sort. With groups that
can be made and filled, that list is where one starts.

The selection of the sidebar is saved as the enum's own coding. A version of the app from before
this case meets `{"notGrouped":{}}` and cannot read it.

## Decision

- `ContactsScope.notGrouped`: everybody whose card has no `CATEGORIES` value, in every address book
  that is on, read-only ones included, as the web counts them. It is below the groups and is shown
  while there is somebody in it.
- It is a case and not a group with a reserved name. A group that somebody calls "Not grouped" is a
  different thing and works.
- Nothing is done for older versions. `NavigationState` has always read a selection it does not know
  as none, and then opens on the start mailbox. The saved value is replaced with the next choice.

## Consequences

- Who goes back to an older version while looking at this list lands in the inbox once.
- When the last person got a group while the list is open, the list says that everybody is in a
  group, and the row in the sidebar is gone.

## Alternatives considered

**Save it as `group` with an impossible name.** An older version would show an empty group of that
name, which is worse than the inbox.
