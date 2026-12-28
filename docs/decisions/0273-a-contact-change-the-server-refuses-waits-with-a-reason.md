<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0273: A contact or address book change the server refuses waits with a reason

**Status:** Accepted
**Date:** 2026-12-28
**Decided by:** WS-65. Extends [ADR-0082](0082-contact-writes-reapply-per-property.md)

## Context

A second 412 parks a contact write. A 403 dropped it: the card kept showing an edit that was never saved, or
a book that could not be left came back ten minutes later without a word. A 409 for a UID that is taken was
dropped as well. [ADR-0155](0155-address-book-shares-are-mirrored-and-can-be-ended.md) promises that a refusal
is shown, and people rely on a share being gone when the list says so.

## Decision

- What a retry cannot fix parks the row, as for calendars
  ([ADR-0198](0198-a-refused-calendar-write-waits-for-the-user.md)). The reason is in `lastError`:

  | Reason | Stored as | When |
  | --- | --- | --- |
  | `duplicate` | `duplicate` | The address book has a card with this UID |
  | `changedAgain` | `conflict` | A second 412 |
  | `changedSinceCopied` | `changedSinceCopied` | The last step of a move to another login: the original changed after it was copied |
  | `refused` | `refused` | 403, a missing target book, or a share the server skipped |

- `ContactProblem.all(in:)` over a login's queue rows lists them, with the contact, book or sharee.
- After a share, the app asks the server who the book is shared with. The server skips a share it does not
  allow and still answers 200 (measured).
- **An original that changed after it was copied is not deleted**, not even by Retry, which is one button for
  everything that waits. Discard ends it and keeps both.
- Favourites, picture requests and the social setting are not worth a question. They are dropped as before,
  and the next pass shows what the server has.
- A `MKCOL` answered with 405 has arrived earlier and is done.

## Consequences

- Nothing about contacts disappears without a decision, except the three above.
- One more request for each share.
- Until the views show the reason, a parked row is "1 action waiting" with Retry and Discard.

## Alternatives considered

**The reason in the payload, as for calendars.** That needs the folded rows rewritten into one. A calendar
does this anyway, to store the server's version; here there is nothing else to store.

## Revisit when

Discard and Retry are offered per row.
