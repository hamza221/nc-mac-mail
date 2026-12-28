<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0117: The thread view's mailbox icon shows on every message, and the thread stays one mailbox

**Status:** Accepted
**Date:** 2026-12-16
**Decided by:** the parity drift row for nextcloud/mail#13486

## Context

nextcloud/mail#13486 puts an `NcChip` with the message's `MailboxIcon` before the sender of
every `ThreadEnvelope`, titled and `aria-label`led with `MailboxTranslator.translate`. It is
shown whenever the store knows the mailbox (`v-if="mailbox"`), not only when the thread
spans mailboxes. On the web the thread comes from the server and holds the conversation
across the account's mailboxes, so the icon tells an Inbox message from its reply in Sent.

The native thread is `MessageSQL.thread`: the selected message's mailbox only
([ADR-0038](0038-the-message-view-observes-the-thread.md)). Only the summary gate counts
across mailboxes (`conversationSize`).

## Decision

Match the web's rule: every message of the thread view, collapsed row and expanded header,
shows its own mailbox's icon, with the mailbox's name (the sidebar's translated name for a
top-level special folder) as `.help` tooltip and VoiceOver label. The icon comes from the
sidebar's table (`MailSymbol.mailbox(role:isShared:isSnooze:)`), now shared by both. The
open message's mailbox row is observed once for the whole thread, so a message with no
thread has its icon too and a renamed folder is renamed here. A message whose mailbox row is
not mirrored shows none.

The thread query is not widened to the account in this change.

## Consequences

- Until the thread spans mailboxes, every icon in one thread names the same mailbox: right,
  but redundant with the sidebar's selection.
- Widening `observeThread` to the account is its own change: it touches what actions,
  print and the summary gate act on, and the list's thread counts. When it lands,
  `MessageViewModel.mailboxBadge` becomes one per mailbox; the views already take one per
  message.

## Alternatives considered

- **Show the icon only when the thread spans mailboxes.** Not what the web does, and the
  native thread never would, so the feature would be dead code.
- **Widen the thread now.** Larger than this row and in another workstream's files.
