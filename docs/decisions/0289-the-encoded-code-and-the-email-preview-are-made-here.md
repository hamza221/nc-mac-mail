<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0289: The encoded code and the email preview are made here

**Status:** Accepted, extends [0157](0157-external-invitations-are-online-commands.md)
**Date:** 2026-12-29
**Decided by:** WS-69, from the web client's and the server's source

## Context

Two things of web Contacts' invitations were missing. The page can copy the code in Base64, when an administrator
switched on `ocm_invites_encoded_copy_button`. The form shows what the email will say. No route gives either: the
page makes the Base64 text itself, the preview is written in the page, and the setting is only in the page's
own state.

## Decision

- **Copy encoded code** is always offered beside link and code. It is Base64 of the code, as in the server's emails,
  and follows the rules for the token ([0285](0285-the-invitation-token-is-not-stored.md)).
- **Email preview** folds out in the invitation form once there is an address, for a new invitation and for one that is
  sent later. It has the sentences of the server's email, not the web's preview, which says "Hi there" and other
  things the email does not.
- The sender's name in it is what the server says it is (`GET /ocs/v2.php/cloud/user`), or the login name when that
  does not answer.

## Consequences

- Somebody can copy the encoded code although their administrator hides that button. It says nothing the code
  beside it does not.
- The server writes in the account's language there, and we write in the Mac's. When its text changes, ours is
  behind until somebody reads the source again. The link and the code are not in the preview: they do not exist yet.

## Alternatives considered

**Leave both out.** Nothing prevents them, so there is no reason a user would accept.

**Show the web's preview.** It is not what arrives.

## Revisit when

The server gives an email preview, or the setting, in an API.
