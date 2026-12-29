<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0268: `CATEGORIES` merges value by value

**Status:** Accepted, extends [0082](0082-contact-writes-reapply-per-property.md)
**Date:** 2026-12-28
**Decided by:** WS-64, live against Nextcloud 36

## Context

After a 412 we put every line of an edited property over the server's (ADR-0082), because a line
of a vCard has no identity. For `EMAIL` that is the finest rule that is never wrong. For
`CATEGORIES` it is wrong in an ordinary case: one person renames a group of 200 here while another
puts one of the 200 into a second group in the browser. The rename is an edit of `CATEGORIES`, so
the whole line would go over the other person's.

A group is its name ([ADR-0154](0154-a-contact-group-lives-on-its-cards.md)), so here each value is
its own identity.

## Decision

- The merged groups are the server's, without the values that went away between the card the edit
  started from and the local card, and with the values that were added.
- Both sides get what they did, so nothing is logged as a conflict.
- A group renamed on both sides leaves the contact in both new groups.
- Without a base card, which only a card created on both sides has, nothing counts as taken away.
- Values are compared exactly. `Friends` and `friends` are two groups, as in web Contacts, and
  renaming one to the other is a change.
- Several `CATEGORIES` lines are one list. They stay as they are when the merge changes nothing,
  and become one line otherwise, as web Contacts writes them.
- Every other property still goes by name.

## Consequences

- It holds for every edit of a card, the groups in the contact editor included.
- The order of the groups can differ from the local card's. No client shows it.
- A rename on two devices to two names leaves two groups where one was. That is visible and can be
  undone by joining them; the other answer loses somebody's word.

## Alternatives considered

**Local wins the whole line**, as before. Loses the other person's group without a trace on screen.

**Send a `PATCH` for the one line**, as the web does. See ADR-0154.

## Revisit when

Another property turns out to be a set of names, such as `NICKNAME`.
