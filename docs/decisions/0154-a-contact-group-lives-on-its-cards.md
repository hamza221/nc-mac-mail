<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0154: A contact group exists only on its cards, so a group action is one write per card

**Status:** Accepted, extended by [0268](0268-categories-merge-value-by-value.md), [0269](0269-a-group-action-reads-each-card-again.md) and [0270](0270-not-grouped-is-a-scope.md)
**Date:** 2026-12-24, confirmed 2026-12-28
**Decided by:** v3 contacts plan, built and run against Nextcloud 36 by WS-64

## Context

A contact group is a value in the `CATEGORIES` line of each member. There is no group object
on the server: a group without members does not exist, and renaming one means rewriting every
member. The web sends one `PATCH` per card with its own `X-PROPERTY` headers, a route of the
Contacts app rather than CardDAV.

## Decision

- Create, add people, rename, delete and drop are one queued `contactPut` per card, with
  progress, as import already is ([ADR-0096](0096-address-book-import-and-merge-are-queued-card-writes.md)).
  A 412 merges `CATEGORIES` value by value, not as a whole line, so a group added on another
  device survives a rename here.
- **New group** asks for a name and then for people. Without people nothing is created, and
  the sheet says so.
- **Renaming to a name that exists** joins the two groups, after asking.
- **Read-only members are left out**, and the count is stated before the action starts, or right
  after a drop, which has no question to say it in. The
  group stays in the sidebar while one of them carries it.
- **Delete** removes the group from its members and never deletes a contact. The dialog says
  so.
- **Not grouped** becomes a scope: people without any group, below the groups, shown only when
  there are some.

## Consequences

- Every group action works offline, and the queue can discard each contact's write alone.
- Members in an address book that is switched off are not in the list and keep the group, as on the
  web.
- Renaming a large group takes a while on the wire: at the measured 0.23 to 0.33 s per PUT,
  200 members are about a minute. The Mac shows the new name at once.
- Between the first and the last write, other devices see both names.

## Alternatives considered

**The web's `PATCH`.** Smaller requests, but it needs the Contacts app, has no `If-Match`, and
the queue would have two ways to change one line.

**`KIND:group` cards.** What Apple Contacts uses. Web Contacts does not list them, so groups
made here would be invisible there.

## Revisit when

The server offers a rename for a whole group.
