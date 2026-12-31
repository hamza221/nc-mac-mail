<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# The local mirror

*What is stored, how it gets there, how it survives a quit, and who is allowed to delete
it. The schema is [../reference/schema.sql](../reference/schema.sql); this is the
behaviour around it.*

Decision record: [ADR-0003](../decisions/0003-local-first-full-mirror.md). Read that first
if you are wondering why a client does this at all when the server already caches IMAP.

## What "mirror" means here

Every message in every **subscribed** mailbox of every account, envelope and body, stored
locally, kept indefinitely, and preferred over the server for every read.

It is not a cache in the usual sense: nothing expires, nothing is evicted under pressure,
and a cache miss is a bug in the backfill rather than a normal event. The only things that
remove data are the user, a sign-out, and a message that no longer exists on the server.

What is **not** stored: attachment payloads (fetched on demand; inline images are kept
once fetched so a message read offline still shows its own pictures), raw MIME
([ADR-0009](../decisions/0009-sanitised-html-not-raw-mime.md)), and anything from
unsubscribed mailboxes beyond what the user opened
([ADR-0007](../decisions/0007-subscribed-mailboxes-only.md)).

## Where it lives

```
~/Library/Containers/com.nextcloud.mail.macos/Data/Library/Application Support/
    NextcloudMail/
        mirror.sqlite          the database
        mirror.sqlite-wal
        mirror.sqlite-shm
```

One database for all accounts. Cross-account search and a future unified inbox are
single-statement features that way, and the alternative — a file per account — buys
isolation we have no use for. Per-account deletion is `MailStore.deleteAccount(id:)` then
`MailStore.vacuum()`, and it is complete on disk, not only to every query:

- `DELETE FROM account WHERE id = ?` cascades to everything with an `accountId` and, through
  the trigger, to the search rows; signing out removes the login too (`deleteLogin`), which
  takes its contacts, its calendars and their search rows. In the same transaction the `avatar`
  rows that no remaining message's sender and no remaining contact names go too: `avatar` is
  shared across accounts (ADR-0033) and no cascade reaches it. An avatar answer still in
  flight for the deleted account is not written, because the writer checks the account
  still exists.
- `vacuum()` runs FTS5 `rebuild` on all three search indexes, then `VACUUM`, then a
  `TRUNCATE` checkpoint. A delete from an FTS5 table only hides the old postings behind a
  marker; the rebuild rewrites the index from what is still there, `VACUUM` drops the freed
  pages, and the checkpoint empties the write-ahead log, so none of them keeps what was
  removed ([ADR-0105](../decisions/0105-removed-mail-leaves-the-search-index.md)).

At-rest protection is the sandbox container plus FileVault, and the threat model is
written down honestly in [security.md](security.md) and
[ADR-0006](../decisions/0006-data-at-rest.md).

## The two-stage backfill

Stage 1 makes the app usable. Stage 2 makes it complete. They run per account, and
accounts run in parallel with each other. Stage 2 starts as soon as the inbox is enumerated
and runs beside the rest of stage 1, so recent mail is readable offline without waiting for
every folder ([ADR-0220](../decisions/0220-the-first-mirror-asks-for-everything-once.md)).

Measured on the live account from an empty database, reading the database the way a view's
`ValueObservation` does: the sidebar has its mailboxes **0.86 s** after sign-in, and the
inbox has more than fifty rows at **3.9 s**, at which point five mailboxes are still being
enumerated and not one body has been downloaded. That gap is the whole design.

### Stage 0 — priming (per mailbox, cheap, mandatory)

The server keeps its own IMAP cache and refuses to enumerate a mailbox it has not cached:
`GET /api/messages` on an uncached mailbox throws `MailboxNotCachedException`, which the
error middleware turns into **400** with a `{"status":"error"}` body, and
`POST /api/mailboxes/{id}/sync` without `init` returns **428 Precondition Required**
(`lib/Controller/MailboxesController.php:186`).

