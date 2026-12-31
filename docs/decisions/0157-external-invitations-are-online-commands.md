<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0157: External invitations are a cached list with online commands

**Status:** Accepted, extended by [0289](0289-the-encoded-code-and-the-email-preview-are-made-here.md)
**Date:** 2026-12-24
**Decided by:** v3 contacts plan; confirmed on 2026-12-28 by WS-68, which implements it

## Context

Since Contacts 8.9 a user can invite someone on another server. When it is accepted, each
appears in the other's contacts with a Federated Cloud ID. The routes are
`/index.php/apps/contacts/ocm/invitations`: list, create, resend, attach an address, revoke,
accept. An administrator has to switch the feature on. On a server where it is off, the list
answers 403 with the code `ocm_invites_disabled` (measured).

## Decision

- The list is a `serverResult` row ([ADR-0067](0067-server-results-are-rows.md)), asked for
  only when `contacts` is in the login's app list
  ([ADR-0151](0151-server-features-come-from-the-version-and-the-app-list.md)). A 403,
  404 or no answer yet hide the feature; a later failure keeps the last list.
- Everything else is an online command ([ADR-0068](0068-settings-commands.md)). An invitation
  expires and involves another server, so replaying it hours later makes no sense.
- Accepting shows the other server's name and what will be sent (cloud ID, name, address)
  before anything is sent. The values are the server's own answer, `GET /ocs/v2.php/cloud/user`, read
  at that moment, because the server fills them in itself. The new contact arrives with the contacts sync that follows.
- **The token is a secret.** It is never logged, stored or shown
  ([ADR-0285](0285-the-invitation-token-is-not-stored.md)).
- A link that arrives by mail opens in the browser as today. Accepting here is by pasting the
  link or the code. Only http and https links are read, and a link that does not name the inviting
  server is refused, as on the web. The server is shown in ASCII, so a look-alike name looks different.

## Consequences

- Nothing shows on almost every server today, by the administrator's choice.
- Whether an address is required, and whether the encoded code is offered, are settings only
  the web page can read. We offer sending without an address, and show the server's refusal
  ([ADR-0078](0078-flags-come-from-apis-or-default-on.md)). Copying offers the link and the code; the
  encoded code, which is the same in Base64, is read but not offered.
- Any 403 hides the list, not only `ocm_invites_disabled`: `MailError.forbidden` has no code. One that
  was a mistake is put right by the next answer.
- A Contacts app before 8.9 does not say 404. Its page answers every address of that shape with 200, so
  the list cannot be read, which counts as a failure. There is no earlier list to keep, and nothing shows.
- A server that has let somebody accept but cannot make the contact answers 502, and the invitation is
  used up. We show its message. Seen on a user whose address books were not there yet.
- The routes are the app's own, not a public API, and can change without notice.

## Alternatives considered

**Leave it to the browser.** Reasonable while so few servers use it. It is the first row to
exclude if time is short.

**Queue the commands.** An expired or revoked invitation would fail long after the user left.

## Revisit when

The feature gets a capability or a public API, or is switched on by default.
