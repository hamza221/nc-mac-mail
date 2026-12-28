<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0261: A contact is edited line by line, and a line has types or a label

**Status:** Accepted
**Date:** 2026-12-28
**Decided by:** WS-62

## Context

The editor and the groups list both change cards that other clients also write, and every line
they do not mean to change must stay byte for byte
([ADR-0075](0075-lossless-raw-line-retention.md)). A custom label is not on its line at all: it is
a second line, `X-ABLABEL`, in the same group, and a group can hold more than two lines.

## Decision

- What a card has once is a property of `VCard` that can be set. What it can have several of is
  a list of rows (`rows(_:)`, `setRows(_:for:)`): a row knows which line it came from, so an
  unchanged row is not written, a changed one is written in place, and a new one goes last.
- Types are a set. `PREF` and `INTERNET` are not in it and stay on the line.
- The label comes and goes with its line. When another line shares the group, the edited line
  leaves it and the other keeps its label; web Contacts takes the label from both.
- A new group is `nextcloudN`, as on the web. Groups match without case, because the server writes
  them in capitals.
- The menu entry for a line's types is the one that says most of them **and nothing else**, and
  `VOICE` counts least. Web Contacts counts only what is common, so it calls a `VOICE,FAX` number
  "Home", and `HOME,CELL,VOICE` as well.
- The web's choices are data in `NCMailCore` with English names. Translating them is the app's.

## Consequences

- An edited line is written anew: the types in capitals, a quoted list without its quotes.
- For the few combinations above, the web and this app name a line differently. The card is the
  same.
- A row is only good for the lines it was read from. Reading rows, changing the card's lines of
  that field and then writing the old rows is a mistake the type cannot prevent.

## Alternatives considered

**Edit by index in the card.** An index moves when a label line goes, which the caller does not
see.

**An identity on each line.** It would be part of every comparison of two cards, or excluded from
each by hand.

## Revisit when

Web Contacts changes how it groups or matches.