So every mailbox starts with:

```http
POST /api/mailboxes/{databaseId}/sync
{"ids": [0], "init": true}
```

- **200** — primed. `lastPrimedAt` is set and the response is not read. The `0` is an id no
  message has: with an empty `ids`, every released server answers from `findAllIds`, the
  whole mailbox unpaginated, and stage 1 would then download all of it again
  ([ADR-0220](../decisions/0220-the-first-mirror-asks-for-everything-once.md)).
- **202 Accepted** with a `fail` envelope — `IncompleteSyncException`: the server is still
  working. Retry with backoff; do not treat as an error.
- **5xx / timeout** — a large mailbox on a slow IMAP server can take a while. Retry with
  backoff, mark `lastSyncError`, and move to the next mailbox. One slow mailbox must never
  block the account.

### Stage 1 — envelopes

Per mailbox, oldest-ward, page by page:

```http
GET /api/messages?mailboxId={id}&view=singleton&limit=100&cursor={oldest dateInt so far}
```

- `view=singleton` is mandatory. The threaded view returns only the newest message of each
  thread, so enumerating with it silently skips every reply — see
  [ADR-0014](../decisions/0014-singleton-enumeration.md) and the trap list in
  [../reference/api-payloads.md](../reference/api-payloads.md).
- `limit` is clamped server-side to 1…100 (`lib/Controller/MessagesController.php:index`).
  Use 100.
- `cursor` is the `dateInt` of the last (oldest) envelope received. Pass it to get the
  next page. It is **exclusive**, verified by WS-04 against the live server: a full walk of
  the 95-message inbox at `limit=10` returned 10 pages and 95 distinct ids with no
  duplicate at any boundary.
- Write the page, then the new `mailbox.envelopeCursor`, **in that order**. Two
  transactions, not one: `MailStore.upsert(envelopes:)` owns the page write including the
  address rewrite and the FTS row, and its internals are not reachable from `NCMailSync`.
  The ordering is what matters — a crash in between re-fetches one page whose upserts land
  identically, while the reverse order advances past messages that were never written and
  nothing downstream would ever look for them
  ([ADR-0030](../decisions/0030-stage-one-owns-its-cursor.md)).
- A page shorter than `limit` ends the mailbox: set `envelopesComplete = 1`.
- A server that forgets the mailbox half way through (428 or the 400 above) is primed again
  and the walk starts over, because it numbers the messages afresh.

**Duplicate `dateInt` values at a page boundary lose a message**, and this document used
to claim the opposite. The cursor is strictly exclusive, measured on the live server: with
`cursor=1789590490` the message whose `dateInt` is exactly 1789590490 does not come back.
So if two messages share a `dateInt` and the page ends between them, the second is never
enumerated — the live inbox has such a pair, ids 44 and 45 at 1778515439, and the algorithm
as written dropped id 45.

The fix is one character: send **`oldest dateInt + 1`**, not `oldest dateInt`. The next page
then starts with the boundary message again, whose upsert finds the existing row through
`idxMessageAccountRemote` and changes nothing, and costs at most one duplicated row per
page. Verified against the same pair:
`cursor=1778515440` returns both 44 and 45. WS-04 does this;
[ADR-0030](../decisions/0030-stage-one-owns-its-cursor.md) records it, and
`mailbox.envelopeCursor` therefore holds the exclusive upper bound for the *next* page
rather than the oldest `dateInt` seen.

The deep reconcile in [sync-engine.md](sync-engine.md) is still what guarantees
completeness, and WS-05 uses the same `+ 1` when it enumerates —
`SyncScheduler.nextCursor(after:sortOrder:)`, called by both the tail scan and the
reconcile.

