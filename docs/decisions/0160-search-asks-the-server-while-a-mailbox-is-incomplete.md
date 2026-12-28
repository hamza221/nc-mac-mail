<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0160: Search asks the server while the current mailbox is incomplete

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** issue #30, and reading `MailSearch`, `FilterStringParser` and `MessageMapper::findIdsByQuery` in `nextcloud/mail` main

## Context

Search reads the mirror ([ADR-0003](0003-local-first-full-mirror.md)). Until a mailbox is
enumerated, a message stage 1 has not reached does not exist there, so search answers "no
results" for mail the user knows they have. The coverage footer counts mirrored messages only
and cannot say how many are missing.

`GET /api/messages` takes a `filter`. Without a `body:` term the server answers it from its own
database. With one it runs a live IMAP search.

## Decision

- When the scope is **This mailbox**, the mailbox's `envelopesComplete` is false and the app is
  online, a 500 ms pause in typing sends the search to the server too. Local results do not wait.
- The hits are written to `message`, and the live query shows them. No view sees a response.
- `envelopeCursor` does not move. Stage 1 reads the whole mailbox as before
  ([ADR-0030](0030-stage-one-owns-its-cursor.md)).
- Only messages the mirror does not have are written, and none with a queued operation. A hit
  never undoes a change or a delete the server has not heard of yet.
- A sync claims only messages on the enumerated side of `envelopeCursor`. The server answers with
  everything newer than the oldest id claimed, unpaginated, so one old hit in the window would
  download the mailbox in one response, which [ADR-0220](0220-the-first-mirror-asks-for-everything-once.md)
  has just stopped doing.
- The filter may match too much, because the local query decides what is shown. Of the words in
  the field only the longest is sent: the server joins several with OR.
- At most three pages of 100 per search.
- No body search. No server search in **All mail**, which would take one request per mailbox.

## Consequences

- One to three requests per pause in typing, only while a mailbox is incomplete.
- A common word can have more than 300 hits. The oldest wait for the backfill.
- Until the backfill reaches a hit, a flag change or deletion made elsewhere does not reach it.
- A word is only found on the server in the subject, sender or `To:`. Preview, body and `Cc:`
  matches wait for the backfill, and so does a search by tag or "To me" alone.
- The server ignores a mailbox its own cache has not seen and answers with an error. The local
  results then stay as they are, and the log says why.

## Alternatives considered

**Body search as well.** A live IMAP search on every pause in typing is slow, and its hits would
not match locally until their bodies were downloaded.

**Show the server's hits without storing them.** A second list with its own rows, actions and
offline behaviour, and a view that renders a response.

**Move the backfill to the searched mailbox.** Simpler, but a large mailbox still takes minutes
to reach an old message.

## Revisit when

The server gets a search route that spans mailboxes, or a body index of its own.
