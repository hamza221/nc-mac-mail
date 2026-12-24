<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0182: A calendar object counts its own versions

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-47

## Context

Expansions are cached "by object id and content version"
([ADR-0142](0142-calendar-objects-are-mirrored-whole-and-expanded-on-read.md)). The ETag looks like
that version and is not one: an edit made offline changes the text and has no ETag, and an
upload brings a new ETag for text that did not change.

## Decision

`calendarObject.version` starts at 1 and goes up by one when a write brings different iCalendar
text, and only then. `(id, version)` is the cache key. Ids are never reused.

## Consequences

- An offline edit is drawn at once, and the server's answer to it expands nothing again.
- The store compares the old and the new text on every write. Both are in memory at that point.
- The number means nothing outside this database.

## Alternatives considered

**The ETag.** The two cases above.

**A hash of the text.** The same answer, but every reader pays for it, or it is one more column
to compute.

## Revisit when

The cache moves to disk or is shared between Macs.