**That `+ 1` has two directions, and stage 1 asks which one applies.** The sort order that
decides which way `cursor` points is a server-side *preference*, not a parameter: with
`sort-order` set to `oldest`, page one of `GET /messages` is the oldest hundred and
`cursor` becomes an exclusive lower bound, measured by WS-05 on the live server and written
up in [ADR-0036](../decisions/0036-sort-order-decides-the-cursor.md). So `enumerate(_:)`
reads `GET /preferences/sort-order` once per coordinator, in `bootstrap`, and takes its
cursor from `SyncScheduler.nextCursor(after:sortOrder:)`: `min(dateInt) + 1` under `newest`,
`max(dateInt) - 1` under `oldest`. Computing it inline as `min + 1` — which is what this
stage did until the cursor fix landed — made an oldest-first account advance one row per
page, 50,000 requests where 500 would do, with the "cursor did not advance" guard never
firing because the cursor does advance.

Cost for a 50,000-message mailbox: 500 requests, each a database read on the server, a few
minutes. This is the fast stage.

### Stage 2 — bodies

Every message with `bodyState = 'missing'` is a work item. The scheduler picks them
**newest first, across all mailboxes of the account**, because recency is what people open.

Per message, one request:

```http
GET /api/messages/{id}/body                  → envelope + attachments + smime + dkim + body
```

`body` is the sanitised HTML fragment, the same string `/html?plain=true` answers with, or
the plain text when `hasHtmlBody` is false. We supply our own document shell — see
[rendering.md](rendering.md).

Then, in one transaction: `messageBody`, the `attachment` rows, the `messageSearch` row,
`message.bodyState = 'present'`, and the byte count for the storage panel. The bodies of
about a second share that transaction (at most 16), because each one makes the app's live
queries run again. A kill loses those at most, and they are fetched again. Pausing stores
them first, and a message the user opens is stored at once.

**This stage is expensive on the server.** `GET /body` opens an IMAP connection, fetches
the message, parses and sanitises it (`MessagesController::getBody`). It is not a database
read. Four rules follow, and they are not optional:

1. **Bounded concurrency.** Three in-flight body fetches per account and four in total,
   configurable downward. Never per-mailbox concurrency on top of that.
2. **Yield to the user.** Opening a message inserts it at the head of the queue and pauses
   one worker; interactive latency beats throughput every time.
3. **Back off on pressure.** 429 or 503 → exponential backoff honouring `Retry-After`,
   and one fetch at a time for the next ten minutes. After that the account gets two, not
   three, until the app is relaunched: three is for servers that have never complained.
4. **Stop when the machine is not ours to use.** Low Power Mode, or an `NWPath` that is
   `isExpensive` or `isConstrained`, pauses stage 2 (never stage 1, which is cheap and
   makes the app usable). Say so in the progress UI rather than looking stalled.

A body that fails three times gets `bodyState = 'failed'` and is retried on the next deep
reconcile, not in a tight loop. A message whose body cannot be fetched at all (a server
that lost the IMAP message between the envelope and the body) is caught by reconcile and
its envelope removed.

### Progress

Progress is computed, not counted into a variable:

```sql
SELECT
  (SELECT count(*) FROM message WHERE accountId = ?)                              AS total,
  (SELECT count(*) FROM message WHERE accountId = ? AND bodyState = 'present')    AS done,
  (SELECT count(*) FROM mailbox WHERE accountId = ? AND isMirrored AND NOT envelopesComplete) AS mailboxesLeft;
```

Which means it is correct after a crash, correct after a restore, and needs no bookkeeping
of its own. Stage 1 reports mailboxes remaining, stage 2 reports messages. Never a
percentage of a total the app does not know yet.

## The state machine

Per mailbox, in `mailbox.isMirrored / envelopesComplete / bodiesComplete`, with the
account-level rollup in `account.mirrorState`. Nothing sets `bodiesComplete` today (only
Re-download clears it), so a reader that needs a mailbox's body progress counts
`message.bodyState` instead, as the sidebar's Get info does:

