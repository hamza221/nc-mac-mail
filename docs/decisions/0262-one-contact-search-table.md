<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0262: One contact search table, and the composer reads three columns of it

**Status:** Accepted, extends [0072](0072-local-first-autocomplete.md)
**Date:** 2026-12-28
**Decided by:** WS-62, measured on 10,000 generated contacts

## Context

The contact list has to find people by phone number, group, title, notes, related people, line
manager and phonetic name. The composer's autocomplete uses the same index and must not: a word
in somebody's notes is no reason to suggest them as a recipient. An FTS5 table cannot gain
columns, and it finds the beginning of a word, while people search for the end of a number.

The sidebar needs the number of people in each group and in none. Groups are words on a card
([ADR-0154](0154-a-contact-group-lives-on-its-cards.md)), so the database could not count them.

## Decision

- The migration `contactsParity` makes `contactSearch` anew with nine columns and fills it from the
  stored cards, by the function that new cards go through. Contact rows are not touched.
- Autocomplete asks the first three columns only (name, addresses, organisation), which hold what
  they held before. The list asks all.
- A number is indexed as its digits, once from every digit on: `4930123456 930123456 …`. Text that
  is a number is looked for as one, without separators and leading zeros, so `030 123456` and
  `0049 30 123-456` find `+49 30 123-456`.
- `contactCategory` has one row for each group of a contact, derived and rewritten like the
  addresses.

## Measured

`ContactSearchStoreTests`, on disk, 10,000 contacts of about 0.8 kB, one in ten with a picture of
20 kB, on the development Mac:

| | Release build | Debug build |
| --- | --- | --- |
| The migration | 0.76 s | 4.1 s |
| Autocomplete, one to six letters | 0.2 to 1.6 ms | 0.3 to 2.3 ms |
| The list's search | 1.4 to 4.8 ms | 1.7 to 6.0 ms |
| Counts for 41 groups, from asking to the answer | 4.8 ms | 5.5 ms |

The database goes from 31.8 MB to 38.4 MB, 0.7 kB for each contact.

## Consequences

- The migration runs once, before the window opens.
- Notes are in the file twice more: as text and as an index. They leave it with the contact and
  the next `VACUUM` ([ADR-0105](0105-removed-mail-leaves-the-search-index.md)).
- Digits in the middle of a number match, so a short number finds many people.

## Alternatives considered

**A second table for the wide search.** Names and addresses twice, and two tables to keep in step.

**The trigram tokenizer** finds the middle of any word, needs three characters, and would change
what autocomplete finds.

**Count groups in the app**, which has every card parsed. It works while the contact list is open;
the sidebar is there without it.

## Revisit when

Typing in the composer is measurably slower, or contacts are searched by a field that is not here.
