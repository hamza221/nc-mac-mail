<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0265: Only what the user typed is checked, and only the web opens from a card

**Status:** Accepted
**Date:** 2026-12-28
**Decided by:** WS-63

## Context

Web Contacts checks an address or website while it is typed and keeps Save off until it is one. It
checks a website for a scheme, but opens one without a scheme with `https://`, and opens every
other scheme except `javascript:`. A shared address book holds what other people wrote, and a card
of another app can hold anything where an address belongs.

## Decision

- An address, a website and coordinates are checked when their text differs from the card's. What
  was there before never blocks saving, not even when its type changes, and is good again when it
  is put back.
- A website typed without a scheme is accepted when it starts with a host name, and saved with
  `https://`. One that was on the card without a scheme opens with `https://` and is not rewritten.
- On a card, `http` and `https` open. Everything else in a website or social profile is text. A
  social profile needs its scheme, because `@ada` is a name and not a page.
- `mailto:` and `tel:` are made by this app from an address or number, never read from a website.
- Coordinates are two numbers and no more. "52,52, 13,405" has four, and reading the first two
  would save another place.

## Consequences

- An intranet name without a dot has to be written with its scheme.
- The web marks a website without a scheme. Ours is saved with one, so the web has nothing to mark.

## Alternatives considered

**Check the whole card on Save.** The user would have to correct another app's data to change a
phone number.

**Open every scheme but a list of bad ones**, as the web does. The list is never complete, and an
app on this Mac can register any scheme.

## Revisit when

People ask for a chat to open from its line. That needs a list of schemes known to be harmless.