```
        ┌──────────┐  subscribed
        │   idle   │─────────────┐
        └──────────┘             ▼
                           ┌──────────┐  428/202
                           │ priming  │◀────────┐
                           └────┬─────┘         │
                          200   │               │ retry w/ backoff
                                ▼               │
                         ┌─────────────┐        │
                    ┌───▶│  envelopes  │────────┘
       resume after │    └──────┬──────┘
       quit/offline │      short page
                    │           ▼
                    │    ┌─────────────┐
                    └────│   bodies    │  (account-wide queue, newest first)
                         └──────┬──────┘
                          queue empty
                                ▼
                         ┌─────────────┐   new mail     ┌──────────────┐
                         │  complete   │───────────────▶│ incremental  │
                         └─────────────┘                │    sync      │
                                ▲                       └──────┬───────┘
                                └──────────────────────────────┘
```

`paused` and `failed` are orthogonal flags rather than states: a paused mirror resumes
into whatever stage it was in, and a failed mailbox keeps everything it already has.

Every transition is a database write. Nothing about the mirror's progress lives in memory,
which is what makes "quit mid-backfill and relaunch" a non-event.

## Reading through the mirror

Every read goes to the database. The rules the store enforces:

| Read | Source | When it is not there yet |
| --- | --- | --- |
| Mailbox list | `mailbox` | Mirror is priming; sidebar shows the accounts it has |
| Message list | `message`, windowed | Row count grows as stage 1 runs; no spinner, the list just fills |
| Message body | `messageBody` | Enqueue at head, show a lightweight "fetching" state on that one message |
| Thread siblings | `message` grouped by `threadRootId` | Same as the list |
| Attachment payload | Network on demand | Normal download progress; inline images are stored after the first fetch |
| Avatar | `avatar`, keyed by SQLite `lower()` of the address ([ADR-0104](../decisions/0104-one-fold-for-the-avatar-key.md)) | Fetch once, store, including a `missing` marker so a 404 is not re-asked every launch |
| Search | `messageSearch` | Reports how much of the account is indexed; for one incomplete mailbox, server hits are written to `message` outside the enumeration ([ADR-0164](../decisions/0164-search-asks-the-server-while-a-mailbox-is-incomplete.md)) |

The one place the app deliberately blocks on the network is an attachment download the
user explicitly asked for. Everything else is a database read.

## Storage accounting and the user's controls

[ADR-0008](../decisions/0008-no-automatic-eviction.md): there is no automatic eviction.
What there is instead:

- **Settings › Storage** lists each account: local size, message count, mirror state,
  backfill progress.
- **Remove local copies** deletes `messageBody`, `attachment.data` and the account's body
  text from the search index (its postings too, see above), keeps envelopes, runs
  `vacuum()`, and leaves the app fully working — bodies re-fetch when opened, and the
  backfill can be restarted.
- **Re-download** clears the same and resets `bodyState` to `missing`, which restarts
  stage 2. Used when the server's sanitiser changes and old HTML should be refreshed —
  that is what `messageBody.sanitiserGeneration` is for.
- **Pause backfill** is a `meta` key, and it persists.

Sizes come from `sum(byteSize)` plus the file size on disk; do not shell out to `du`.

Every destructive control says, in the confirmation, that it removes **local copies only**
and does not touch the server. That sentence is not decoration. A user who believes
"remove" might delete their mail will never press it, and the control exists to be pressed.

## Sizing, so nobody is surprised

We store sanitised HTML rather than raw MIME, and no attachment payloads, which is what
keeps these numbers as low as they are — attachments are most of a mailbox's bytes.

Two measurements, taken differently, and both worth having.

**One recorded body, exactly.** `PerformanceTests.sizingOfAMirrorOnDisk` (WS-03) writes a
real SQLite file, `VACUUM`s it and counts pages rather than the file, so a leftover
write-ahead log neither flatters nor inflates it. Run it with
`NCMAIL_SIZING=1 swift test --filter sizingOfAMirrorOnDisk`.

**A whole account, averaged.** `MirrorLiveMeasurementTests.mirrorsAWholeAccount` (WS-04)
mirrors a live server to a file and divides. Run it with

