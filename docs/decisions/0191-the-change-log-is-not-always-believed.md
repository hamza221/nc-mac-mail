<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0191: Subscriptions and old tokens are compared by ETag instead of trusting the change log

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-49, measured on Nextcloud 36 and read in `CalDavBackend`

## Context

`sync-collection` is wrong in three cases, and in all of them the answer can look right.

- **Subscriptions.** `CachedSubscription` asks for the changes of the *calendar* that has the
  subscription's number. If there is none the answer is 403 `InvalidSyncToken`, also after the feed
  was fetched. If there is one, the answer is somebody else's file names (server finding 45).
- **Old tokens.** A daily job deletes the change log after 60 days by default and 7 at the least,
  beyond the newest 10,000 changes. An older token gets the changes that are left, as if they were
  all (server finding 51).
- **A calendar made again under the same name.** Its token starts at 1. A higher one is answered
  with "no changes".

## Decision

- A subscription is never sent a `sync-collection`. When its listed token moved, its members are
  listed with their ETags by PROPFIND and only what differs is fetched. The same is done for a
  calendar that refuses even a first sync, or has no token because another app generates it.
- A token last stored more than 7 days ago, or higher than the listed one, is not used. The calendar
  is listed as on a first sync and compared by ETag.
- Comparing never wipes: a row stays unless the server's list is complete and does not have it.

## Consequences

- A calendar in which nothing happened for a week costs one full listing at its next change. For
  1,000 objects that was 2.6 s against the dev server, and no object was fetched.
- A subscription that has not been fetched yet is an empty calendar, and fills at a later pass.

## Alternatives considered

**Treat the 403 as "not fetched yet" and try again later.** This is what we believed first. Such a
subscription would never fill.

**Trust the token for 60 days.** The administrator can set less, and we cannot read the value.

## Revisit when

The server passes the calendar type, and refuses a token it has pruned.
