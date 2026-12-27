<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0218: An event from a message starts in the editor, and is one seed

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-56, with WS-53's editor and WS-52's drops

## Context

There are many ways from a message or a person to an event: the ⋯ menu, the date chip, a drop on the
agenda or on the grid, the composer, the contact card. WS-34 had a form of its own for one of them, and
saving an event with people emails them.

## Decision

- All of them make an `EventSeed` and open the one editor. Nothing is saved or sent before **Save**.
- `MessageEventSeed` is the only place that reads a message: the subject without "Re:" and "Fwd:" as the
  title, the sender and the To recipients, the date it names if that is still to come, and the message
  itself, which the editor turns into a link.
- Not invited: the user under any of their addresses, whoever was only in Cc, and anybody when the
  message comes from a mailing list. No-reply addresses never are.
- A drop decides the time, whatever the text says. Of several dropped messages the first one counts.
- **Reply with meeting** opens at once with the opening of the message as its description. The server's
  title and description for the thread replace those when they arrive, unless the user has typed there.
- From the composer To and Cc are invited: whoever writes the message has chosen them.
- Without an editor or a calendar none of this is offered.

## Consequences

- WS-34's meeting sheet is gone.
- An editor that only holds what was filled in closes without a question.
- The event can be made for any login's calendar; those of the login that has the message come first.

## Alternatives considered

**Wait for the server's text before opening.** Up to ten seconds in which a click seems to have done
nothing.

**Invite Cc as well.** They were kept informed, not asked. Adding one is a click, taking back an email
is not possible.

## Revisit when

The editor can edit people (WS-54), and To and Cc could become required and optional.
