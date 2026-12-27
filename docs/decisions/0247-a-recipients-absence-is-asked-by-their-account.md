<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0247: A recipient's absence is asked by their account on the server

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-61, on the answers of Nextcloud 36

## Context

"Sookie is away until 12 January" in the composer. The server tells it by user id
(`GET …/outOfOffice/{userId}/now`), and a recipient is an address. Nobody must be told about somebody else
with a similar name.

## Decision

- The user id comes from the mirrored system address book, whose cards have it as their `UID`. Only an
  exact address counts, in any case. The user's own cards never do.
- A person who is not in that book, or whose card has no address there, is unknown, and nothing is said.
- The answer is a `serverResult` row of the kind `absence` with the user id as its key (ADR-0067). It is
  kept for an hour. 404 is an empty row: the person is not away. It is asked again after 15 minutes.
- The first ten recipients are asked about. Three are named, the others counted.
- Hidden where the server has no absences or has them switched off (ADR-0151), also when an old row is
  still there. A row whose last moment has passed says nothing.
- The replacement is named as the server names it. It is not added as a recipient.

## Consequences

- One request per recipient and hour. There is no way to ask for several.
- Servers that hide users from each other show no line. That is what they were set up for.

## Alternatives considered

**Searching for sharees by address.** A request per keystroke, for the id the mirror already has.

**The local part of the address as a user id.** It is somebody else's too often.

## Revisit when

The server answers for several people at once, or tells an absence that is still ahead.
