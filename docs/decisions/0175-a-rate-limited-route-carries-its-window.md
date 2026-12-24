<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0175: A rate-limited route carries its window, because the server does not say when to retry

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-46, from a recorded 429; the shared edit was approved by the integration owner

## Context

The Calendar app limits calls per user: ten a minute on each proposal route, ten in twenty
minutes on creating an appointment configuration, five in a hundred seconds on emailing a public
link. The brief wants the resulting error to carry its retry time.

Nextcloud does not send one. `RateLimitingMiddleware::afterException` answers an empty 429 with
no `Retry-After` (recorded, `proposals-rate-limited-ws46.txt`). The limit itself is an attribute
in the app's source, not in any answer.

`MailClient` retries a rate-limited read after sleeping for whatever `Retry-After` said. Twenty
minutes inside a call would look like a hang.

## Decision

An `Endpoint` may declare `rateLimitWindow`, copied from the controller's attribute. On such a
route a 429 becomes `MailError.rateLimited(retryAfter:)` with:

- the server's `Retry-After`, if it ever sends one;
- otherwise the whole window.

It is thrown at once and never slept on, also when the endpoint is otherwise retried. A route
without a window behaves as before.

## Consequences

- The caller can say "try again in a minute" and keep its last rows.
- The time is an upper bound. The server does not tell how much of the window has passed, so a
  client that waits it out sometimes waits longer than needed, and is never refused again for
  coming back too early.
- The numbers can drift from the app's. A changed window makes the hint wrong, not the call.
- DAV limits (ten calendars an hour) stay `DAVError.server(status: 429, …)`: nothing retries
  them, and the message already says what happened.

## Alternatives considered

**A wrapper around `MailClient` for the calendar's calls.** Callers could go around it, and it
would be a second convention for making a request.

**Answer nil.** True, and useless: the caller would invent a number of its own.

## Revisit when

Nextcloud sends `Retry-After` with a 429.
