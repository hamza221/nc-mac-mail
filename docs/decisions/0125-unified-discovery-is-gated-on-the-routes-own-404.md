<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0125: Unified discovery and JMAP creation are gated on the route's own 404, not on a version

**Status:** Accepted
**Date:** 2026-12-16
**Decided by:** parity work for nextcloud/mail#14215, #14216, #14218 (JMAP accounts), from
reading `DiscoveryController`, `AccountsController::create` and the release tags of
nextcloud/mail

## Context

Mail 6.0 replaced the account form's three lookups (`GET /api/autoconfig/ispdb`, `/mx`,
`/test`) with one `POST /api/discovery`, which finds IMAP and JMAP servers together, and
taught `POST /api/accounts` to create a JMAP account (`protocol: "jmap"`, `path`). The
native client still has to work against the 5.x servers people run, where neither exists:
there, the discovery route is a 404, and a create with `protocol: "jmap"` is read as an IMAP
create against the JMAP host and fails with "IMAP server is not reachable".

The app has no user-readable source for the Mail app's version (ADR-0078: capabilities
carry no `mail` section; the app list is admin-only). The one field that looks like
evidence is misleading: the account payload's `protocol` appeared in **5.11** (the first
JMAP work, accounts added by an admin with `occ`), months before discovery and JMAP creation
reached users in 6.0.0-beta.1. The fixtures recorded on 2026-10-03 already carry
`"protocol": "imap"` from a server without either route.

## Decision

The route is asked, and its answer is the gate:

- Auto mode calls `POST /api/discovery` first. A 404 (`MailError.notFound`) means a server
  before 6.0: the same run falls back to the ISPDB → MX → port-probe sequence, and the form
  stops offering JMAP for the rest of the sheet's life.
- One piece of stored evidence skips the round trip: a mirrored account whose payload has
  **no** `protocol` key comes from a server before 5.11, so neither discovery nor JMAP is
  offered and the lookups run directly. A payload *with* the key proves nothing and is not
  used as evidence either way.
- With no evidence (a first account on a 5.11–5.13 server, before Auto has run once) the
  Manual protocol picker offers JMAP — ADR-0078's "feature on"; the server's refusal is
  shown verbatim.
- Discovery's other failures are not fallbacks: a 429 is "Configuration discovery
  temporarily not available", anything else the generic line, as in the web client.

The account kind itself (`protocol`, missing ⇒ IMAP) is mirrored independently of this
gate, into `account.mailProtocol` (schema v6), because a 5.11 server can already hold JMAP
accounts that the Mail server settings and the tag list must treat as JMAP.

## Consequences

- No version table to maintain and no new probe: the request the user's action needs is
  the probe, and its cost on an old server is one 404 per setup sheet.
- The 404 is remembered for the sheet, not for the login, so a 5.x server pays it again
  each time Auto runs in a new sheet. Storing it would need a login-level fact nothing else
  uses; the price was judged smaller than the column.
- A 5.11–5.13 user who picks JMAP in Manual before ever running Auto gets the server's
  IMAP connection error rather than a hidden option. Rare (JMAP setup on a server that
  cannot do it) and recoverable.
- The discovery stream is read whole (`MailClient.postLines`) and written to a
  `serverResult` row; the per-step progress the web animates (`AccountFormDiscoveryProgress`)
  is not shown — the button says "Looking up configuration" until the candidates are in.
  Showing it live would mean a view watching a network stream, which the invariant forbids,
  or a row written per line for a few seconds of animation.

## Alternatives considered

**Gate on the payload's `protocol`.** The obvious "payload is the evidence" rule, as
`imipCreate` gates the calendar switch. Lost because the field predates the routes by two
minor releases: it would send 5.11–5.13 servers to a route that 404s anyway, and could not
be trusted to hide JMAP where it cannot be created.

**Gate on a version number.** No user-readable source exists (ADR-0078), and scraping the
web page was ruled out there.

**Keep the old lookups everywhere and add JMAP only in Manual.** Simpler, but drifts from
the web client, which no longer runs the old lookups at all and recommends JMAP when a
server offers both.

## Revisit when

Mail exposes its version or feature set to non-admin users (the server-findings request in
ADR-0078), or the oldest supported server is 6.0, at which point the fallback and this gate
are deleted.
