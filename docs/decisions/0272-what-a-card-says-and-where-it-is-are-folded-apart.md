<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0272: What a card says and where it is are folded apart, and a card that moved is looked for

**Status:** Accepted
**Date:** 2026-12-28
**Decided by:** WS-65

## Context

Edits, moves and deletions of one contact wait in one queue, and
[ADR-0153](0153-a-contact-moves-with-move-and-is-cloned-as-a-new-card.md) wants them in order. The queue
folds rows so that a card is sent once. It also has to survive lost answers: a `MOVE` may have happened
although the app never heard of it, and then a deletion or a second move finds nothing at the old address.

Calendar writes solve this with a journal of every step in the row
([ADR-0196](0196-one-shape-for-every-change-of-a-calendar-object.md)). An event needs that, because a
second PUT is a second email to the guests. Nobody is told about a contact.

## Decision

- **Content and place do not depend on each other.** A card has at most one waiting edit, one favourite and
  one move. An edit made after a move joins the edit made before it. A deletion takes the place of all.
- **A fold keeps every address in between** (`via`). When the card is not where it should be, the request
  first looks for it: at the old address (then it changed, and is moved with the new ETag, once), at the new
  one (then an earlier attempt arrived), and at the stops. Only if it is nowhere is it gone.
- **A new address has a random name**, so what is found there is ours. Moving back gives a card its old name.
- **The rows in the database keep what they were queued with.** Whoever settles a move gives the waiting rows
  of that card its new address, in the same transaction.
- **A write made from an old copy of the row goes to where the card is.** An editor may have been open while
  the card was moved.
- **Discard takes back only what was asked.** Discarding a move leaves the edits, which go to the old address
  again. Discarding an edit leaves the move. Only discarding a creation takes everything along. If the server
  may have done it already, a request that undoes it there is queued before anything that follows.
- **A pass leaves both ends of a waiting move alone.** After a discard it reads the book from the start,
  because it had skipped changes of that card.

## Consequences

- No journal, and no request more than needed when nothing goes wrong. After a 412 there are one or two reads.
- A discard after a lost answer needs the network once more. Until then it counts as waiting.
- Discarding a deletion restores the card as it was before the first waiting change, as for mail.

## Alternatives considered

**One row per step, sent one after another.** Simpler, and a card refused by the second book of three could
never reach the third.

**The calendar's journal.** Exact, and a write to the database before each request of an import.

## Revisit when

Moving contacts has a side effect somebody is told about.
