<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# The offline mutation queue

*Every change the user makes is written locally and replayed to the server. This is how.
Decision record: [ADR-0005](../decisions/0005-offline-mutation-queue.md).*

## The rule

**A triage action is one local transaction, and a promise to tell the server.**

```swift
try await store.enqueue(rows, applying: effects)  // one transaction, both halves
drainer.wake()
```

Inside that one call, per row: the local change, then the `pendingOperation` insert. The
call is `enqueue` rather than a `store.write { … }` block because `MailStore.write` is
internal ([ADR-0034](../decisions/0034-the-store-returns-its-own-sequence.md)), so the
transaction is opened by a method on `MailStore` —
`Queries/MailStore+Operations.swift`, added by
[ADR-0045](../decisions/0045-the-store-grows-the-queue-dao-and-the-readers.md). The shape of
the guarantee is unchanged.

A multi-message action is one transaction and several rows — archiving ten messages is ten
requests, because the server has no batch route, but the ten local changes land together or
not at all.

Both halves commit or neither does. There is no window in which the screen says archived
and nothing remembers to tell the server, and none in which an operation is queued for a
change the user cannot see.

Online or offline changes nothing about that code path. Offline is not a mode; it is the
drainer having nowhere to send things yet.

## Operations

| Kind | Local effect | Request |
| --- | --- | --- |
| `setFlags` | flag columns on `message` | `PUT /api/messages/{id}/flags` `{"flags":{"seen":true}}` |
| `move` | `message.mailboxId` | `POST /api/messages/{id}/move` `{"destFolderId":N}` |
| `delete` | move to trash, or delete the row when already in trash | `DELETE /api/messages/{id}` |
| `junk` | `isJunk`, then move to `junkMailboxId` | flags, then move — two operations, in order |
| `moveThread` | every message of the thread | `POST /api/thread/{id}` `{"destMailboxId":N}` |
| `deleteThread` | every message of the thread | `DELETE /api/thread/{id}` |
| `markThread` | flags across the thread | one `setFlags` per message |
| `trustSender` | `messageBody.isSenderTrusted` on every stored body whose `message.fromEmail` matches, case-insensitively | `PUT /api/trustedsenders/{email}?type=individual` when trusted, `DELETE` on the same path when not |

`trustSender` is the one kind that names no message: the row has `messageId` null and the
payload carries `senderEmail` and `trusted`, plus each body's previous value so **Discard**
can put it back. A body fetched while the row waits is masked by
`MailStore.upsert(body:for:)` with the queued intent, the same "local wins for the fields the
operation sets" rule the flags follow. A 404 drops the row with no local effect.

Note the parameter names: `destFolderId` for a message, `destMailboxId` for a thread. That
inconsistency is upstream's, it is real, and it has already cost someone an afternoon —
see [../reference/api-payloads.md](../reference/api-payloads.md).

Archive is not an operation kind. It is `move` to the account's archive mailbox, resolved at
queue time from the account that owns the message, never from the selected account.

**`account.archiveMailboxId` is not that id.** It and `trashMailboxId`, `junkMailboxId` and
their siblings hold the *server's* numbers, copied straight out of the accounts payload, and
unlike every other server-numbered value in the mirror they are not spelled `remoteId`
(ADR-0033). Writing one into `message.mailboxId` files the message under whichever local
mailbox happens to share that number. `MutationQueue.localMailboxId(for:accountId:)` does the
lookup, and it answers nil for an account with no archive folder configured — which a live
server commonly has not.

## v2 operations (WS-22)

