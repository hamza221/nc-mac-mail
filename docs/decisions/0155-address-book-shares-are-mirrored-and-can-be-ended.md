<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0155: Address book shares are mirrored, and can be changed and ended

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** v3 contacts plan, measured on the dev server, confirmed by WS-65

## Context

The app can share a book but cannot show who has it or take it back. ADR-0096 accepted that,
because neither the mirror nor `DAVClient` could do it. For something that hands other people
the user's contacts, "you cannot see it or undo it here" is a poor answer.

## Decision

- `oc:invite` joins the properties every contacts pass already asks the address book home for.
  The answer is kept per book in `addressBookShare`: principal, display name, read or read-write. The
  principal says whether it is a person, a group or a team.
- The share sheet lists them, with a **Can edit** switch and **Remove** for each.
- Changing and removing are queued like sharing, and show at once. The row says that it waits
  (`pendingChange`), and one being removed stays until the server has done it. Only the last change of
  a share is sent. Removing is `oc:remove` in the same `oc:share` POST.
- After sharing, the app asks who the book is shared with now, because the server skips a share it does not
  allow and answers 200 ([ADR-0273](0273-a-contact-change-the-server-refuses-waits-with-a-reason.md)).
- **Unshare from me**: `DELETE` on a book shared to this login removes only this login's
  access (measured: 204, and the owner's book is untouched). It has its own label and its own
  question, never the word Delete. In the queue it is `addressBookDelete`: one request, two meanings.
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
