<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0152: Contacts parity is completed against the web client's source

**Status:** Proposed
**Date:** 2026-12-24
**Decided by:** v3 contacts plan; the comparison was requested by the product owner

## Context

[ADR-0064](0064-v2-parity-scope.md) put Nextcloud Contacts in v2's scope, and its rows C1 to
C13 are Done. They were written from the user manual, which describes far less than the app
does. Read against the source of `nextcloud/contacts` main at `2721dee` (8.11.0-rc.1), 32
features are missing, some of them recorded as accepted gaps in ADR-0096, 0097 and 0102.

## Decision

- The yardstick is the signed-in surface of web Contacts at that commit. Rows C14 to C45 are
  in scope.
- **Teams:** what web Contacts offers for teams, on every server version. From Nextcloud 35
  its team pages are switched off in favour of the Teams app, whose extra features (invitation
  links, tabs, favourites, team folder management) are not in scope.
- **Hidden, not disabled,** when the server lacks something, as
  [ADR-0151](0151-server-features-come-from-the-version-and-the-app-list.md) decided. The
  versions are in [server-features.md](../reference/server-features.md#contacts).
- Not built, because it is not a signed-in feature or already has a native form: the
  "select your server" page for people who receive an invitation, admin settings, the audit
  log, the Files app's import action (we open `.vcf` files instead), and the entry in the
  server's contacts menu.

## Consequences

- Eight workstreams, of which the first three need no new request.
- The accepted gaps end: "Not grouped" (0102), listing and ending shares, the merge's dropped
  properties and the per-Mac social switch (0096). Each is reopened by the ADR that replaces
  that part.
- Features that go beyond the web are not planned here. The calendar plan already adds
  meetings, birthdays and "Meet with a team" to contacts.

## Alternatives considered

**Leave contacts as they are.** Contacts can be read and written, but anyone who keeps groups
or a shared address book in order still needs the browser.

**Follow the Teams app instead of web Contacts.** It is a larger, moving product of its own.

## Revisit when

Web Contacts gains a surface not listed in the matrix, or the Teams app is wanted natively.
