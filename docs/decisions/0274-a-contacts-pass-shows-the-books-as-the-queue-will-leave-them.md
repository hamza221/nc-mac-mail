<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0274: A contacts pass shows the list of books as it will be once the queue is sent

**Status:** Accepted
**Date:** 2026-12-28
**Decided by:** WS-65

## Context

A pass replaced the list of address books with the server's. A book created offline disappeared with every
card imported into it, a deleted one came back, and a new name was undone, each until the queue was sent. That
was rarely seen because queue and pass usually start together. Leaving a book, moving contacts into a new one
and shares that wait make it visible.

## Decision

- The pass leaves out books that are being deleted or left, keeps those that are being created, and keeps a
  name that waits. Shares with a waiting change keep their row.
- The queue is read **before and after** the listing. A write that is sent in between is in only one of the
  two, and the listing may be older than it.
- Before cards are written or removed, the queue is read again. The user may have moved one while the answer
  was on its way.

## Consequences

- Two more queue reads per pass, and one per hundred changed cards. The queue is usually empty.
- A pass never takes back something the user has just done.

## Alternatives considered

**Send the queue before each pass**, as for mail. It does not help offline or when a row is parked, which is
when it matters.

## Revisit when

The queue can hold so many rows that reading it costs a noticeable part of a pass.