```
NCMAIL_LIVE_MIRROR=http://nextcloud.local NCMAIL_LIVE_USER=… NCMAIL_LIVE_PASSWORD=… \
NCMAIL_LIVE_KEEP=1 swift test --filter mirrorsAWholeAccount
```

and ask `sqlite3 … 'SELECT name, sum(pgsize) FROM dbstat GROUP BY name'` where the bytes
went. The account is 155 messages across five subscribed mailboxes — small, and the only
real corpus this repository has. **It is not the 5,000-message account the WS-04 brief asks
for; nobody has run this against one yet.**

| Per message | One marketing email (WS-03) | Averaged over 155 real messages (WS-04) |
| --- | --- | --- |
| Envelope, addresses and every index on them | 593 bytes | **2.3 KB** |
| Body row | 34.8 KB, from 30.1 KB of HTML | **31.5 KB**, from 28.7 KB of HTML |
| Its search index, stored copy included | 7.1 KB, 24% of the body | **6.3 KB**, 22% of the body |
| All in | 43.6 KB | **41.0 KB** |

The envelope row is the surprise, and it is four times what the synthetic measurement said.
`MailStoreFixtures` writes `rawJSON = "{}"`; a real envelope's `rawJSON` is about 1 KB of
its own, so the column ADR-0020 added is most of an envelope's cost. It is still the right
trade at 2.3 KB.

Multiplying the averaged costs, which is arithmetic and not a measurement:

| Mailbox | Envelopes | Bodies | Search index | Total |
| --- | --- | --- | --- | --- |
| 10,000 messages | 23 MB | 315 MB | 63 MB | **401 MB** |
| 50,000 messages | 115 MB | 1.6 GB | 315 MB | **2.0 GB** |
| 250,000 messages | 575 MB | 7.9 GB | 1.6 GB | **10.1 GB** |

Three findings from taking the measurements, all already fixed in the code:

- **Every message's text was on disk twice.** `messageBody.rawJSON` held the `/body`
  response including its `body` field, which is the same text as the `html` column:
  4,447,526 bytes of 4,785,035, and 41% of the whole file. The mapping now drops that one
  key ([ADR-0032](../decisions/0032-body-text-is-not-kept-twice.md)) and the same account
  went from 70.8 KB per message to 41.0 KB. The rows above are after the fix.
- The search index is 22–24% of the body, which is what
  [ADR-0011](../decisions/0011-fts5-standalone-index.md) predicted — but only after the
  indexer learned to drop the contents of `<style>`. The server's sanitiser keeps style
  blocks, a marketing email is mostly CSS, and indexing it made the index 2.2× the body
  instead of a quarter of it.
- `messageBody` costs about 10% more than the text in it. That is SQLite overflow pages,
  which is what a 30 KB text value costs on a 4 KB page, and there is nothing to do about
  it short of compressing bodies.

## Failure modes and what happens

| Failure | Behaviour |
| --- | --- |
| Network disappears mid-backfill | Pause, keep everything, resume on reconnect. No error banner |
| App killed mid-page | The page's transaction either committed or did not; the cursor is consistent either way |
| Database file corrupt | Detected at open; offer to rebuild (delete + full re-mirror), never fail to launch |
| Disk full | Pause the backfill, surface it once in the storage panel with the number needed |
| Server drops a message between stage 1 and stage 2 | `/body` 404s → envelope removed on the next reconcile |
| Server's sanitiser changes | Bump `sanitiserGeneration`; bodies below it re-fetch lazily on open |
| Account removed server-side | Sync gets 403/404 on that account → mark it and ask the user before deleting local data |
| Clock skew between server and client | Nothing depends on the client's clock; cursors are server `dateInt` values |

## What this costs the server, in one place

For an honest conversation with Nextcloud about whether this is acceptable, and for the
first thing to measure:

