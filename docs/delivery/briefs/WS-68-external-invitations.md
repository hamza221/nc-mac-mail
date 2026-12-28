<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-68 — External invitations

**v3 contacts wave 2, after WS-46. Size: M.**

## Goal

On a server that offers it, the user can invite somebody on another server, look after the
invitations that are still open, and accept one, without the browser. Everywhere else there is
no trace of it.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/overview.md](../../architecture/overview.md)
- [../v3-contacts-plan.md](../v3-contacts-plan.md)
- C44 in [../../product/parity.md](../../product/parity.md#contacts-what-is-missing)
- [ADR-0157](../../decisions/0157-external-invitations-are-online-commands.md),
  [ADR-0067](../../decisions/0067-server-results-are-rows.md),
  [ADR-0068](../../decisions/0068-settings-commands.md),
  [ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md)
- In web Contacts: `FederatedInvitesController.php`, `src/components/Ocm/*`

## You own

`NextcloudMail/Views/Contacts/Invitations/**`,
`NCMailNet/Endpoints/Endpoints+Invitations.swift` and `InvitationReference.swift`,
`NCMailSync/Mirror/ServerResultFetcher+Invitations.swift`. One entry in
`ContactsSidebarSection`, one case of `ContactsScope`.

## Build

First commit: the screens in `docs/product/ux-spec.md`.

- **The list** is a cached server result, asked for only when
  `ServerFeature.externalInvitations` is available. 403, 404 and no answer yet hide everything.
  A later failure keeps the last list.
- **Create** with or without an email address and a message. **Send by email** later, for one
  made without. **Copy link**, **Copy code**, **Resend**, **Revoke**.
- **Accept** by pasting a link or a code. The other server and exactly what is sent to it are
  shown before anything is sent. A contacts sync then brings the new contact.
- Each of these is an online command, and its error is shown where it was asked for.
- **The token is a secret.** Never in a log, an error or the database.

## Acceptance

- C44 `Done`, with evidence.
- Live: list, create with and without email, resend, attach, revoke, accept. A server that has a
  second host name can accept its own invitation under that name.
- With the feature off, or without the Contacts app, nothing shows and nothing but the list is
  asked for.
- A pasted `ftp:` or `javascript:` link, a code without a server and an empty paste are refused
  on this Mac, before any request.
- No token in any row, description or error, tested.

## Out of scope

The "Select your server" page and the administrator's settings (C46). Opening an invitation link
from a mail: it opens in the browser as today.

## Report

Also: what one server can and cannot show about accepting.
