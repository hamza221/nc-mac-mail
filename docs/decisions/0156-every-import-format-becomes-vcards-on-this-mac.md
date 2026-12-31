<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0156: Every import format becomes vCards on this Mac, not on the server

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** v3 contacts plan. The readers were built by WS-62 and the import by WS-66, which completes it with [ADR-0279](0279-an-import-goes-to-books-of-any-login.md)

## Context

The web now imports vCard, jCard (`.json`) and xCard (`.xml`) by sending the file to
`POST /ocs/v2.php/contacts/import`. Read in source: the route is limited to 10 requests an
hour and first appears in Nextcloud 33.0.12 and 34.0.5. Our import turns a file into queued
card writes, offline ([ADR-0096](0096-address-book-import-and-merge-are-queued-card-writes.md)).

## Decision

- jCard (RFC 7095) and xCard (RFC 6351) are converted to `VCard` values on this Mac. From
  there the import is the one we have, and works offline and on every server.
- Several files in one import, each with its own target. **New address book** is a target; it
  is created first, in the same queue.
- When the book already has a contact: **Update** (our default today) or **Skip** (the web's
  default). The sheet shows how many contacts that concerns before anything starts.
- A file from Nextcloud Files comes through the existing picker. A `.vcf` opened in Finder
  opens the import sheet. Opening a file never imports by itself.
- A file the parser cannot read fails as a whole, naming the file. One unreadable card in a
  readable file is counted and skipped.
- xCard is parsed with external entities off, and every format has a size limit. As built: an
  xCard file with a document type is refused, and the limit of `JCardReader` and `XCardReader` is
  64 MB unless the caller sets another. A property that would not be one line of a vCard makes
  its card unreadable.

## Consequences

- One path for all formats, with conflicts and Discard per contact.
- Slower than the server route for thousands of contacts: one PUT each.
- Two small parsers to maintain, for formats few people have.

## Alternatives considered

**The server's route where it exists.** Faster, but online only, limited per hour, and a
second set of rules for duplicates.

**vCard only.** Almost everyone's case. It would leave two of the web's three formats out, so
it is the part to drop if WS-62 grows too large.

## Revisit when

Someone imports files large enough for the time to matter.