- Stage 1: `ceil(messages / 100)` cheap database reads per mailbox, once, plus one
  `POST /sync {"ids": [0], "init": true}` per mailbox to prime.
- Stage 2: one IMAP fetch + parse + sanitise per message, once, at a maximum of four
  concurrent per client.
- Steady state: one `POST /sync` per mailbox per interval, an hourly page of envelopes per
  mailbox, plus one `/body` per message
  actually opened that was not already mirrored (which, once backfill completes, is none).

Measured, on a first full mirror of the live account (155 messages, five subscribed
mailboxes, WS-04), when every HTML message still cost a second request, `/html`, and two
bodies were fetched at a time. Without those requests the same mirror is 167:

| | Measured |
| --- | --- |
| Requests, whole backfill | **277** — 2 bootstrap, 5 primes, 5 pages, 155 `/body`, 110 `/html` |
| Requests per message | **1.71** (110 of 155 messages had an HTML part; 45 were plain text and cost one request) |
| Wall clock | **213 s**, at two concurrent body fetches — 1.37 s per message |

The wall clock is the server's, not the client's: the mirror spends it waiting. Two earlier
runs of the identical code over the identical mailbox took 183 s and 1,498 s, and the
eight-fold spread is IMAP fetch latency on a cold cache. It is the strongest argument in
this document for the bulk-body endpoint in
[../feedback/server-findings.md](../feedback/server-findings.md): the request count is
modest and the per-request cost is not, and only the server can fix the second.

The steady state is **cheaper** than the web client, which re-fetches bodies it has already
shown whenever its 600-second server-side cache expires. The one-time backfill is the
whole cost, and it is bounded, resumable and pausable. If Nextcloud wants a server-side
guard, the honest ask is a bulk-body endpoint — noted in
[../feedback/server-findings.md](../feedback/server-findings.md).

## What v2 adds to the mirror (WS-18)

Version 2 of the schema widens "mirror" from mail to everything the app shows: settings,
drafts, the outbox, contacts, calendars, teams, and cached server answers. The shape of the
rule does not change — views read these tables, sync writes them — but the tables fall into
four behavioural groups, and each group has one write discipline.

### Who owns a row: login or account

v2 introduces a `login` row per signed-in identity — the `(serverURL, loginName)` pair the
Keychain item is keyed by. Everything that belongs to the Nextcloud *user* rather than to
one of their mail accounts hangs off it with `ON DELETE CASCADE`: preferences, text blocks
and their shares, trusted senders, internal addresses, S/MIME certificates, cached server
results, recipient suggestions, Files listings, Smart Picker results, address books (and
the whole contacts mirror under them), calendars and teams. The instance flags the web
client gets as initial state (`disable-snooze`, `attachment-size-limit`, …) are nullable
columns on `login`: NULL means undiscovered, and the UI treats the feature as on.

Account-scoped state — aliases, quick actions and their steps, delegations, Sieve state,
drafts, the mirrored outbox — cascades from `account` exactly as mail does. Sign-out is
`MailStore.deleteLogin(_:)`: the identity's account rows and its login row in one
transaction, with the schema doing the rest ([ADR-0079](../decisions/0079-a-login-table-roots-instance-state.md)).
`LoginCascadeTests` counts every table in the file to prove it.

### Server-owned lists are replaced, not merged

Aliases, preferences, text blocks, quick actions, trusted senders, internal addresses,
delegations, certificates, teams and the outbox are settings-sized lists the
server owns completely. Each sync writes them wholesale — delete the scope, insert the
listing — because a row deleted on the server must disappear here and no column in them is
the mirror's own. Where children need their parents' local ids (text block shares, quick
action steps, team members), the replace call answers with the inserted rows.

