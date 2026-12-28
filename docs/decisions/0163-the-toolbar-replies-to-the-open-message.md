<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0163: The toolbar replies to the open message

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** issue 32

## Context

Reply and Forward were only in the message's header, which moves with the thread summary and the
collapsed messages above it, so people had to look for them. Every other toolbar action works on
the list's selection. In a conversation the pane can have another message open than the selected one.

## Decision

- Reply, Reply all and Forward are the first toolbar buttons, always in the same place.
- They act on the message open in the pane, which the pane reports to `TriageContext`.
- Reply all is its own button, disabled for a single recipient, so no button changes meaning
  between messages. On a follow-up, Reply becomes "Follow up", as in the header.

## Consequences

- With several messages selected none is open, so the three are disabled.
- The header keeps its own buttons, beside the message they answer.

## Alternatives considered

**Act on the selection.** Reply could then answer another message than the one being read.

**One button that is Reply or Reply all, as in the header.** Shorter, but it leaves no Reply to
the sender alone in the toolbar.
