<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0277: A merge loses only what the user unticks

**Status:** Accepted
**Date:** 2026-12-29
**Decided by:** WS-66. Extends [ADR-0096](0096-address-book-import-and-merge-are-queued-card-writes.md), point 4

## Context

A merge knew 18 properties. Everything else of the card that was then deleted was gone, without a word:
pronouns, coordinates, a line manager, whatever another app had written, and the favourite.

## Decision

- **Once on a card** (name, organisation, dates, gender, notes and so on): a choice where the two disagree. The
  kept card's value is the default, and the other's where the kept card has none. **Notes and nicknames** can
  stand together, and do by default.
- **Several on a card** (`VCardField`): a tick for each line, all ticked. A line that is on both is listed once,
  with the label or the type of whichever card has one. The same number with two different labels is two lines.
- **Everything else** comes along, unknown properties and their labels included, and a line in the sheet says
  how many. Only what is about the card and not the person stays behind: `UID`, `VERSION`, `PRODID`, `REV`, and
  `KIND` when the kept card has one.
- **Two lines are the same** when only spelling differs: punctuation in a number, case in an address. Case in a
  web address, letters in a number and the network of a profile are not spelling.
- **Groups** are compared with their case, because `Friends` and `friends` are two groups everywhere else.

## Consequences

- A merged card can have two lines of an unknown property where one would do. That is easier to repair than a
  lost one.
- Contacts that name the deleted one as their line manager, and `KIND:group` cards that list it, still name it.

## Alternatives considered

**Ask about every line.** Honest, and nobody can answer for `X-ABADR`.

**The web's way**, which also leaves out what it has no name for.

## Revisit when

Line managers are links the app repairs.
