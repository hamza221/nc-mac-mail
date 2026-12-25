<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0221: A sync pass does only what changed

**Status:** Accepted — narrows [ADR-0015](0015-bounded-sync-window.md)
**Date:** 2026-12-24
**Decided by:** the audit on issue #29

## Context

`changedMessages` is every id the client sent, so each pass rewrote up to 250 unchanged
messages per mailbox, search text included. Each pass also sent a tail scan that found
nothing, wrote the mailbox row twice, and read its 250 ids with the message list's full query.
The deep reconcile repeated that read from the top on every page.

## Decision

- **The store skips an envelope it already holds.** Every column but `syncedAt` is compared,
  and so are the addresses and tags. `rawJSON` alone is not enough: a local change the server
  refused leaves it equal on both sides, and the server's copy has to win.
- **The tail scan runs when something may be hidden:** new or vanished messages, or a
  `stats.total` that differs from the number of stored rows. Also on the first pass after
  launch, and every hour.
- **A folder that is neither an inbox, selected, nor asked for by name claims 50 ids.** When the
  server's total or unread count then differs from the mirror's, the full 250 follow in the
  same pass.
- **Reads are narrow.** The window is four columns. Whether a server id is stored is looked up
  per page through the unique index. A reconcile reads the mailbox once, at the end.
- **One `UPDATE` ends a pass:** counts, `lastSyncAt` and the failure fields.

## Consequences

Measured on 50,000 messages with the app's live queries open and no network latency:

| | Before | After |
| --- | --- | --- |
| Quiet pass, inbox | 2 requests, 765 ms | 1 request, 156 ms |
| Quiet pass, 30 folders | 60 requests, 9.7 MB, 21.9 s | 30 requests, 1.4 MB, 1.9 s |
| Deep reconcile | 252 s | 10 s |

Rewriting 250 envelopes whose flags did change costs 4 to 6% more, for the comparison.

An unchanged mailbox costs one request and one small write. `message.syncedAt` now says when
the row last changed here, not when the server last confirmed it; nothing compares it.

A thread sibling that arrives in the same pass as a deletion below the window leaves the counts
equal and waits up to an hour, not until the weekly reconcile. A flag or tag changed below the
50 newest messages of a background folder does not change the counts, and waits until the
folder is opened or the weekly reconcile runs. Read and deleted mail does change them.

A mailbox whose counts never agree with the server's is scanned on every pass, as before. A
background folder like that starts with the full window, so it does not pay for both.

## Alternatives considered

**Compare `stats.total` with the total of the previous pass.** Misses a scan that was cancelled
half way, because the total has already been stored. Comparing with the rows needs no memory.

**Compare in the scheduler.** The rows could change between the read and the write. In the
store both are one transaction.

## Revisit when

The server implements real change detection, or every supported server returns thread siblings
in `newMessages` (Mail 6.1 does when the request names no view).
