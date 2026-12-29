<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0269: A group action reads each card again, runs alone, and redraws the list once

**Status:** Accepted, extends [0154](0154-a-contact-group-lives-on-its-cards.md)
**Date:** 2026-12-28
**Decided by:** WS-64, measured with the contact columns open in a debug build

## Context

Renaming a group of 200 is 200 queued writes. Three things can go wrong in the second or so that
takes: a sync replaces a card after the list was drawn, one card cannot be written, and the window
stops answering. The first version read the list's own copies of the cards and let the list follow
each write. Among 5,000 contacts that took 17 seconds, because the observation of the contacts reads
all of them again for each commit and the next write waits for it.

## Decision

- Each card is read from the store right before it is changed, off the main actor, and only its
  groups change. A card that is gone, or needs no change any more, is passed over.
- A card that cannot be written is counted and the next one follows. At the end the sidebar says how
  many there were.
- The contact observation is off while the writes are queued and starts again after them. The new
  list is there once, at the end; until then a bar shows how far it is, from 0.3 seconds on.
- One group action at a time. A second one could be about the same group and would miss whom the
  first has yet to reach.
- It cannot be cancelled halfway. A half renamed group is worse than the wait.
- While the queue drains, each sent card is a commit too. The list then takes a new state at most
  about five times a second. The observation keeps only the newest, so nothing is missed.

## Consequences

- Measured, all in a debug build on a Mac that was busy with other builds:

  | Renaming a group of 200 | before | now |
  | --- | --- | --- |
  | among 500 contacts: queued | 5.6 s | 3.0 to 3.7 s |
  | among 5,000 contacts, 500 with a picture: queued | 16.9 s | 0.6 to 2.5 s |
  | the longest the main actor was away | 0.14 s | 0.10 to 0.18 s |
  | times the list was made anew | 200 | 1 |

- Against the dev server the rename of 200 was queued in 0.59 s. The queue then sent 199 of them (one was
  discarded on purpose) in 188 seconds, 0.73 s for the median card, on a Mac that fell asleep several
  times meanwhile. Awake and idle, expect the 0.23 to 0.33 s of ADR-0154.
- A change from somewhere else that arrives during the action shows up with it.
- Import ([ADR-0096](0096-address-book-import-and-merge-are-queued-card-writes.md)) has the same
  observation running beside it and would gain from `ContactsLoginModel.updatingOnce`.

## Alternatives considered

**One transaction for all writes.** Faster still, but the queue applies a contact write through its
handler, one at a time, and an import has lived with that.

**Read the cards the list already has.** One read less for each card, and an edit that arrived
meanwhile is only saved by the 412. Reading again costs well under a millisecond.

## Revisit when

A group action over several thousand contacts is common, or the queue learns to apply many contact
writes in one transaction.
