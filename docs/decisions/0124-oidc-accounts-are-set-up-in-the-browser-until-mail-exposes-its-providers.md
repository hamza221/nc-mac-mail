<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0124: OIDC accounts are set up and reconnected in the browser until Mail exposes its providers

**Status:** Accepted
**Date:** 2026-12-16
**Decided by:** parity row "main #13317" (generic OIDC/XOAUTH2 accounts)

## Context

nextcloud/mail#13317 lets an admin register OIDC providers (email domain, IMAP/SMTP
servers, client id and secret, discovery URL or endpoints). The web client's account form
matches the typed address's domain against them, fills in the servers, creates the account
with `authMethod: "xoauth2"`, mints a state (`POST /api/oauth/state`) and opens the
provider's `authorizeUrl` — `/index.php/apps/mail/integration/oidc-auth/start?providerId=N&state=…`,
which redirects to the identity provider; the callback (`/integration/oidc-auth`) exchanges
the code server-side. That is the Google/Microsoft flow the app already has (ADR-0094) with
a different URL.

How a client learns the providers, read in `PageController::index` and
`OidcIntegrationController`:

- The `oidc_providers` **initial state** of the web page, with `name`, `emailDomain`, the
  six server fields and `authorizeUrl`. The page is the only place a normal user gets it.
- `GET /api/integration/oidc/providers`, the admin CRUD route. `index` has no
  `#[NoAdminRequired]`, so a normal user is refused.

ADR-0078 already rules out both for every other piece of the page's configuration: the app
never scrapes the page, and never behaves differently for an admin.

## Decision

- **The native OIDC path is built and tested, fed by nothing yet.** `AccountSetupForm`
  takes `oidcProviders: [OidcProvider]?` (the initial-state shape). With a list it does what
  the web client does: domain match after the last `@`, case-insensitive; the servers and
  users filled in when the match first appears; no password field; "Connect to {provider}";
  Auto skips discovery; create with `xoauth2` and no passwords; consent at `authorizeUrl`
  with the minted state, completion and cancellation exactly as ADR-0094. `nil` means the
  list is unknown, which is the case on every server today.
- **No store column for the list.** The Google/Microsoft URLs have nullable `login` columns
  that nothing writes. Adding a schema version for a third value no source can fill would
  be migration cost for nothing; the column is added together with the reader, the day
  Mail exposes the list (server-findings 17).
- **While the list is unknown, the form offers the web client's setup page.** For any
  address that is not Google's or Microsoft's, a line under the form reads "Does your email
  domain use single sign-on? Add the account in Nextcloud Mail on the web." with *Open in
  browser* (`/index.php/apps/mail/setup`). The account the web client creates is mirrored
  like any other.
- **Reconnecting an OAuth account is handed to the web client.** An `xoauth2` account's
  Mail server settings gain a *Sign-in* section with *Reconnect in browser*
  (`/index.php/apps/mail/`, where the web client's "Reconnect your mail account" dialog
  shows for a flagged account). The sidebar's warning row says "Reconnect to Mailbox"
  instead of "Change password" for such an account, and shows the web client's expiry
  message when the account payload's `oauthNeedsReauth` is true — even when the connection
  test still passes on the old access token, which is why the web client re-reads the flag.
- **Auto mode does not ask an OIDC address for a password.** The web client's
  `isDisabledAuto` still requires one unless *both* Google and Microsoft are configured,
  although its form hides the password field for an OIDC address — so Auto cannot be
  submitted there on most servers. The app follows the PR's evident intent
  (`if (this.isOidcAccount) return false`) instead of that ordering.

## Consequences

- An OIDC user can add and reconnect their account today, in two clicks through the
  browser, and then uses it natively; sync, send and token refresh are server-side
  (`OauthTokenRefreshListener`) and need nothing from the client.
- The native flow is exercised only by tests until a source exists. When it does, the work
  is a `login` column, the reader that fills it, and one line in
  `AccountSetupModel.apply(login:)`; no protocol or UI work.
- The web setup line shows on every server, including those with no OIDC provider, because
  the app cannot tell them apart.

## Alternatives considered

**Read the admin route when it answers.** Works for admins only; ADR-0078 rejected
admin-dependent behaviour for the same reason.

**Parse the page's initial state.** Rejected by ADR-0078: HTML parsing in a client that has
no other reason to load the page, bound to a template's attribute names.

**Guess the provider from the authorize route** (`providerId` is a small integer). Probing
ids needs a minted state per try and a browser round trip, and still says nothing about
which domain a provider serves.

## Revisit when

Mail exposes the provider list (name, domain, servers, authorize URL) to non-admin users
through an API or a capability — server-findings 17, upstream M-8.
