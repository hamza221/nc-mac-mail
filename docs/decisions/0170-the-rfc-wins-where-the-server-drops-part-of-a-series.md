<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0170: Recurrence follows the server where the RFC is silent, and the RFC where the server drops part of a series

**Status:** Accepted, refines [ADR-0143](0143-our-own-recurrence-engine-tested-against-the-server.md)
**Date:** 2026-12-24
**Decided by:** WS-45, from 65 series recorded on Nextcloud 36.0.0 dev (sabre/vobject 4.6.1)

## Context

ADR-0143 says we agree with sabre wherever it differs from RFC 5545. The recordings show two
kinds of difference. In some the RFC leaves a case open, or both answers are sensible. In
others sabre reads a part of the rule and ignores it, so meetings are missing or invented. The
web client does not use sabre to draw the calendar, so following sabre there would also
disagree with what the user sees in the browser.

## Decision

**We follow the server** when the RFC gives no answer or the RFC's answer loses a meeting:

- `DTSTART` is always the first occurrence and counts, even if the rule would not produce it.
- `COUNT` wins over `UNTIL` when both are there. An `UNTIL` before the start means "once".
- `UNTIL` as a date on a timed series is midnight in the series' zone, so that day is out.
- A time that spring skips happens an hour later. The RFC drops that occurrence.
- `HOURLY` steps on the wall clock, so the hour that autumn repeats happens once.
- An ordinal in a weekly or daily `BYDAY` is ignored.

**We follow the RFC** when the server drops or bends part of the series. The list, each with a
recorded fixture, is [server finding 50](../feedback/server-findings.md). The largest: a rule
next to an `RDATE`, `BYMONTH` in a monthly rule, minutely and secondly rules, a custom
`VTIMEZONE`, `RANGE=THISANDFUTURE`, and the first of the two 02:30s in autumn.

A `TZID` that neither the system nor the object defines is read as floating. The clock reading
is the only thing we know to be true.

Anything outside the RFC, and combinations it forbids, is an unsupported rule: shown once, and
never rewritten.

## Consequences

- `ICalOracleTests` holds both lists. A row of the second one fails when the server starts to
  agree, so the difference cannot outlive its reason.
- For the series in the second list, the server's own reminder emails and free/busy can
  disagree with what this app shows.
- Work is bounded by a limit of occurrences and a budget of 200,000 steps, and a result that was
  cut short says so. Release build on a busy M-series Mac, 2026-12-24:

| Case | Time |
| --- | --- |
| `FREQ=SECONDLY` without an end, a month 9 years after its start, stopped at 5,000 | 7.6 ms |
| One endless weekday series, one month, 22 occurrences | 47 µs |
| The same series, one year, 261 occurrences | 0.30 ms |
| Its bounds | 18 µs |
| Parsing the object | 47 µs |
| A rule that never matches, over all time | 3.0 ms |
| `MINUTELY;BYHOUR=8,9;COUNT=900000000`, the worst found | 25 ms |

So the 500 endless series of ADR-0142 cost about 24 ms for a month, before caching.

## Alternatives considered

**Copy sabre everywhere**, as ADR-0143 says. A weekly meeting with one extra date would show two
meetings out of fifty.

**Follow the RFC everywhere.** A 02:30 event would vanish on one day a year here and nowhere else.

**`Calendar.RecurrenceRule`.** Not tried: its answers for the cases above are Foundation's, and
each would need correcting. Plain integer arithmetic was needed for the speed anyway.

## Revisit when

A row of the second list fails because the server changed, or users report reminders at other
times than the calendar shows.
