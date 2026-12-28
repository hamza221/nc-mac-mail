<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0176: The calendar home is read twice, and a missing property stays missing

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-46, measured on Nextcloud 36 (`dav-calendar-home-ws46.xml` and
`dav-calendar-home-subscriptions-ws46.xml`)

## Context

With `X-NC-CalDAV-Webcal-Caching: On` a subscription behaves as a calendar: it has a sync token
and its objects can be fetched. The same answer says nothing that marks it as a subscription, and
`cs:source` is a 404. Without the header the subscription is recognisable and has its source, but
no sync token, and `sync-collection` on it is refused.

Separately, a property that is not set and a property the server has never heard of are the same
404.

## Decision

`DAVClient.calendarHome(_:)` sends two PROPFINDs at the same time, one each way, and joins them by
href. The first is the listing; the second, asking for three properties, only says which calendars
are subscriptions and where they come from.

Every request to something *inside* a calendar home carries the header by itself, so no caller has
to know which calendars are subscriptions. A plain `propfind` on the home does not: the header
changes what it answers.

`RemoteCalendar` properties are nil when the answer was 404 and only then. Whether the server
supports something is `ServerFeature`'s to say
([ADR-0151](0151-server-features-come-from-the-version-and-the-app-list.md)).

## Consequences

- One extra small request per home and refresh, in parallel with the large one.
- The two answers can disagree if a subscription is added between them. It is then listed as an
  ordinary read-only calendar until the next refresh.
- `isMuted == nil` means "unknown", not "off". Turning it into a default is the caller's choice.

## Alternatives considered

**Guess from what is missing.** Under the header a subscription lacks `oc:owner-principal`. That
is an accident of one class on the server, not a promise.

**Only read without the header, then ask each subscription for its token.** One request more per
subscription instead of one in total.

## Revisit when

The server answers `cs:source` for a cached subscription.
