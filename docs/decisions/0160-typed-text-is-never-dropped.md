<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0160: Text still in a field is taken in or refused aloud, never dropped

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** issue #47

## Context

Text in To, Cc, Bcc, a search address or a meeting attendee became part of the message only on
Return. Send, Search and Create ignored it without a word. Undo had the same fault the other
way round: the button outlived the sender's window and then did nothing.

## Decision

- The text belongs to the model, not to the field. Every way to send goes through
  `ComposerModel.requestSend`, which commits complete addresses and otherwise stops, names the
  field, moves the focus there and announces it. Send is enabled by a typed address alone.
- Send now clears the schedule only once the recipients are in order.
- Search and Reply with meeting follow the same rule. Search refuses an incomplete address
  because addresses match exactly: it could never find anything.
- The app and `OutboxSender` share one deadline, `OutboxConfiguration.undoDeadline`. The Undo
  button goes when the sender would refuse it, and a lost race is said.
- Send and Send options are two controls. The arrow of a `Menu` with a primary action cannot be
  given its own accessible name.
- Removing a step of a quick action waits for Save. The web deletes it at once; here Cancel
  means cancel.

## Consequences

Someone who left half an address in Cc on purpose has to clear it before sending.
