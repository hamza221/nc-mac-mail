<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0155: Address book shares are mirrored, and can be changed and ended

**Status:** Proposed
**Date:** 2026-12-24
**Decided by:** v3 contacts plan, measured on the dev server; to be confirmed by WS-65

## Context

The app can share a book but cannot show who has it or take it back. ADR-0096 accepted that,
because neither the mirror nor `DAVClient` could do it. For something that hands other people
the user's contacts, "you cannot see it or undo it here" is a poor answer.

## Decision

- `oc:invite` joins the properties every contacts pass already asks the address book home for.
  The answer is kept per book: principal, display name, person or group, read or read-write.
- The share sheet lists them, with a **Can edit** switch and **Remove** for each.
- Changing and removing are queued like sharing, and show at once. Removing is `oc:remove` in
  the same `oc:share` POST.
- **Unshare from me**: `DELETE` on a book shared to this login removes only this login's
  access (measured: 204, and the owner's book is untouched). It has its own label and its own
  question, never the word Delete.
- New shares stay read-only by default, as on the web.

## Consequences

- One more property in a request that is sent anyway.
- A removed share that is still queued has not been removed yet. The sheet says "Waiting to be
  sent" on that line, because people rely on this one.
- A book shared through a group cannot always be left by one member. The server decides, and
  its refusal is shown.

## Alternatives considered

**Read shares only when the sheet opens.** Fresher, but the sheet would be empty offline, and
the list costs nothing to keep.

**Online commands, as for calendars.** Sharing is already queued here; two behaviours in one
sheet would be worse than either.

## Revisit when

WS-55 has built calendar sharing. The two sheets should look and behave alike.
