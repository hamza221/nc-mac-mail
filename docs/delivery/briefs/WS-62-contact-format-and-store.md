<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-62 — Contact format and store

**v3 contacts wave 1, no dependencies. Size: M.**

## Goal

Every property web Contacts edits is a typed value that writes back losslessly, and search
finds a contact by anything a user would type.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/overview.md](../../architecture/overview.md)
- [../v3-contacts-plan.md](../v3-contacts-plan.md), including the measured table
- C14 to C16 and C29 in [../../product/parity.md](../../product/parity.md#contacts-what-is-missing)
- [ADR-0075](../../decisions/0075-lossless-raw-line-retention.md), [ADR-0024](../../decisions/0024-fts-deletes-in-a-trigger.md), [ADR-0156](../../decisions/0156-every-import-format-becomes-vcards-on-this-mac.md)
- `VCard.swift`, `ContactDraft.swift` and `ContactMapping.swift`: extend these
- `src/models/rfcProps.js` of `nextcloud/contacts` at `2721dee`: the web's list of fields

## You own

`NCMailCore/Contacts/**` and its tests; the contact files of `NCMailStore/**`, the migration
and `schema.sql`. In `NCMailSync/Contacts/ContactMapping.swift`, only what fills the new
search columns.

## Build

- **Dates.** `VCardDate` reads and writes a missing year in both spellings: `--MMDD` in 4.0,
  and `X-APPLE-OMIT-YEAR` in 3.0, which is how the server hands back what a 4.0 client wrote.
  Setting a year removes the parameter.
- **Properties:** `X-PHONETIC-FIRST-NAME`, `X-PHONETIC-LAST-NAME`, `GEO` (3.0 pair and 4.0 `geo:`),
  `CLOUD`, `BIRTHPLACE`, `DEATHDATE`, `DEATHPLACE`, `GENDER`, `PRONOUNS`, `TZ`, `LANG`,
  `RELATIONSHIP`, `X-MANAGERSNAME` with its `UID` parameter, and
  `X-NC-EXCLUDE-FROM-BIRTHDAY-CALENDAR`.
- **Types.** A type is a set, so `WORK,CELL` and `cell,work` are the same choice. A property's
  custom label is the `X-ABLABEL` of its group; read, set and clear it.
- **Repairs**, as pure functions that say what they changed: missing `FN`, duplicate types,
  `GENDER` written as a type.
- **jCard and xCard** readers producing `VCard`, with a size limit and no external entities.
- **Search:** phone digits without separators, groups, title, notes, related people, manager
  and phonetic names join `contactSearch`. FTS5 tables cannot gain columns, so rebuild the
  table and fill it from the stored cards. Name the migration `contactsParity`, not a number.
- **Observation:** contacts without a group, and a count per group, for WS-64.

## Acceptance

- One test per property: parse a card recorded from the server, change it, and every other line
  is byte-identical.
- `BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-14` has no year, and survives an edit of another field.
- "123456" finds `+49 30 123-456`; a group name and a word from the notes find their contact.
- The migration keeps contact ids, and is timed on 10,000 generated contacts with the
  database size before and after.
- Autocomplete results in the composer do not change: a word in someone's notes must not
  suggest them as a recipient. Its 50 ms budget still holds.

## Out of scope

Any view. Share rows (WS-65).

## Report

Also: which properties the server rewrites between 4.0 and 3.0, and how.
