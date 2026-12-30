<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0291: A log names the field that was wrong and quotes nothing of the answer

**Status:** Accepted
**Date:** 2026-12-29
**Decided by:** WS-69

## Context

When an answer could not be decoded, `MailClient` logged the whole `DecodingError`, publicly. Its text has pieces of
the answer: a value no case of an enum has, a number that is too large, and dictionary keys, which can be a mailbox or
a contact. An invitation list has every token in it.

## Decision

- `MailLog.shape(of:)` is what is logged: what was expected and where, as `not Int at *.0.id`. Only field names from our
  own types appear. Everything else in the path is `*`.
- An invitation command that could not read its answer hands on an error without the original one, like a broken
  connection does ([0285](0285-the-invitation-token-is-not-stored.md)).

## Consequences

- A log no longer says which unknown value a server sent. To find that out, somebody has to look at the answer.

## Alternatives considered

**Mark it private.** Then the log says nothing at all, and which field broke is what a bug report is for.

**Only for invitations.** Mail has names and addresses in the same places.

## Revisit when

An endpoint fails in the field and the path is not enough to find out why.
