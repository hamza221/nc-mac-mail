<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0260: A date without a year is read in every spelling, and written in the card's own

**Status:** Accepted
**Date:** 2026-12-28
**Decided by:** WS-62, measured on Nextcloud 36 (sabre/vobject 4.6.1)

## Context

vCard 4.0 leaves a year out (`BDAY:--0214`). 3.0 cannot, so Apple put a placeholder and a
parameter there, and the server does the same when it gives a 4.0 card out as 3.0, which is
what we ask for: `BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-14`. We ignored the parameter and showed
the year 1604. Others write it differently:

- Web Contacts keeps the real year in a 3.0 card: `BDAY;X-APPLE-OMIT-YEAR=1990:1990-03-05`.
- Some iOS versions write 1604 without the parameter. The server's birthday calendar takes
  1604 for "no year" for that reason.
- A 4.0 `ANNIVERSARY` comes out of the same conversion as two dates, `X-ANNIVERSARY` and
  `ITEM1.X-ABDATE` with the label `_$!<Anniversary>!$_`, and no `ANNIVERSARY` at all. We
  showed none.

## Decision

- No year: the year is left out, is the one the parameter names, or is 1604. A year other than
  the one the parameter names is a real year, as in the server's own conversion: somebody set it
  and left the parameter behind.
- A date is written as its card's version can say it: `--0214` in 4.0, the parameter with 1604 in
  3.0. A year removes the parameter.
- An anniversary is read from any of its three spellings, and a change is written to all that
  are there. One that is new is `ANNIVERSARY`, as web Contacts writes it.
- Setting the day that is already there changes nothing, whatever the spelling.

## Consequences

- Nobody was born in 1604 as far as this app is concerned.
- An anniversary changes up to three lines. They are one fact; changing one would give the
  contact two anniversaries when the server converts it back.
- Removing the year in a 3.0 card forgets it, where web Contacts leaves it in the parameter.

## Alternatives considered

**Any `X-APPLE-OMIT-YEAR` means no year**, as web Contacts shows it. It hides a year that a client
without support for the parameter wrote.

**Ask the server for 4.0.** It would convert in the other direction, with losses of its own, and
an edit would turn every 3.0 card into 4.0.

## Revisit when

The server stops converting, or vCard 3.0 is no longer what other clients read.
