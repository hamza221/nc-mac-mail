<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0180: The invitation's UID is a column on `message`, not on `messageBody`

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-47

## Context

A mail thread and its event are joined by the invitation's UID
([ADR-0148](0148-calendar-integrations-suggest-and-never-act.md)). The UID sits in the body's
`schedulingJSON`, so the obvious home for the column is `messageBody`.

## Decision

- `message.invitationUID`, with a partial index over the rows that have one.
- `MailStore.upsert(body:for:)` writes it in the body's transaction. The envelope write does not
  name the column, so a sync cannot clear it.
- One function reads it, for new bodies and for the migration that fills the existing ones. It
  takes the first UID in the message: an iMIP message is about one event.

## Consequences

- The message list can show an invitation chip without touching `messageBody`, whose rows are
  tens of kilobytes and would be read to their end to reach a last column.
- Removing local copies to save space keeps the join.
- A message whose body was never downloaded has no UID yet.
- The migration reads every stored body once. Measured on 20,000 bodies, 869 MB, in the file
  cache: 0.3 s.

## Alternatives considered

**A column on `messageBody`.** The two costs above.

**An SQL expression over `schedulingJSON`.** The UID is a folded, escaped line of iCalendar inside
a JSON string. SQL cannot read that reliably.

**A table of UIDs per message.** For a message with several invitations, which nobody has seen.

## Revisit when

A real message carries invitations to more than one event.
