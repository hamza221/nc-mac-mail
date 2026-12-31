<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0290: A contact file is bounded in what it costs, not only in size

**Status:** Accepted, extends [0156](0156-every-import-format-becomes-vcards-on-this-mac.md)
**Date:** 2026-12-30
**Decided by:** WS-69, measured on an M5 with 32 GB in a release build

## Context

An import takes a file of up to 64 MB. That says little about time and memory. Measured at the limit:

| File | Before | Now |
| --- | --- | --- |
| vCard, 237,000 ordinary contacts | 2.2 s, 0.9 GB | same |
| vCard, one folded picture | 1.6 s for 4 MB, four times that for twice the size | 0.8 s, 0.4 GB |
| vCard 2.1, one quoted-printable text | 19 s for **1 MB** | 1.6 to 3.1 s, 0.4 GB |
| vCard, one card of 16 million empty lines | 7.7 s, 3.2 GB | same |
| jCard, 271,000 contacts | 7.0 s, 0.5 GB | same |
| jCard, one card and 22 million empty lists | 4.1 s, 1.4 GB | same |
| xCard, 286,000 contacts | 4.6 to 8.5 s, 0.3 GB | same |
| xCard, one card of 16 million elements | 13.6 s, 5.1 GB | refused in 0.3 s |
| xCard, one tag with attributes only | 14 s for **2 MB**, longer than a minute for 8 | refused at once |

## Decision

- Unfolding grows one string instead of copying it for every piece. It is the same code a sync uses.
- An xCard file is unreadable when one card has more than 100,000 elements, or one tag is longer than 8 kB.
- A file has at most 50,000 contacts. Each is a request of its own, and at 0.3 seconds that many take four hours. The
  smallest cards fit two million times into 64 MB.
- The limit of 64 MB stays. A thousand contacts with pictures come close to it.

## Consequences

- An xCard with an extension that keeps 8 kB in an attribute is refused as a whole. No exporter we know does that.
- The two files that still take gigabytes are made to do so, hold no contacts, and end in seconds.

## Alternatives considered

**A smaller size limit.** It would refuse real address books, and 2 MB were enough to hang.

**Read files as a stream.** Every card is kept until the user has seen what will be imported, so the memory is needed
anyway.

## Revisit when

Somebody has a real file that is refused.
