<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0207: The calendar finds any word anywhere, in the grid and in the whole mirror

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-52, from `eventSourceFunction.js` and measurements

## Context

The web's search hides what does not match from the page that is showing. A match is **any** of the words
as a part of the text. An event next month is not found. The store has an index (WS-47) that wants
**every** word, from its beginning, as mail's search does.

## Decision

- One matcher, `CalendarSearchTerms`: any word, any part of one, without case or accents.
- The grid is filtered with it as on the web, date by date. A panel beside it lists every match in the
  mirror, the next ones first.
- The panel reads the text of all shown events instead of the index: 45 ms for 10,000 events, compiled
  with `-O`, off the main thread. The index stays for Spotlight and for whoever wants every word.
- Mail's **All Mail** search shows up to three events above the messages, those with the most of the
  words first, and leads to the calendar for the rest. A search of one mailbox shows none, and neither
  does one with a filter such as Unread.

## Consequences

- The grid and the panel never disagree about an event.
- Two searches in one app follow different rules: mail wants every word, the calendar any. Ordering by the
  number of words makes that harmless in the place where they meet.
- With a much larger calendar the panel lags behind typing. The grid does not.

## Alternatives considered

**The index with `OR`.** Fast, and "oard" no longer finds "Board", so the panel would miss what the grid shows.

**Every word, as in mail.** Better, and not what the web does.

## Revisit when

Somebody has 50,000 events.
