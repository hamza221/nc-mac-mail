<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0172: Only a new time asks people again; a new text only raises `SEQUENCE`

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-45, from RFC 6638, the web client and the server's `TipBroker`

## Context

The brief says significant changes raise `SEQUENCE` and reset the other attendees to
`NEEDS-ACTION`. The web client and the server count title, location, description and status as
significant. The web client resets answers only when an event is dragged to another time.
RFC 6638 §3.2.8 resets them when the schedule changes, not when the text does.

## Decision

- A changed `DTSTART`, `DTEND`, `DURATION`, `DUE`, `RRULE`, `RDATE` or `EXDATE` raises `SEQUENCE`
  and resets everybody but the organiser.
- A changed `STATUS`, `SUMMARY`, `LOCATION` or `DESCRIPTION` raises `SEQUENCE` and keeps answers.
- Deleting an occurrence, and shortening a series, raise `SEQUENCE` and keep answers.
- Any other change only updates `DTSTAMP` and `LAST-MODIFIED`.
- A new override continues the series' `SEQUENCE`. The web restarts it at 0, and a client that
  follows RFC 5546 may drop an update numbered below what it has.

## Consequences

- Correcting a typo does not lose twenty acceptances.
- Changing the time in the editor resets answers here, and on the web only by dragging.

## Alternatives considered

**One list for both effects**, as the brief reads. Every small edit would ask everybody again.

## Revisit when

The server resets answers itself (sabre-io/dav#1282).
