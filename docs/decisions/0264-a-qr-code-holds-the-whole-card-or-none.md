<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0264: A QR code holds the whole card without its picture, or there is none

**Status:** Accepted
**Date:** 2026-12-28
**Decided by:** WS-63

## Context

Web Contacts shows a contact as a QR code: the card without its picture. The largest QR code holds
2,331 bytes at the web's correction level, and a card with a long note is longer. Web Contacts then
shows nothing and says nothing.

## Decision

- The code is the card as it is stored, without `PHOTO`, at correction level M, made with Core Image.
- A card of more than 2,331 bytes gets no code. The sheet says that it is too large and names the
  export instead.
- The code is drawn at 400 points with a margin of four modules, on white in dark mode too.

## Consequences

- A code that is shown can be read. Measured: codes of 200, 900 and 2,331 bytes, drawn at one
  pixel per point, are read back by Vision as the same text. A real phone was not tried.
- Lines of other apps are in the code, because they are part of the card, and count towards the
  limit.

## Alternatives considered

**Leave out what does not fit**, notes first. The person who scans it would not know that
something is missing.

**A smaller correction level**, which holds 2,953 bytes. It moves the limit by a quarter and makes
every code easier to misread.

## Revisit when

Somebody has a card that is too large without a long note.
