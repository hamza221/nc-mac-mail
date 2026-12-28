<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0130: Queued settings are column changes the store re-applies, and a refused signature is put back and reported

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** the signature audit behind issues #34–#37, which reproduced each loss below
with a fake transport

## Context

Account settings, signatures and aliases go through the offline queue (WS-22), and users lost
signatures in it:

- A refresh of `GET /api/accounts` wrote the server's old value over an unsent one. Another
  account's scheduler could do it too: each one writes every account of the login, but drains
  only its own queue. An alias created offline disappeared the same way.
- The local effect of a change, and its reversal, were whole records. Discarding a folder
  setting wiped a signature saved after it, and two changes made together lost one of them.
- A signature for an alias whose create had failed once was dropped as if the alias had
  vanished.
- A signature the server refused was dropped (403, 404, 409) or retried forever (400, 413,
  422, 500). Either way the app kept showing it and nobody was told.

## Decision

**One translation from a queue row to columns, in the store.** `SettingsChange` reads a queued
`patchAccount`, `setSignature`, `createAlias`, `updateAlias`, `deleteAlias` or
`setAliasSignature` row and says which columns it sets. The optimistic write, the write-back on
success, the reversal and the masking of a server read all use it. When an older change settles
while a newer row sets the same column, the column stays and the value goes into the newer
row's `before`.

**The mask is inside the store's write.** `MailStore.upsert(accounts:)` and
`replaceAliases(_:accountId:)` replay the queued rows in the transaction that writes the
listing, so no caller can forget to. That is the shape
[ADR-0037](0037-the-queue-is-read-twice-around-the-sync-write.md) wanted for messages.
`replaceAliases` also keeps the local id of an alias it already has.

**A read that began before a change settled does not undo it.** Callers take
`settingsReadMark()` before the request and pass it with the answer. Columns and aliases
settled since then keep their local value. The marks are in memory: no request outlives the
process.

**A row waits for the create it depends on.** An unresolved placeholder defers the row without
counting an attempt or stopping the pass. The row is dropped only when no create for that
placeholder is queued. This holds for tags, text blocks, quick actions, their steps and
mailboxes as well as aliases.

**A signature the server will not take is put back and reported.** For `setSignature` and
`setAliasSignature` only:

| Answer | Outcome |
| --- | --- |
| 400, 403, 404, 409, 410, 412, 413, 422 | refused at once |
| 500 | refused at the fifth failure (`visibleAfterAttempts`), retried until then |
| 401, 429, 502, 503, 504, offline | retried as before, never refused |

A refusal reverts the signature column, records the failure in `meta` in the same transaction,
and re-reads the accounts once after the pass. `MailStore.observeSignatureSave` reports `idle`,
`pending`, `saved` or `failed`. The message is the queue's own wording: a server's answer can
quote what it was sent.

A newer save of the same signature starts its own attempt count, because the limit gives up on
a text, not on the setting.

## Consequences

- The outcome of the last save of each signature is stored until the next save of it, so
  `saved` is also what an observer sees after a relaunch. A view that wants to say "Saved" only
  once has to watch for the change from `pending`.
- A 500 caused by a server fault that lasts through five attempts (about three minutes) also
  reverts the signature. The user is told and can save again.
- Other settings keep the old rule: dropped on 403, 404 and 409, retried on everything else.
  Their local value is right again after the next account refresh, which a 403 now triggers.
- `NCMailStore` knows six of the queue's kinds and the keys of their payload. The column
  mapping is in one file, and the queue uses it instead of its own.

## Alternatives considered

- **Mask in each caller, as `SyncScheduler` does for flags.** Five callers write accounts and
  two write aliases, some of them for accounts whose drainer they do not have.
- **A table for save outcomes.** It needs a migration for one small value per signature.
  `meta` already holds the placeholder map.
- **Treat every 5xx as a refusal at the limit.** A 502 or 504 comes from a proxy and says
  nothing about the signature.
- **Give every settings kind the refusal rule.** A toggle that snaps back is visible where the
  user left it. A signature is not looked at again until it is in a sent message.

## Revisit when

- Another settings kind needs its outcome shown: the refusal rule and the `meta` record are
  per kind, not per signature, in everything but name.
- The server validates signatures and says why it refuses one in a form that is safe to show.