The exceptions carry mirror bookkeeping and are reconciled instead: `addressBook`
keeps `syncToken`, `lastSyncAt` and the user's own `isEnabled` toggle across listing
refreshes (losing the token would force a full CardDAV re-sync of every book), `calendar`
keeps its token too and is [merged by URL](#calendars-are-mirrored-whole-ws-47), and
`sieveState` is a one-row-per-account upsert.

### Contacts are a real mirror, like mail

Contacts sync incrementally (RFC 6578), so `contact` rows are upserted by
`(addressBookId, href)` and keep their local ids across updates — observations of one card
keep firing. The raw vCard is the authoritative column (ADR-0069); display columns, the
`contactEmail`/`contactPhone`/`contactCategory` rows and the group-member rows are derived from it and
rewritten on every write, the same argument as v1's address rewrite. `contactSearch` is a
standalone FTS5 table keyed by `rowid = contact.id`, written in the same transaction as the
card and deleted by trigger ([ADR-0024](../decisions/0024-fts-deletes-in-a-trigger.md)). It has
two readers: the contact list searches all nine columns, the composer's autocomplete the first
three ([ADR-0262](../decisions/0262-one-contact-search-table.md)).
Group membership is stored by member UID, not foreign key, because the member's card may
arrive after the group's.

### Calendars are mirrored whole (WS-47)

`calendarObject` is one resource of one calendar, found by `(calendarId, href)`, with the raw
iCalendar text as the authority and the columns a query needs beside it
([ADR-0142](../decisions/0142-calendar-objects-are-mirrored-whole-and-expanded-on-read.md)).
`calendarAttendee` and `calendarSearch` are rewritten with it. The list itself is merged by
URL, one home at a time (`syncCalendars(_:loginId:delegatorURL:)`): replacing it would delete
every event, and one delegator's home that cannot be reached must not cost another its rows.

A view asks for a range and gets candidates: every object of a shown calendar whose first to
last occurrence overlaps it, widened by a day on each side. A `lastEnd` of NULL means the
series never ends. `version` goes up when the text changes and is the cache key for
expansions ([ADR-0182](../decisions/0182-a-calendar-object-counts-its-versions.md)). A message
finds its event through `message.invitationUID`
([ADR-0180](../decisions/0180-the-invitation-uid-is-a-message-column.md)).

Measured by `CalendarPerformanceTests` in a debug build, on disk: 10,000 generated objects of
1 kB over ten years, 500 of them endless.

| | Measured |
| --- | --- |
| Writing them in batches of 100 | 1.1 s |
| On disk, with attendees and search | 23 MB for 9.6 MB of iCalendar |
| Candidates for a day / a month / a year | 284 in 2.4 ms / 374 in 3.1 ms / 1,376 in 10.2 ms |
| A month in 2047, endless series only | 500 in 3.7 ms |
| Search, a word in every title / one title | 30 ms / 0.5 ms |

Expanding the candidates is not in these numbers.

`serverSnapshot` is one row per login: the server's version, the user's apps, the
capabilities, and the features a route has refused since
([ADR-0151](../decisions/0151-server-features-come-from-the-version-and-the-app-list.md)).

### Drafts are local-first; the outbox and server results are caches

`draft` rows are authoritative on this machine (ADR-0066): the composer writes them,
recipients and attachments are child tables because they are edited individually, and the
flush to the server's draft API stamps `remoteId`/`savedAt` after the fact. `outboxMessage`
is the opposite — a plain mirror of `GET /api/outbox`, recipients as JSON, replaced on
every poll. Server-computed answers (summaries, translations, quota, autocomplete
supplements, Files listings, Smart Picker results) are cached rows per
[ADR-0067](../decisions/0067-server-results-are-rows.md), keyed by kind and a kind-specific
key, each with `fetchedAt` so the owning feature can expire them. `snooze` is one row per
hidden message; the list excludes snoozed rows by anti-join and a sweep wakes the due ones
through the `until` index.

Every v2 table is a rowid table, deliberately: each of them can end up behind a view, and
a `WITHOUT ROWID` table is invisible to `ValueObservation`
([ADR-0025](../decisions/0025-rowid-tables-for-anything-observed.md)).
