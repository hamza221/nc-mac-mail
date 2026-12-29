<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0283: A team's password and invitation code are not kept

**Status:** Accepted, extends ADR-0018, ADR-0067
**Date:** 2026-12-28
**Decided by:** WS-67, on the answers of Nextcloud 36

## Context

The server's answer for a team is stored as it came. For the owner it includes the password for files shared
to the team, which is a hash today and plain text in data from old servers, and the invitation code of the
team. The app needs neither.

## Decision

- Both are removed before the answer is stored. What is stored is whether there is a password.
- The settings never show the old password. An empty field keeps it, a text replaces it.
- A new password is sent, and neither stored nor logged.

## Consequences

- A copy of the database gives nobody the password or a way into the team.
- Invitation codes would need another request if the app ever offers them.
