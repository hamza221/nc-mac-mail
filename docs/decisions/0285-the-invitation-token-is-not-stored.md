<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0285: The invitation token is not stored

**Status:** Accepted
**Date:** 2026-12-28
**Decided by:** WS-68

## Context

The server names an external invitation by its token, and the token is also what lets somebody accept
it. Whoever has it gets the inviter's name, address and Federated Cloud ID, and becomes one of their
contacts. The list answer has the token of every open invitation, and each command needs one in its
path. [ADR-0067](0067-server-results-are-rows.md) would store the answer as it came.

## Decision

- **The `invitations` row has no token.** For each invitation it stores `key`, the SHA-256 of the token,
  and what the list shows: address, name, created, expires. The token is random, so its hash does not
  lead back to it. The sidebar, the list and the selection use `key`.
- **A command reads the list again** and finds the token by `key`. Nothing in the app keeps it between
  two commands. When it is not there any more, the command stops with "no longer open" before it does
  anything.
- **Copying is an answer, not a row.** `ServerResultFetcher.copy` returns the link or the code and the
  view puts it on the pasteboard. This is the one thing the network says that does not go through the
  database, because the database is where it must not be.
- **In code the token is an `InvitationToken`**, which describes, dumps and interpolates as its type
  name. A transport error is rebuilt with its code only: `URLError` carries the address it failed on,
  and here the address has the token in it.
- It is never on screen. After copying, the app says that it copied. The only token somebody sees is one
  they pasted themselves.

## Consequences

- The mirror, a backup of it and a bug report with it hold no way to accept an invitation. They do hold
  the addresses of the people invited, like the rest of the mirror.
- One more small request for each command, and copying needs a connection. A link copied offline could
  belong to an invitation that was accepted days ago.
- The pasteboard has the token after copying, and a clipboard manager may keep it. That is what the user
  asked for.

## Alternatives considered

**Store the token, as mail bodies are stored.** Simpler, and copying would work offline. But nothing on
this Mac needs it between two commands.

**Keep tokens in memory.** Saves the request, and then a command can act on an invitation that is gone.

**Keep tokens in the Keychain.** Secrets we do not need, to be kept in step with a list that changes on
the server.

## Revisit when

The server gives invitations an id that is not the secret.
