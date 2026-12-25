<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0220: The first mirror asks for everything once, and stores bodies together

**Status:** Accepted — changes what priming does in [ADR-0030](0030-stage-one-owns-its-cursor.md)
**Date:** 2026-12-24
**Decided by:** the audit on issue #29, from the server's source and a live comparison

## Context

The first mirror of 155 messages took 277 requests, and 110 of them were
`GET /html?plain=true` after a `GET /body` that already carried the same text. Priming sent an
empty `ids`, which released servers answer with the whole mailbox in one response, and stage 1
then downloaded it again in pages. Bodies waited until every folder was enumerated. Two were
fetched at a time, and each held its slot until its own database write had finished, about
240 ms with the app's live queries open (issue #41).

## Decision

- **One request per body.** `body` in the `/body` response is stored. Both routes call
  `IMAPMessage::getHtmlBody` in every version read (4.3, 5.0, 5.5, 5.7, 6.1), and 98 of 98
  live messages were byte for byte equal.
- **Prime with `ids: [0]`.** No message has that id. A released server then looks for messages
  newer than one that does not exist and finds none; Mail 6.1 returns nothing for a mailbox it had
  not cached, and at most its first page for one it had. The response is ignored.
- **A mailbox the server forgets mid-walk is walked again from the start.** Its messages get
  new ids, so the stored cursor is cleared before the mailbox is primed again. The full priming response used to cover this by accident.
- **Bodies start when the inbox is enumerated**, beside the remaining folders. Each finished
  folder starts one more pass of the queue, and the last starts after the last envelope.
- **Three bodies at a time per account, until the first 429 or 503.** Then one for the ten
  minute cooldown and two afterwards, until relaunch. The total stays four, so no account can
  hold every slot. The mirror waits out `Retry-After` without the shared slot. `MailClient`
  has by then waited up to three times with it, so two refusing accounts can still hold up a
  third.
- **The bodies of about a second are stored in one transaction**, at most 16, after their slots
  are free.

## Consequences

Measured in a release build against a fake server with real latencies (`/body` 1.0 s, `/html`
0.33 s) and the app's live queries open, 400 messages, 71% of them HTML: 257 s became 137 s,
and the first inbox body came after 2.8 s instead of 5.6 s. With 2,000 messages, 3,456 requests
became 2,035, 86.8 MB became 45.7 MB, and 2,032 transactions touching `message` became 699. At
that latency three bodies share a transaction. The limit of 16 is for faster servers.

The number of write transactions no longer follows the number of bodies, which is what makes
three at a time affordable before #41 is done. A killed app loses at most the bodies waiting for
that transaction, and fetches them again. Pausing stores them first. Opening a message that is
waiting stores it at once.

`MirrorBudget` now gives up a slot instead of handing it over while more are out than the limit
allows. With more workers than slots there is always somebody waiting, and a lowered limit
would otherwise never have taken effect.

## Alternatives considered

**Trust the priming response when its size equals `stats.total`.** Saves the page walk, but
keeps the one response of about 50 MB for a 50,000-message folder, and shows nothing until it
has arrived.

**Four at a time per account**, as the audit suggested. Measured before release: four bodies
plus two folder pages fill all six connections `URLSession` opens to one host, so a message the
user opens has to wait for a slow body. And four is the whole shared budget, so one throttled
account stopped the downloads of every other.

**Keep two at a time until #41 lands**, as the audit suggested. The reason was the write cost,
and sharing a transaction removes most of it.

**A timer for the write.** The next body to arrive does the same job, and the end of the stage
stores what is left.

## Revisit when

The server offers a bulk body endpoint, or `/body` stops carrying the sanitised HTML.