Every offline-capable v2 mutation is a queue kind and goes through the same
`MutationQueue.perform(_:accountId:)` front door (login-scoped callers may use
`perform(_:loginId:)`). The settings the server must *validate* are not here: they are
`SettingsCommands` ([below](#settings-commands-adr-0068)).

| Kind | Local effect (optimistic) | Request |
| --- | --- | --- |
| `setTag` / `unsetTag` | `messageTag` row for the label | `PUT` / `DELETE /api/messages/{id}/tags/{imapLabel}`, one row per message |
| `createTag` / `updateTag` / `deleteTag` | `tag` row upserted / deleted | `POST /api/tags`, `PUT /api/tags/{id}`, `DELETE /api/tags/{accountId}/delete/{id}` |
| `snooze` / `unsnooze` | moved to the snooze mailbox + `snooze.until` / snooze row cleared | `POST /api/messages/{id}/snooze` `{unixTimestamp, destMailboxId}` / `…/unsnooze` |
| `snoozeThread` / `unsnoozeThread` | the same, every member of the thread | `POST /api/thread/{id}/snooze` / `…/unsnooze` |
| `createMailbox` | `mailbox` row under a placeholder id | `POST /api/mailboxes` `{accountId, name}` |
| `renameMailbox` / `moveMailbox` | `mailbox.name` / `displayName` | `PATCH /api/mailboxes/{id}` `{name}` — a move is a rename to the new full path |
| `deleteMailbox` | row and its messages removed | `DELETE /api/mailboxes/{id}` |
| `setMailboxSubscribed` / `setMailboxSyncInBackground` | the column | `PATCH /api/mailboxes/{id}` `{subscribed}` / `{syncInBackground}` |
| `clearMailbox` | every message of the mailbox removed | `POST /api/mailboxes/{id}/clear` |
| `markMailboxRead` | `isSeen` on every unread message of the mailbox | `POST /api/mailboxes/{id}/read` |
| `setPreference` | `preference` row | `PUT /api/preferences/{key}` `{key, value}` |
| `patchAccount` / `setSignature` | account columns | `PATCH /api/accounts/{id}` / `PUT /api/accounts/{id}/signature` |
| `createAlias` / `updateAlias` / `deleteAlias` / `setAliasSignature` | `alias` row | `POST` / `PUT` / `DELETE /api/accounts/{id}/aliases[/{aliasId}]`, `PUT …/signature` |
| `createTextBlock` / `updateTextBlock` / `deleteTextBlock` | `textBlock` row | `POST /api/textBlocks`, `PUT` / `DELETE /api/textBlocks/{id}` |
| `shareTextBlock` / `unshareTextBlock` | `textBlockShare` row | `POST /api/textBlockshares`, `DELETE /api/textBlockshares/{id}?shareWith=` |
| `createQuickAction` / `updateQuickAction` / `deleteQuickAction` | `quickAction` row | `POST /api/quick-actions`, `PUT` / `DELETE /api/quick-actions/{id}` |
| `upsertActionStep` / `deleteActionStep` | `quickActionStep` row | `POST /api/action-step` or `PUT /api/action-step/{id}`; `DELETE /api/action-step/{id}` |
| `addInternalAddress` / `removeInternalAddress` | `internalAddress` row | `PUT` / `DELETE /api/internalAddress/{address}?type=` |
| `trustDomain` | `trustedSender` row, `type=domain` | `PUT` / `DELETE /api/trustedsenders/{domain}?type=domain` |
| `sendMDN` | `isMdnSent` | `POST /api/messages/{id}/mdn` |
| `unsubscribe` / `saveToFiles` | none — the effect is on the server or in Files | `POST /api/list/unsubscribe/{id}` / `POST /api/messages/{id}/file` or `…/attachment/{attachmentId}` `{targetPath}` |
| `contactPut` / `contactDelete` / `addressBookCreate` / `addressBookUpdate` / `addressBookDelete` / `addressBookShare` / `addressBookUnshare` | applied by the contacts sync's `DAVWriteHandling` | CardDAV through `DAVClient`: `PUT` with `If-Match`, `DELETE`, extended `MKCOL`, `PROPPATCH`, `oc:share` |
| `contactMove` | `RowEffect.moveContact` in the queue's transaction | `MOVE` with `If-Match` and `Overwrite: F`: [below](#contact-writes-ws-65) |
| `contactSocialSetting` | the `preference` `contacts.enableSocialSync` | `PUT /index.php/apps/contacts/api/v1/social/config/user/enableSocialSync` |
| the `calendar…` kinds | `CalendarEffect`s in the queue's transaction | [below](#calendar-writes-ws-50) |

**Every kind carries a `before` snapshot**, exactly as the v1 kinds do: the rows it changed,
as they were (`OperationSnapshot.rows`), or for DAV kinds the previous vCard/iCalendar text,
etag and collection properties (`DAVWriteSnapshot`). Discard writes `before` back; a create's
`before` says the row did not exist, so its discard deletes the optimistic row.

**Rows are named by the server's id, not the local id.** The v2 settings tables are
refreshed by replacement, which reassigns local ids, so a queued row that named one would be
pointing at nothing after the next sync. A row created offline has no server id yet, so the
queue gives it a **negative placeholder** `remoteId`; when the create drains, the server's id
is written over the placeholder in the mirror and recorded in `meta` under
`queue.placeholder.<family>.<placeholder>`, and every later row that names the placeholder
resolves it at send time. While that create is still queued — it failed, or is waiting out a
backoff — the rows that depend on it wait too, without counting an attempt. A row is dropped
only when no create for its placeholder is left (it was discarded or refused).
[ADR-0081](../decisions/0081-queued-rows-are-keyed-by-server-id.md),
[ADR-0130](../decisions/0130-queued-settings-are-column-changes-and-a-refused-signature-is-reported.md).
For an alias, the drained create also rewrites the queued rows that name the placeholder, and a
save under a placeholder that has already been resolved goes to the real alias.

**Account and alias changes are columns, not records.** `patchAccount`, `setSignature`,
`updateAlias` and `setAliasSignature` write, confirm and revert exactly the columns they set
(`SettingsChange` in `NCMailStore`). `before` still holds the whole record, but only those
columns are read from it. When an older change settles while a newer row sets the same column,
the column keeps the newer value and the settled one becomes what the newer row reverts to.

**Who owns a row.** Exactly one of `pendingOperation.accountId` and `loginId` is set, and the
table checks it ([ADR-0149](../decisions/0149-calendar-and-contact-writes-belong-to-the-login.md)).
Contact and calendar writes belong to the login, so removing a mail account leaves them alone.
Everything else belongs to a mail account; preferences, text blocks, internal addresses and
trusted domains go under the login's first one (lowest `account.id` for the login's
`ServerIdentity`), with the `loginId` in the payload.

**Who sends it.** Each mail account's drainer sends its own rows. Each login has a drainer as well,
which runs by itself and does not try while offline
([ADR-0195](../decisions/0195-a-logins-drainer-runs-by-itself.md)).

**Collapsing** extends naturally. Each v2 row has a subject — the message and label for a
tag, the mailbox, the preference key, the entity's server id for a settings row, the href
for a DAV object. Consecutive setters of the same kind on the same subject merge, later
intent wins and the earliest `before` is kept (`patchAccount` merges field by field,
`contactPut` unions `editedProperties`); a delete absorbs everything queued before it for
its subject. `updateAlias` and `setAliasSignature` rows also merge with the last one of their
own kind when the other is queued in between: the two routes leave each other's fields alone,
and a retry of an older signature must not land after a newer one. Creates, shares, steps and one-shot actions (`sendMDN`, `unsubscribe`,
`saveToFiles`, `clearMailbox`, `markMailboxRead`) never merge.

**On success** a create writes the server's answer over its placeholder, in the same
transaction that deletes the queue row (`MailStore.finish(ids:applying:)`): the
`replace…RemoteId` row effect plus the `meta` entry. `createMailbox` also upserts the
mailbox exactly as the server answered it, so the server's own naming wins. An account or
alias change writes the sent columns again. Everything else is already right locally.

**Contact kinds** are executed by whoever conforms to `DAVWriteHandling` — the contacts sync
(WS-24) — injected through `MutationQueueConfiguration.dav`. The queue calls `apply` right
after the row is queued, the drainer calls `send` in queue order, and Discard calls
`revert`. `DAVWriteSender` is the plain `DAVClient` implementation of `send`. Status mapping:
404/410 drops the row quietly; what a retry cannot fix keeps the row — attempts set to the visibility
threshold so it appears in the popover, the reason in `lastError`, and no automatic retry until
**Retry now** ([ADR-0273](../decisions/0273-a-contact-change-the-server-refuses-waits-with-a-reason.md)).

`MutationQueue.pendingDAVWrites(loginId:)` is what both DAV syncs read so a `sync-collection` does
not overwrite a path with a queued write. `DAVWrite.hrefs` is every path the write covers.

**Atomicity.** The message-shaped effects (flags, moves, removals) and the row effects
(`LocalEffect.rows`, NCMailStore's `RowEffect`) are applied by
`MailStore.enqueue(_:applying:)` in the same transaction as the row insert, as ADR-0005
requires — rows first, then the message part. A contact kind's `apply` is the handler's own write and is
the one second transaction: the row is queued first, so a crash between the two loses the
optimistic view of the edit and never the edit.

**What Discard cannot restore.** `clearMailbox` erases, like a delete in trash. A deleted
mailbox, tag or text block comes back as a row, but the messages, message tags and shares
the delete cascaded away come back only with the next sync.

Measured: 48 queued v2 rows across all 47 kinds drain in 41 requests plus 7 DAV handler
calls after a relaunch (`QueueV2Tests.everyV2KindSurvivesQuitAndDrainsOnReconnect`). Against
the live test server, 4 offline-queued rows (create + edit of a text block and a tag, both
by placeholder) drained in 0.82 s and their 2 deletes in 0.42 s
(`QueueV2LiveTests.queuedCreatesAndDeletesDrainLive`).

## Contact writes (WS-65)

Saving and deleting a card are `perform(.contactPut(…))` and `perform(.contactDelete(…))`.
`queue.contacts`, a `ContactWriter`, does the rest: `move(_:to:)`, `clone(_:into:)`, `share`, `setAccess`,
`unshare`, `leave` and `setUpdatesPicturesFromSocialNetworks`.

**Folding.** A card has at most one waiting edit, one favourite and one move, whatever order they were made
in, and a deletion takes the place of all ([ADR-0272](../decisions/0272-what-a-card-says-and-where-it-is-are-folded-apart.md)).
A row waits for every earlier one about the same card, and for the creation of the book it goes into. The
deletion of a book waits until the cards that are leaving it are out.

**A move** is one `MOVE`. After a 412 the card is looked for: still there means a newer ETag, and the move is
tried once more; at the new address means an earlier attempt arrived; nowhere means it is gone, and so is the
local row unless it was edited since.

**To another login** two rows are queued together, a `contactPut` there and a `contactDelete` here, tied by a
`transfer`. The delete is held until the drainer of the other login has marked it, in the transaction that
finishes the put. If that login is removed first, the contact is back where it was.

**A merge** is three rows: the `contactPut` of the result, a `contactFavorite` when only the other card was
one, and the `contactDelete` of the other with `mergedInto`, the kept contact's row. The deletion waits until
the result is saved, and comes back with it on **Discard**
([ADR-0276](../decisions/0276-a-merged-contact-is-deleted-after-the-result-is-saved.md)).

**Problems** come from `ContactProblem.all(in:)` over `store.observePendingOperations(loginId:)`.

## Calendar writes (WS-50)

`queue.calendar` is the way in, a `CalendarWriter`: `create`, `save(_:to:)` for what
`ICalendar.changing` and `deleting` return, `delete`, `move`, `answer`, and the calendars
themselves. `CalendarWriteSender` sends them.

| Kind | Request |
| --- | --- |
| `calendarCreate` | `PUT`, `If-None-Match: *` |
| `calendarUpdate` | `PUT`, `If-Match` |
| `calendarDelete` | `DELETE`, `If-Match`; a 412 deletes the newer version |
| `calendarMove` | `MOVE`, `Overwrite: F`, then a `PUT` if it was edited too |
| `calendarSplit` ("this and future") | `PUT` the new series, then `PUT` the shortened one |
| `calendarAnswer`, stored as `calendarPut` | `PUT` with `Schedule-Reply: F` on every attempt when the user turned off the reply (ADR-0123); a 409 naming the server's copy answers there ([ADR-0199](../decisions/0199-an-answer-goes-onto-the-event-the-calendar-has.md)) |
| `calendarCollectionCreate`, `calendarSubscribe` | extended `MKCOL`, then `PROPPATCH` for what it cannot carry |
| `calendarCollectionUpdate` | one `PROPPATCH` |
| `calendarCollectionDelete` | `DELETE`: deletes one's own calendar, leaves a shared one |

**After a write** the row has the server's ETag. When the server changed the object, which
scheduling does, it sends none, and the object is read back.

**Folding** and what an interruption leaves behind:
[ADR-0196](../decisions/0196-one-shape-for-every-change-of-a-calendar-object.md).

**A 412** merges by property and by person, and stops when both sides changed the time
([ADR-0144](../decisions/0144-a-calendar-conflict-merges-details-and-stops-on-time.md)). What stops
is parked with a reason. `CalendarConflict.all(in:)` over `store.observePendingOperations(loginId:)`
lists it with both versions, and `queue.calendar.resolve(_:loginId:keeping:)` ends it
([ADR-0198](../decisions/0198-a-refused-calendar-write-waits-for-the-user.md)).

Measured against the dev server (`CalendarWritesLiveTests`), idle and with other work on it: a
create with three edits folded in 0.5 to 1.0 s, an update 0.5 to 2.3 s, a merged 412 1.5 to 3.8 s,
"this and future" 0.9 to 2.3 s, a move with two edits 1.0 to 1.9 s, an answer onto scheduling's copy
2.1 to 3.7 s. A `MOVE` keeps the ETag and tells no attendee.

## Settings commands (ADR-0068)

`actor SettingsCommands` runs the settings the server must validate, online only:
`updateMailServer`, `testConnection`, `configureSieve`, `saveSieveScript`, `saveFilters`,
`saveOutOfOffice`, `followSystemOutOfOffice`, `importSMIME(pem:privateKey:)`, `deleteSMIME`,
`setAliasCertificate`, `delegate`, `revokeDelegation`, `createAccount`, `deleteAccount`,
`repairMailbox`, `startOAuth`.

`run(_:) async -> CommandOutcome` performs the request; on success it re-reads and writes
the server's resulting state into the store (the account row, `sieveState`,
`smimeCertificate`, `delegation`, `alias`, the mailbox list after a repair, and
`serverResult` rows in ADR-0067's `ServerResultPayload` shape for the connection test's
verdict — `SettingsCommands.connectionTestKind`, `.ready({"ok": Bool})` — and the minted
OAuth state — `oauthStateKind`, `.ready({"state": …})`) and answers `.success`. On failure it
answers `.failure(MailError)`, and `CommandOutcome.serverMessage` is the server's own text —
a 422 from `saveSieveScript` comes back with the Sieve parser's
`Expected token "command" but found "this" at line 0, column 0.` (fixture
`error-sieve-script-422.json`, recorded live; `SettingsCommandsLiveTests` reproduces it
against the server: enabling ManageSieve took 7.5 s, the rejected save 1.9 s). Nothing is
queued and nothing is retried: the user is looking at the form. Passwords and private keys
pass through to the request and are never stored or logged.

A connection test is a command whose *verdict* is data, so the verdict is a row and the
outcome only says the test ran. A 429 on `repairMailbox` is `.failure(.rateLimited)`; the
view offers retry.

## The payload is intent, not a diff

`payloadJSON` stores the **absolute desired state** of the fields the action touches:
`{"seen": true}`, not `{"toggle": "seen"}`. Three reasons:

- Replaying it twice is harmless, so a retry after an ambiguous timeout is safe.
- Two operations on the same message and field collapse to the later one.
- The conflict rule ("local wins for the fields the operation sets") has something
  concrete to name.

Two more keys share the column, and both are implementation rather than intent.
`remoteId` is the server's id for the message the request names, copied in at queue time
because the local row may be gone by the time the drain runs — a `delete` of a message
already in trash erases it on the spot. `before` is the pre-action state of exactly the
fields the operation sets, which is what makes **Discard** able to revert: nothing else in
the row remembers it, since `baseSyncedAt` records when the server last spoke and not what
the flag used to be.

## Draining

`OperationDrainer` is an actor per mail account and per login. One operation in flight at a time per queue,
in `id` order — mail actions are causally ordered (star then move then delete) and
parallelising them buys milliseconds while risking a wrong final state.

```
wake ─▶ any rows where state='pending' and (nextAttemptAt is null or nextAttemptAt <= now)?
        │
        ├─ no  ─▶ sleep until woken by an action, a reconnect, or nextAttemptAt
        │
        └─ yes ─▶ collapse ─▶ mark inFlight ─▶ request
                                                │
             2xx ────────────▶ delete row; apply the response envelope if it returned one
             404 / 410 ──────▶ delete row; delete the local message (it is gone)
             403 ────────────▶ delete row; re-read the accounts once, after the pass
             409 / 412 ──────▶ delete row; force a sync of that mailbox; let the server win
                               (a calendar row is parked in all four cases above, ADR-0198)
             429 / 503 ──────▶ honour Retry-After, requeue, do not count as a failure
             5xx / offline ──▶ attempts++, nextAttemptAt = now + backoff, state=pending

for setSignature / setAliasSignature, before any of the above:
             400 / 403 / 404 / 409 / 410 / 412 / 413 / 422, or 500 for the fifth time
                      ──────▶ delete row; revert the signature; record the failure;
                              re-read the accounts once, after the pass
```

The re-read is `MutationQueueConfiguration.refreshAccount`, which the app wires to
`ServerStateMirror.refreshAccounts()`: one `GET /api/accounts` for the login.

Backoff: 2, 8, 30, 120, 600 seconds, then every 10 minutes. After 5 attempts the operation
also becomes **visible** (below); it keeps retrying regardless, because the usual cause is
a laptop that has been shut since Friday.

**Collapsing** runs once at the start of each pass, over the account's whole queue:

- consecutive `setFlags` on the same message merge (later keys win);
- a `move` followed by a `move` of the same message keeps the last destination;
- anything followed by `delete` on the same message collapses to the `delete`;
- operations for different messages never collapse, and order across messages is preserved;
- a thread operation never collapses into a message operation for one of its members;
- `trustSender` rows for the same address (compared lowercased) collapse to the latest, so
  trust then untrust is one `DELETE`.

This document originally asked for the collapse before *each* request. Re-reading and
re-collapsing the whole queue per request made a thousand queued operations take **52.4 s**
against a transport that answers instantly; collapsing once per pass takes **0.45-0.8 s** for
the same thousand, and queueing them in one transaction costs **0.27-0.41 s** (five runs,
`OperationDrainScaleTests`). The only thing the change gives up is folding an operation
queued *during* the pass into one already being sent — and that operation wakes the drainer,
so it goes out in the pass that follows.

Those are the queue's own costs, and they are not what a real drain of a thousand operations
takes. The server has no batch route and the drain is deliberately serial, so it is a
thousand sequential round trips; the local work is under a millisecond each and everything
else is the network. **That number has not been measured against a live server** — the test
instance was down for the whole of WS-06 — so it stays unstated here rather than guessed.
What the measurement does establish is that the queue itself is not the cost, and that the
drain runs entirely behind the UI: the list was already correct when the user acted.

An operation that fails five times also becomes **visible** as one failure, not five: the fold
is what the footer counts and what **Discard** reverts, so star-unstar-star is one failure and
one revert rather than three.

## Conflicts

The full table is in [sync-engine.md](sync-engine.md#conflict-rules-in-one-place). The
rule the drainer is responsible for:

> While an operation is pending for a message, a sync may not overwrite the fields that
> operation sets.

Implemented as a read of `pendingOperation`, not as a lock or a flag on the message row: one
query, one truth, no state to leave behind when the app is killed at the wrong moment. The
read wants to be inside the sync write transaction and is not yet — `SyncScheduler` reads it
either side of the write and repairs, because the write it wants to read inside of is
`upsert(envelopes:)` and there is still no masking variant of that;
[ADR-0037](../decisions/0037-the-queue-is-read-twice-around-the-sync-write.md) has the
argument and names the method. `OperationDrainer.pendingIntents()` is what it reads: the collapsed final state per
message, so star-unstar-star masks with `flagged: true` rather than with three intents.

Account settings and aliases follow the same rule, and there the read is inside the write:
`MailStore.upsert(accounts:readAt:)` and `replaceAliases(_:accountId:readAt:)` replay the
queued rows on the server's listing in their own transaction. An alias whose create is queued
stays, and one whose delete is queued stays deleted. `readAt` is a `settingsReadMark()` taken
before the request; it covers the listing that was requested before a change settled and arrives
after
([ADR-0130](../decisions/0130-queued-settings-are-column-changes-and-a-refused-signature-is-reported.md)).

The drain runs **before** sync for exactly this reason
([sync-engine.md](sync-engine.md#ordering-and-mutual-exclusion)). If the queue is empty
when sync starts, there is no conflict to resolve at all, which is the common case.

## Surfacing failure

Silence is the failure mode to avoid. The user archived something; they are entitled to
know if it did not happen.

- **Under 5 attempts:** nothing visible. Retrying is normal.
- **5 or more:** a single indicator in the sidebar footer — "2 actions waiting" — with a
  **Retry** button. It is a count and nothing else: no list of what failed, and no **Discard**
  except the one sign-out offers ([below](#sign-out-and-pending-work)).
  `PendingSummary.failures` and `OperationDrainer.discard(operationId:)` exist for a popover
  that would offer both; nothing in the app uses them yet.
- **A signature the server refuses:** the mirror goes back to the previous signature, and
  `MailStore.observeSignatureSave(accountId:aliasRemoteId:)` reports `failed` with a short
  reason until the next save of that signature. It reports `pending` (and whether it is
  retrying) and `saved` as well. The state is a `meta` row,
  `queue.signatureSave.<account>.<alias or "account">`, written in the transaction that removes
  the queue row, so it survives a relaunch.
- **Any other permanent rejection** (403, 404, 409): dropped without a message. The next sync
  or account refresh shows what the server holds.
- **Never** a modal, never a per-message error badge, never a toast per failure. A flaky
  connection during a triage pass must not produce forty alerts.

The count is that query:

```sql
SELECT count(*) FROM pendingOperation WHERE state != 'inFlight' AND attempts >= 5;
```

`OperationDrainer.pendingCount` publishes it as an `AsyncStream<PendingSummary>` rather than
as a store observation, and republishes after every change: `MailStore.pendingOperations`
is a read, and the drainer already holds the collapsed list, so re-reading the queue after
every operation would buy nothing. `AppStatus.pendingFailures` is `PendingSummary.failing`. Subscribing yields the
current summary immediately, so a view drawn late is not blank until something changes.

**What is being sent cannot be taken back.** The drainer claims a row before its request
(`markInFlight`). Everybody else who takes rows away or replaces them, such as the Undo of a deleted
calendar or a decision about a conflict, goes through `finish(ids:applying:unclaimed:)`. It checks the claim
in the transaction that puts the mirror back, and changes nothing when it is too late. The drainer itself
knows what it is sending, and does not send what it is discarding.

**Discard has one exception.** A `delete` of a message that was already in trash erased the
row, and there is nothing left to restore. Discarding it drops the operation and the next
sync brings the message back, because the server was never told.

## Sign-out and pending work

Signing out with a non-empty queue asks: **Send now**, **Discard**, or **Cancel**. Data
loss without a question is not acceptable, and neither is an app that cannot be signed out
because a server is down.

WS-12 asks `OperationDrainer.summary().queued` whether to ask at all, and answers with
`drainToEnd()` or `discardAll()`. Both return when nothing is being sent any more. What is still
unsent then is asked about again: offline, that includes taking back a calendar edit that may have
arrived. Discard with nothing else left drops it. `discardAll` reverts newest first, so a message moved twice ends
up where it started rather than where the first move left it.

## Testing it

WS-06 owns these; WS-14 provides the fake transport. Every one of them is a unit test, no
server required:

- action while offline → row present, list updated, queue depth 1;
- quit and relaunch with a queued operation → still queued, still applied locally;
- reconnect → drains in order, queue empties, local state unchanged;
- 404 on drain → local message removed, no error shown;
- 500 five times → visible, still retrying, `Retry now` works;
- star then unstar then star, offline → one operation reaching the server, final state
  correct;
- sync arriving mid-queue with contradictory flags → local intent survives for the queued
  field, server wins for the rest;
- discard → local revert matches the pre-action state exactly.
