<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0157: External invitations are a cached list with online commands

**Status:** Proposed
**Date:** 2026-12-24
**Decided by:** v3 contacts plan, to be confirmed by WS-68

## Context

Since Contacts 8.9 a user can invite someone on another server. When it is accepted, each
appears in the other's contacts with a Federated Cloud ID. The routes are
`/index.php/apps/contacts/ocm/invitations`: list, create, resend, attach an address, revoke,
accept. An administrator has to switch the feature on. On a server where it is off, the list
answers 403 with the code `ocm_invites_disabled` (measured).

## Decision

- The list is a `serverResult` row ([ADR-0067](0067-server-results-are-rows.md)), asked for
  only when `contacts` is in the login's app list
  ([ADR-0151](0151-server-features-come-from-the-version-and-the-app-list.md)). The disabled
  answer, 404 or no answer yet hide the feature; a later failure keeps the last list.
- Everything else is an online command ([ADR-0068](0068-settings-commands.md)). An invitation
  expires and involves another server, so replaying it hours later makes no sense.
- Accepting shows the other server's name and what will be sent (cloud ID, address, name)
  before anything is sent. The new contact arrives with the contacts sync that follows.
- **The token is a secret.** It is never logged, and appears on screen only as the link or
  code the user chose to copy.
- A link that arrives by mail opens in the browser as today. Accepting here is by pasting the
  link or the code.

## Consequences

- Nothing shows on almost every server today, by the administrator's choice.
- Whether an address is required, and whether the encoded code is offered, are settings only
  the web page can read. We offer sending without an address, and show the server's refusal
  ([ADR-0078](0078-flags-come-from-apis-or-default-on.md)).
- The routes are the app's own, not a public API, and can change without notice.

## Alternatives considered

**Leave it to the browser.** Reasonable while so few servers use it. It is the first row to
exclude if time is short.

**Queue the commands.** An expired or revoked invitation would fail long after the user left.

## Revisit when

The feature gets a capability or a public API, or is switched on by default.
