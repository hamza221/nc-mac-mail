<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0192: A delegator's home is mirrored without the calendars that are ours

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-49, from the recorded home of a delegator (`dav-delegator-home-ws49.xml`)

## Context

A delegator's home also lists what others shared with them. If the login shared a calendar with its
own delegator, that calendar comes back as `personal_shared_by_me`. The web client shows it a
second time.

## Decision

- Calendars the login owns are left out of a delegator's home.
- A calendar a third person shared with both is kept in both homes. The rights can differ.
- Whether the login may write is what the server answers for the login. It was measured to be right
  for read and for write delegates.
- Delegators are only asked about where `ServerFeature.delegation` is available. A question that
  fails forgets nobody.

## Consequences

- An event is not drawn twice for the common case of two people who share with and act for each
  other.
- The list differs from the web's by those calendars.

## Alternatives considered

**Show what the web shows.** Every event of the user's own calendar twice, and mirrored twice.

**Merge by the original calendar.** Two addresses with different rights cannot be one row.

## Revisit when

The web client leaves them out, or somebody misses them.
