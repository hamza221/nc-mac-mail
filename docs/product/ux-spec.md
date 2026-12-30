<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# UX specification

*Screen by screen, including the states people actually hit. Component signatures are in
[../reference/ui-components.md](../reference/ui-components.md).*

## Window

One `NavigationSplitView`, three columns, the macOS shape every mail client uses.

```
┌───────────────┬──────────────────────┬──────────────────────────────────┐
│ SIDEBAR       │ MESSAGE LIST         │ MESSAGE                          │
│ 200–320       │ 280–480              │ remaining, min 420               │
│               │                      │                                  │
│ ▾ Work        │ ○ Sookie St. James   │ The Dragonfly opening menu       │
│   Inbox    7  │   The Dragonfly…  3m │ ● Sookie St. James  ·  14:22     │
│   Sent        │ ● Michel Gerard      │ to Lorelai Gilmore               │
│   Drafts      │   Front desk rota 2h │ ──────────────────────────────── │
│   Archive     │   Luke Danes         │ I moved the risotto to the       │
│   Junk        │   Re: coffee     Tue │ second course, tell me what…     │
│   Trash       │                      │                                  │
│ ▾ Personal    │                      │ 📎 menu.pdf  179 KB              │
│   Inbox    2  │                      │                                  │
│ ─────────────  │                      │                                  │
│ ⟳ 12,431/48,902                     │                                  │
└───────────────┴──────────────────────┴──────────────────────────────────┘
```

Column widths persist, approximately: SwiftUI's `navigationSplitViewColumnWidth(min:ideal:max:)`
has no binding that reports back what a drag resized a column to, so WS-13 tracks each
column's rendered width with a `GeometryReader` and feeds it back in as the next launch's
`ideal`. It is a measurement, not a restoration the framework promises, and it was not
verified against a live drag in this environment (no GUI). Collapsing the sidebar is the
system's behaviour, not ours. Window size and the sidebar selection restore on launch — state
restoration, not a preference.

### What the sidebar can select (WS-25)

One selection drives the content and detail columns. It is a `SidebarSelection`:

| Selection | Content column | Detail column | Built by |
| --- | --- | --- | --- |
| `.mailbox(id)` | that mailbox's messages | the message | v1 |
| `.unifiedInbox` | every account's Inbox, merged | the message | WS-28 / WS-29 |
| `.priorityInbox` | Important, follow-ups, then the rest | the message | WS-28 / WS-29 |
| `.favorites(inboxId:)` | the starred messages of that Inbox | the message | WS-28 / WS-29 |
| `.outbox` | the server outbox: scheduled and failed sends | the outbox message | WS-27 |
| `.contacts(sessionId:, scope:)` | the contact list of one login, `scope` = All, Favorites, one address book, one group, Not grouped, one team, Recently contacted, External invitations ([ADR-0070](../decisions/0070-contacts-sidebar-section.md)) | the contact card | WS-35 |

Every selection now has its view — Contacts last, with WS-35 ([Contacts](#contacts-ws-35)); the
placeholder the shell showed until then is gone. The sync engine keeps running underneath
whichever is shown.

**Restoring.** The selection is saved locally the moment it changes and comes back exactly on
the next launch — a contacts scope included. With nothing saved locally (a new Mac, a wiped
mirror), the window opens on the server's `start-mailbox-id` preference, the same one the web
client opens on; failing that, on nothing selected.

**The start mailbox.** After 5 seconds on a mailbox, Unified inbox or Priority inbox, that
choice becomes the server's `start-mailbox-id` (a mailbox's server id, or `unified` /
`priority`, as the web client writes it). It is a queued preference change, so it works
offline and is not written when the value is already the server's. Moving on within 5 seconds
writes nothing. Favorites, the outbox and contacts are never a start mailbox.

**Compose.** Every way of starting a message — New, Reply / Reply all / Follow up, Forward,
Edit as new, open a draft, open an outbox message, a smart reply, the Share extension — is a
`ComposeRequest` passed to `openComposer`, which opens one composer window for it (WS-27 builds
the window).

**Signing out** an account stops everything running for its login — mail sync, sending,
contacts, the calendar list, server state — before the Keychain item is gone from the session.
Choosing to remove local copies also deletes the login's contacts and settings mirror. The last
account signed out returns the window to the sign-in screen.

## Sidebar

`List(selection:)` with a section per account, in server `order`.

- **Account header** — `NCNavigationCaption(account.name)`. A trailing `action:` menu
  carries Refresh, Storage… and Sign out.
- **Mailbox row** — `NCNavigationItem(displayName, icon:, count: unread)`, nested in
  `DisclosureGroup` where the tree has children. Expansion state persists per mailbox.
- **Order** — special roles first, in the order people expect: Inbox, Drafts, Sent,
  Archive, Junk, Trash; then the rest alphabetically, case- and locale-insensitive.
  `MailboxTree` is a pure function and is unit-tested
  ([../delivery/testing-strategy.md](../delivery/testing-strategy.md)).
- **Unsubscribed mailboxes** are shown in secondary text with no mirror, because they still
  work, just without a local copy ([../decisions/0007-subscribed-mailboxes-only.md](../decisions/0007-subscribed-mailboxes-only.md)).
- **`\noselect` mailboxes** are container rows: expandable, not selectable.
- **Footer** carries, in priority order, whichever is true:
  1. backfill progress — `ProgressView` + "12,431 of 48,902";
  2. "Offline" when there is no route;
  3. "2 actions waiting" when the queue has visible failures, tappable to a popover;
  4. nothing at all when everything is fine. Idle chrome is noise.

**Context menu per mailbox:** Mark all as read, Refresh, Get info.

**Get info** opens a sheet (`MailboxInfoView`) that reads the mirror and nothing else, live,
so it moves while the backfill runs or the user triages:

- **On the server** — total and unread messages as of the last folder refresh
  (`mailbox.totalCount`, `mailbox.unreadCount`; the raw column, not the sidebar's local
  figure from [ADR-0060](../decisions/0060-unread-counts-come-from-the-mirror-once-complete.md)).
- **On this Mac** — mirror status (not mirrored; downloading the message list; downloading
  messages, *n* to go; complete), then messages mirrored, unread, bodies downloaded and,
  when any, bodies that could not be downloaded — counted from `message` rows by
  `MailStore.observeMailboxCounts(mailboxId:)` — and the last sync, relative.
- **When the last sync failed** — an `NCNoteCard(.warning)` with `lastSyncError` in plain
  words, how many times in a row it failed, and that the next sync retries. The stored error
  is never shown verbatim; an unrecognised one gets a generic sentence.

A mailbox whose last sync failed also carries a tooltip on its row pointing at Get info.

## Sidebar and mailbox management (WS-28)

Supersedes the v1 "Sidebar" section above where the two differ. Every rule is §3 of the web
client's QA checklist (nextcloud/mail#13797), mapped to a native sidebar. The sidebar reads
the store and nothing else; every folder change is a queued operation, so it works offline and
appears at once; remove account, repair and delegation are online-only commands
([ADR-0068](../decisions/0068-settings-commands.md)) whose outcome is the only thing awaited.

**Top.** A "New message" button above the list opens the composer
(`ComposeRequest.new(accountId: nil, mailto: nil)`).

**Order of the list.**

1. **Priority inbox** — always. **All inboxes** — only with more than one account; its count
   is the sum of every Inbox's unread. Both are `SidebarSelection` values, never folders.
2. **One section per account**, in account order. The header is the account's email address.
   - **Fold** (nextcloud/mail#13736). A chevron before the address folds the account to its
     header; "Collapse account" / "Expand account" in the account menu does the same. A folded
     account hides every folder, Favorites and the folder toggle (the "Connection failed" row
     stays) and shows its Inbox's unread count after the address. The address opens the
     account's Inbox, folded or not; a folded account whose Inbox is open is highlighted
     (Favorites does not count). A disabled account has no chevron and its address opens
     nothing. The state is the server's `account-settings` preference, written through the
     queue, so it follows the web client; adding a folder unfolds the account. A failed write
     says "Could not save the expanded or collapsed state of the account section"
     ([ADR-0116](../decisions/0116-account-fold-lives-in-the-account-settings-preference.md)).
   - Folders, as v1's tree. Under each top-level Inbox, a **Favorites** row (star) that selects
     `.favorites(inboxId:)`. It has no count.
   - **Folder collapse.** Inbox, Drafts, Sent and Trash (by role, or the account's configured
     drafts/sent/trash folder) are always visible. When more than one *other* top-level folder
     exists, the rest hide behind a last row: "Show all folders" ("Show all subscribed folders"
     when the account shows only subscribed folders) / "Collapse folders". Collapsed is the
     default, as on the web; the choice persists per account.
   - **Show only subscribed folders** removes unsubscribed folders from the tree.
   - **Counts.** A folder's unread count; a folder whose subfolders hold unread mail adds a
     second, outlined count with the subfolders' total ("3 (5)" on the web). No count on Trash.
   - **Names and icons.** Top-level special folders show translated names (Inbox, Drafts, Sent,
     Trash, Junk, Archive, All) whatever the server calls them; the snooze folder gets a clock,
     a shared folder a shared-folder glyph.
   - **Connection failed.** When the account's connection test (run once per account when the
     sidebar starts, `SettingsCommands.testConnection`) says the server cannot be reached with
     the stored credentials: a warning row "Connection failed. Please verify your information
     and try again" with a "Change password" button that opens the account's Mail server
     page in Settings — "Reconnect
     to Mailbox" for an OAuth (`xoauth2`) account, which has no password. An account whose
     payload says `oauthNeedsReauth` gets the row even while its test passes, reading "The
     sign-in for {email} expired and could not be renewed automatically. Reconnect to keep
     this account in sync." with "Reconnect to Mailbox". The folders stay listed — they are
     the mirror, readable offline.
   - **Provisioned and disabled** ([ADR-0086](../decisions/0086-a-provisioned-account-that-cannot-connect-is-disabled.md)):
     a provisioned account whose connection test fails shows no folders, only the row
     "Provisioned account is disabled"; its account menu holds only the explanation "Please
     login using a password to enable this account. The current session is using passwordless
     authentication, e.g. SSO or WebAuthn."
3. **Contacts**, one section per signed-in login — see [Contacts](#contacts-ws-35).
4. **Outbox** with its count, only while `outboxMessage` has rows (`.outbox`).
5. **Mail settings** opens the Settings window.

**Account menu** (the caption's trailing ⋯):

- "Used quota: 42 % (10 GB)" from the account's `serverResult` quota row (requested when the
  sidebar starts and on Refresh); "Used quota: 42 %" from `account.quotaPercentage` when the
  server gave no limit; nothing when neither says anything.
- Refresh. Account settings… (Settings → Accounts). Storage… (v1).
- Delegate account… — not for a delegated or provisioned account. A sheet listing the account's
  delegates (mirrored), each with Revoke (confirmation "Revoke access?" / "{user} will no
  longer be able to act on your behalf"); "Add delegate" takes a Nextcloud user ID and
  "Delegate access" runs the command. Errors: "Could not delegate access" / "Could not revoke
  delegation", with the server's message when it sent one.
- Show only subscribed folders — a checkmark toggle, queued (`patchAccount`).
- Add folder… — an alert with "Folder name"; Create queues `createMailbox` at the top level.
  An empty name, or one containing the account's hierarchy delimiter, is refused with
  "Unable to create mailbox. The name likely contains invalid characters. Please try another
  name."
- Move up (not on the first account) / Move down (not on the last): every account gets its new
  position as a queued `patchAccount(order:)`, so the order persists and syncs.
- Remove account… — not for a provisioned or delegated account. Confirmation "Remove account"
  / "The account for {email} and cached email data will be removed from Nextcloud, but not
  from your email provider." / "Remove {email}". Failure: "Could not delete account".
- Sign out (v1).

**Folder menu** (context menu on a real folder; a virtual entry or a synthetic container has
none). Rights follow the server's `myAcls`; a server without ACL support allows everything.

- Info line: "{total} messages" or "{unread} unread of {total}"; "Loading …" before the first
  folder refresh reported a total.
- Mark all as read [s] — queued `markMailboxRead`.
- Add subfolder… [delimiter, k] — alert "Folder name"; queues `createMailbox` with
  `parent<delimiter>name` and expands the parent.
- Rename… [no subfolders, x] — alert pre-filled with the folder's name; queues
  `renameMailbox`. Enqueue failure: "An error occurred, unable to rename the mailbox."
- Move folder… [not special, delimiter, no subfolders, x] — a sheet "Choose target folder":
  the top level ("/") and every folder with right k, except itself; "Move" queues
  `moveMailbox`.
- Repair folder — `SettingsCommands.repairMailbox`; on success the folder is refreshed. A 429
  shows "Please wait {n} minutes before repairing again", {n} from `Retry-After` (10 when the
  server sent none), and Repair stays disabled for that folder until then.
- Subscribed — checkmark toggle, queued `setMailboxSubscribed`. Sync in background — checkmark
  toggle, not on Inbox, queued `setMailboxSyncInBackground`.
- Delete all messages… [t, e] — confirmation "Clear mailbox {name}" / "All messages in mailbox
  will be deleted." / "Clear folder"; queued `clearMailbox`.
- Delete folder… [not special, no subfolders, x] — confirmation "The folder and all messages in
  it will be deleted."; queued `deleteMailbox`; if the folder was selected, the selection moves
  to Priority inbox.
- Refresh, Get info (v1).

"Clear cache" is a debug-only web tool and excluded ([ADR-0064](../decisions/0064-v2-parity-scope.md)).

**Drag and drop (§3.4).** The message list drags a `MessageDragPayload` (local message ids,
source mailbox, account; UTType `com.nextcloud.mail.message-drag`). A folder row accepts it
when it is selectable, in the same account, not the source folder, not Drafts or Sent, and has
right i; it highlights while targeted and moves the rows through the triage move (thread or
message per the list view, with undo). Hovering a drag over "Show all folders", a collapsed
parent or a folded account's header expands it for the drag; the collapsed or folded state
comes back after the drop.

**Errors.** Queue failures after the fact use the footer's "actions waiting" (v1). Commands
show their failure in an alert, with the server's message when there is one.

## Message list

`List(selection:)`, multi-selection enabled, windowed over the database.

Row is `NCListItem` with the Mail shape:

```swift
NCListItem(senderDisplayName, subtitle: subject) {
    NCAvatar(displayName: senderDisplayName, user: senderEmail, load: avatarLoader)
} details: {
    VStack(alignment: .trailing) {
        NCListItemDetails(date: sentAt, unreadCount: 0)
        HStack { presentStateGlyphs; threadCountBubble(.neutral); unreadBubble(.highlighted) }
    }
}
.fontWeight(row.threadUnreadCount > 0 ? .semibold : nil)
```

The counts share one line under the date. The first build put the unread bubble inside
`NCListItemDetails` and the thread count in `trailing:`, two columns at two heights.

- **Unread** is the semibold weight plus the counter bubble, matching the showcase. It is the
  *thread's* unread count, not the drawn message's `isSeen`, which is one rule for both views
  rather than two ([../decisions/0041-unread-is-the-threads-unread-count.md](../decisions/0041-unread-is-the-threads-unread-count.md)).
- **Sender** is the display name, or the address when there is none. The name is the
  sender's to choose and can read as somebody else's address, so the row's tooltip and its
  VoiceOver label carry `Name <address>` (`Address.nameAndAddress`) whenever the two differ.
  The message header always shows the address itself.
- **Avatar photo** from the mirror's `avatar` table, which the per-account `AvatarFetcher`
  fills from the server's avatar endpoint. Until a row exists `NCAvatar` draws coloured
  initials, and the photo replaces them when the row lands, with no request from the view.
- **Starred** shows `star`, **attachments** a clip, **answered** a reply arrow, on the
  trailing side and only when they apply. The first design put three fixed-width slots
  ahead of the avatar to keep rows aligned. In use, that was a blank column on nearly every
  row that pushed avatar and subject right, so QA moved the glyphs (2026-10-03).
- **Threaded view** shows the newest message of each thread with a count badge; flat shows
  every message. Toolbar `Picker`, remembered once for the app rather than per account
  ([../decisions/0040-list-view-is-remembered-per-app.md](../decisions/0040-list-view-is-remembered-per-app.md)).
- **Date grouping** — Today / Yesterday / This week / Earlier as section headers. Cheap,
  and it is how people navigate a long list.
- **Sort** is newest first, and does **not** yet follow the account's server-side
  `sort-order` preference. Nothing persists that preference — `SyncScheduler` reads it and
  keeps it in memory ([../decisions/0036-sort-order-decides-the-cursor.md](../decisions/0036-sort-order-decides-the-cursor.md))
  — and the store's list queries are `ORDER BY m.sentAt DESC` with the index that makes them
  fast. Making the two clients agree needs a column on `account` and an ordering parameter on
  `observeMessages`; WS-08's report carries the request.
- **Selection** — click selects, ⇧-click extends, ⌘-click toggles. Toolbar and context menu
  act on the whole selection.

**States**

| State | What is shown |
| --- | --- |
| Mirrored, has messages | The list |
| Mirroring, first page in | The list, growing. No spinner |
| Mirrored, empty mailbox | `ContentUnavailableView("No messages", …)`, with the icon through `MailSymbol` |
| Search, no hits | `ContentUnavailableView.search` with the query |
| Mailbox unselectable | Never reachable: the row does not select |
| Never mirrored, offline | "Not downloaded yet" plus what will happen on reconnect |

## Message view

Native chrome, WebView body ([../architecture/rendering.md](../architecture/rendering.md)).

```
Subject                                                    .title2, semibold
● Sender Name <sender@example>                 14:22       NCUserBubble, .medium
to Lorelai Gilmore, Michel Gerard  ▾                       NCChip each, collapsed past 3
───────────────────────────────────────────────────────────
[ NCNoteCard .warning — remote content blocked ]           only when applicable
───────────────────────────────────────────────────────────
  body
───────────────────────────────────────────────────────────
📎 menu.pdf 179 KB   📎 rota.ods 22 KB     [Save all]      only when applicable
```

- **Sender** — the name and, in secondary text inside the bubble, `<address>` whenever the
  name is not that address (case and surrounding blanks ignored). A sender with no name
  shows the address once. The address keeps its width and the name truncates first, so a
  padded name cannot push it out. `"security@paypal.com" <attacker@evil.example>` reads as
  exactly that.
- **Remote content blocked** — **Show images** and **Always show from
  attacker@evil.example**: the trust button names the address it trusts, and is not
  offered when the sender has no address.
- **Toolbar**: Reply, Reply all, Forward, then Archive, Delete, Junk, Move ▾, Star, Mark unread,
  Refresh. The first three act on the open message, also when it is not the selected one in its
  conversation; Reply all needs more than one recipient, and Reply reads "Follow up" on a
  follow-up ([ADR-0163](../decisions/0163-the-toolbar-replies-to-the-open-message.md)). `NCButtonStyle.icon`
  with `.help` tooltips carrying the shortcut.
- **Thread** — siblings listed below, collapsed, newest last, with the selected one
  expanded. Clicking a sibling expands it in place; it does not navigate.
- **Phishing and security** — a `NCNoteCard(.error)` when the server's `phishingDetails`
  says so; a small verified badge for a valid DKIM or S/MIME signature. Absent when there
  is nothing to say. A permanent green badge teaches people to ignore badges.
- **Attachments** — a row of chips; click downloads through a save panel; images preview in
  Quick Look.

**States**

| State | What is shown |
| --- | --- |
| Body mirrored | The message |
| Body not mirrored, online | Header immediately, body placeholder for the moment it takes; the fetch is queued at the head |
| Body not mirrored, offline | Header, and "This message has not been downloaded yet. It will be available when you are back online." |
| Body fetch failed | The same, plus Retry |
| Nothing selected | `ContentUnavailableView("No message selected")` |

Note the shape of the second row: the header is always available, because the envelope is
always mirrored. The app never shows an empty screen where a message should be.

## Search

`.searchable` on the message list, ⌘F.

- Results replace the list, as you type, from the local index — no debounce theatre beyond
  the one frame it takes.
- Scope control: **This mailbox** / **All mail** (across accounts).
- Matches highlighted with `NCHighlightText`.
- Result rows carry the mailbox name, since "all mail" spans folders.
- Footer states the coverage while the backfill is incomplete: "Searching 31,204 of 48,902
  downloaded messages." Honest, and it disappears when the mirror completes.
- While **This mailbox** is not fully mirrored and the app is online, a pause in typing also
  asks the server for matches on subject, sender, recipients and filters. They join the
  results as they reach the mirror, and the footer says "Searching older mail on the server…"
  meanwhile. Body, tags and "To me" are matched locally only, and **All mail** never asks
  ([ADR-0164](../decisions/0164-search-asks-the-server-while-a-mailbox-is-incomplete.md)).
- Escape clears and returns to the mailbox.

## Search filters (WS-32)

v1's instant search stays exactly as it is; the filters refine it. Every result comes from the
local index (`messageSearch` FTS5 + `message` columns), including what the server search above
adds to it.

**Filter bar.** A row under the toolbar, shown while the search field is active or any filter
is on:

- Three toggle chips (`NCChip`, `.primary` when on): **Has attachment**, **Unread**,
  **To me**. "To me" means a `To:` recipient is the message's account address or one of
  that account's aliases.
- **Search parameters…** opens the sheet; its label carries the number of active parameters.
- **Clear** resets every chip and parameter (shown only when one is on). Escape in the field
  clears the text, as before; the filters stay until cleared, so the bar stays visible.

**Search parameters sheet.** A form, applied when **Search** is pressed (Cancel discards):

| Field | Meaning |
| --- | --- |
| Subject | Words in the subject only (same prefix/phrase rules as the field) |
| Body | Words in the downloaded body only |
| Date range | Optional start and end day, both inclusive, local calendar |
| From | **One** address; entering another replaces it |
| To / Cc / Bcc | Any number of addresses each; a message matches if it has **any** of them in that field |
| Tags | Any number; a message matches if it carries **any** of them |
| Important, Favorite, Has attachments, Mentions me | Toggles ("Has attachments" is the same filter as the chip) |

Address fields take an address typed and confirmed with Return, suggesting addresses already
seen in mirrored mail as you type. Every address match is exact and case-insensitive.

**Rules.**

- Different filters combine with AND; values within one field combine with OR.
- A search term needs at least two characters; shorter terms are ignored (in the field,
  Subject and Body alike). One character typed with no filter on leaves the mailbox showing.
- Filters without any text are a search too: results are then newest first. With text they
  stay ranked by relevance (subject and people above body), ties newest first.
- The scope control (This mailbox / All mail) applies to filters exactly as to text.
- Empty result: the list's generic no-results state.

## Composer editor (WS-20)

The rich text editor the composer (WS-27) embeds. A TextKit 2 `NSTextView` that serialises
to the fixed HTML tag set itself ([ADR-0065](../decisions/0065-native-rich-text-editor.md),
[ADR-0073](../decisions/0073-editor-canonical-html.md)); the §6.5 checklist rows are the
parity target. The editor owns no mail types and no network: HTML comes in through
`HTMLImporter` and leaves through `HTMLSerializer`, and nothing in between can fetch.

```
┌──────────────────────────────────────────────────────────────────────────┐
│ Paragraph ▾  Font ▾  13 ▾ │ B I U S │ A⃞ ▨ x₂ x² │ 🖼 │ ≡▾ ⇥ ⇤ │ • 1. ❝ │
│ 🔗  ⌫fmt  🔍  </>  ↶ ↷                                                   │
├──────────────────────────────────────────────────────────────────────────┤
│ The quarterly numbers are in — see the chart below.                      │
│                                                                          │
└──────────────────────────────────────────────────────────────────────────┘
```

**Modes.** `EditorDocument.mode` is `.plain` or `.rich`. Which one a new message starts in
is the account's writing mode — wired by WS-27/WS-39, not here. Turning formatting on is
instant. Turning it off while the document carries any formatting asks first: "Turn off
formatting" — **Turn off and remove formatting** / **Keep formatting** — because the
strip is destructive. In plain mode the toolbar shows Undo/Redo only and typing attributes
are pinned to the base font.

**Toolbar** (rich mode, every control labelled for VoiceOver, shortcuts in `.help`):

| Control | Behaviour |
| --- | --- |
| Paragraph style | Menu: Paragraph, Heading 1–3 → `p`, `h1`–`h3` |
| Font family | Menu: Default + the web client's list (Arial, Courier New, Georgia, Lucida Sans Unicode, Tahoma, Times New Roman, Trebuchet MS, Verdana) → `span[style=font-family]` |
| Font size | Menu: Default, 9–24 → `span[style=font-size]`, px |
| B / I / U / S | `strong`, `em`, `u`, `s`; reflect the selection's state |
| Text colour / background | `ColorPicker`s → `span[style=color]`, `span[style=background-color]` |
| Subscript / superscript | `sub`, `sup`, mutually exclusive |
| Insert image | Open panel (png/jpeg/gif/bmp/webp, >10 MB refused) → `img[src=data:…]`, embedded base64, width kept in the HTML |
| Alignment | Menu: left, centre, right, justify → `text-align` on the paragraph |
| Image alignment | Not on the toolbar: with exactly one image selected, Format ▸ Left Aligned / Centred / Right Aligned Image, and the same three at the top of the image's context menu (right-click selects the image). Checkable; choosing the active one clears it. Aligning splits the image out of surrounding text into its own paragraph, which goes out as the web's `figure.image` with the CKEditor class and inline margins ([ADR-0122](../decisions/0122-image-alignment-is-a-figure-paragraph.md)); text alignment applied to that paragraph moves the image with it. nextcloud/mail#13509 |
| Image size | Not on the toolbar: clicking an image selects it, and exactly one selected image has an outline with corner handles. Dragging a handle resizes it live and in proportion, between 16 px and the width of the text; mouse up is one undo step, Escape abandons it. Without dragging: the image's context menu has Image Width ▸ 25 %, 50 %, 75 %, 100 % of the original width, and Reset Image Size. Goes out as `width="N"` on the `img`, no attribute at the original size ([ADR-0134](../decisions/0134-images-resize-by-an-overlay-and-one-width.md)) |
| LTR / RTL | `dir` on the selected paragraphs |
| Lists | Bulleted / numbered → `ul`/`ol` + `li`; toggling again lifts back to paragraphs |
| Quote | `blockquote` around the selected paragraphs |
| Link | Popover with a URL field; applies to the selection, inserts the URL as text when there is none |
| Remove format | Strips inline formatting, keeps blocks |
| Find and replace | `NSTextFinder` find bar with replace, incremental |
| Source | Swaps the editor for an editable HTML text view; toggling back re-imports through `HTMLImporter`, accepting the canonical-form loss |
| Undo / redo | The view's `UndoManager`; formatting operations register their inverse |

**Triggers**, typed at a word boundary (start of paragraph or after whitespace):

- `:` opens the system emoji palette (`NCEmojiPalette`). The palette inserts at the caret;
  when an emoji lands right after the trigger the colon is removed, and typing anything
  else — including Space — cancels and keeps the colon
  ([ADR-0074](../decisions/0074-editor-triggers.md)).
- `@` mention, `!` text block, `/` Smart Picker: one session API. The characters typed
  after the trigger are the query; a popover anchored at the caret lists what the
  `MentionProvider` / `TextBlockProvider` / `SmartPickerProvider` returns (implemented by
  WS-26/WS-27; without a provider the trigger is inert). Choosing a row replaces the
  trigger and query: a mention becomes a `mailto:` link and is reported through
  `onMention` so the composer can add the address to To; a text block inserts its HTML
  through the importer; a Smart Picker row inserts a titled link. Escape, Space or moving
  the caret out of the session cancels.

**Paste and drop.** The readable pasteboard types are plain text, RTF, RTFD, images, HTML
and file URLs — nothing else. HTML goes through `HTMLImporter` only, never
`NSAttributedString(html:)`, so pasting never makes a network request; RTF is normalised
to the attribute set the serialiser understands (pasted fonts and sizes survive, per
§6.5). Pasted or dropped files — including screenshots off the pasteboard — become
attachments through the `onFileDrop` callback, not inline content. In plain mode only
plain text is readable.

**Out of editor scope** (owned elsewhere, listed so reviewers do not look for them here):
the composer window and fields (WS-27), "Insert image from Files" (WS-33 via WS-27),
account writing-mode default and signature handling (WS-27/WS-39), the ~300 ms live
source-sync of the web client — the native source view syncs on toggle instead.
Interactive image resize handles are not in v2's editor; width survives the round trip and
is the serialised unit (library feedback records the TextKit 2 gap).

## People: suggestions, bubbles and the contact card (WS-26)

Implements [ADR-0072](../decisions/0072-local-first-autocomplete.md). Everything here reads
the mirror; the only network effects are a queued `contactPut` and the ADR-0067 autocomplete
supplement, both written to the store by engines.

**Recipient suggestions** (`RecipientSuggestionProvider`, consumed by the composer's chip
fields and the editor's `@` mentions).

- Typing yields local results immediately, from four sources: the contacts mirror (every
  enabled address book, the system book included; people and groups), the login's own
  identities (account addresses and aliases), and every address seen in mirrored mail.
- Ranking, top to bottom: contacts and contact groups by most recent interaction (the
  newest mirrored message carrying one of their addresses; never-mailed contacts follow,
  by name); then mail-derived addresses by frequency (messages carrying them), newest
  first on ties; then the server supplement's extra rows; own identities last.
- Dedup by address, case-insensitively: an address appears once, under its best source.
  An own identity is always shown as an identity (last), even when the system address book
  also lists it.
- At two or more characters, `GET /api/autoComplete?term=` is requested after the local
  list is shown. Its rows land in `recipientSuggestion` and are merged in as they arrive:
  the list may grow, it never reorders what was already shown above the server rows.
  Offline the request is skipped and the cache from an earlier identical term is used.
- Matching: every typed word must prefix a word of the name, nickname or organisation, or
  appear inside the address. At most 20 suggestions.
- A contact group expands to its mirrored members' first addresses when picked; a server
  group (`nextcloud:<gid>`) is kept as one recipient and the server expands it on send.
- `@` mentions use the same local list, addresses only.

**Recipient bubble** (`RecipientBubble`, parity §5.11) — a person chip (avatar + name, the
address when there is no name) used wherever a person appears in the message header. A click
opens the contact card as a popover.

**Contact card** (`ContactCardPopover(email:)`)

```
              (avatar)                         NCProfileCard, centred
           Lorelai Gilmore                     .headline
         lorelai@example.com                   .secondary
       Dragonfly Inn · Contacts                organisation · address book, when a contact
       [Reply]  [Copy address]
  [Add to contact…]  [New contact…]            only when no contact carries the address
  ▸ Show details                               only when one does
```

- Contact match: the enabled-book contacts carrying the address. Matched: name,
  organisation and book shown; Add/New hidden.
- **Show details** opens what the contact says, read-only: see
  [The contact card and its editor](#the-contact-card-and-its-editor-ws-63).
- **Reply** opens a new composer to the address (`ComposeRequest.new` with a `mailto:`).
- **Copy address** puts the bare address on the pasteboard.
- **Add to contact…** — a search field over writable-book contacts (people, not groups),
  results as you type; picking one appends the address as an `EMAIL` and queues a
  `contactPut`. Works offline: the card updates at once, the write drains later.
- **New contact…** — name (prefilled from the label) and address book (writable, enabled;
  the login's own default book first); Create queues a `contactPut` that creates
  `<UID>.vcf`.
- Nothing in the card waits on the network; an engine-less login (signed out) disables the
  two write actions with an explanatory help tooltip.

**Recent mail with a contact** (`RecentMailList(email:sessionId:)`, the contact detail
pane) — the newest 20 mirrored messages of that login with the address in From/To/Cc/Bcc,
one per message (not per mailbox copy), each row: subject, the other party, date. Empty:
"No mail with this address yet." Click selects the message's mailbox.

## Settings

`Settings` scene, `Form` + `.formStyle(.grouped)`, three tabs.

**General** — default list view (threaded/flat), mark-as-read delay, appearance note.

**Accounts** — one row per account: name, address, mirror state, last sync, Sign out. A
note that accounts are added in the web client, with a button that opens it, because a
blank space where account creation should be is worse than an explanation.

**Storage** — the panel [ADR-0008](../decisions/0008-no-automatic-eviction.md) requires:

```
Work · lorelai@dragonfly.example
  48,902 messages · 812 MB local · mirror complete
  [Remove local copies]  [Re-download]  [Check for missing messages]

Personal · lorelai@example.com
  3,204 messages · 61 MB local · downloading bodies (2,104 remaining)   [Pause]
```

Every destructive confirmation says it removes **local copies only** and does not touch the
server.

## Keyboard

Matching the web client where it costs nothing, since people use both.

| Key | Action |
| --- | --- |
| `↑` `↓` | Move selection in the list |
| `←` `→` | Previous / next message |
| `A` | Archive |
| `S` | Toggle star |
| `U` | Toggle unread |
| `J` | Junk |
| `⌫` | Delete (trash, or erase when in trash) |
| `R` | Refresh |
| `⌘F` | Search |
| `⌘⇧F` | Search all mail |
| `⌘P` | Print message |
| `⌃⌘S` | Show or hide the sidebar |
| `⇧` + click | Extend selection |
| `Space` | Scroll the message body |
| `⌘,` | Settings |

Registered as `Commands` so they appear in the menu bar with their shortcuts — a shortcut
that exists only in a `keyboardShortcut` modifier is undiscoverable. These are the defaults;
Settings ▸ Shortcuts changes them
([ADR-0159](../decisions/0159-shortcuts-are-configurable-and-unique.md)).

## Errors, and the rule about them

One rule, and it is the difference between a calm app and a nervous one:

> **Nothing that the app can retry gets a dialogue.**

- Offline → one sidebar indicator. Not a banner, not a sheet.
- Sync failure on one mailbox → that mailbox's row shows it on hover, and Get info explains.
- Queued actions failing → one aggregate indicator after five attempts, "N actions waiting",
  with a **Retry** button that clears every backoff and drains at once
  ([../architecture/offline-queue.md](../architecture/offline-queue.md)).
- Local mirror unreadable at launch → one alert, because the session would otherwise
  silently run on an empty copy: **Delete and Download Again** (deletes the file and
  relaunches), **Continue Without Saving**, or **Quit**.
- Authentication lost (401) → this one **is** modal, because nothing works until it is
  fixed: "Your session has expired. Sign in again." It comes from discovery at launch or
  sign-in, or from a 401 a sync records later in the session (a mailbox sync, an envelope
  page or a body fetch); once per login until it signs in again, however many requests
  fail (`SessionExpiryTrigger`).
- Disk full → surfaced once in the storage panel with the number of bytes needed.

## Accessibility

- Every control has a label; decorative icons are marked decorative. The library makes this
  mandatory at the type level.
- Full keyboard navigation, visible focus, no mouse-only affordance.
- VoiceOver rotor works over the list, and a row reads as "unread, from Sookie St. James
  <sookie@dragonfly.example>, The Dragonfly opening menu, 3 minutes ago".
- Dynamic Type throughout the native chrome; the message body keeps its own sizing, with
  ⌘+/⌘− to zoom it and ⌘0 for the actual size, HTML and plain alike. The zoom is one value
  for the app and is kept ([ADR-0161](../decisions/0161-one-zoom-and-one-undo-target.md)).
- A change away from the focus is announced once (`Announcer`): a refused address, an expired
  Undo, a failed save. A failure stays on screen until it is dismissed or retried, in the
  sheet it belongs to, with what was typed.
- What is still being typed counts. Send, Search and Create take in a complete address left
  in its field, and stop at an incomplete one, naming the field
  ([ADR-0160](../decisions/0160-typed-text-is-never-dropped.md)).
- Two things that look alike are told apart by name: contacts by email, phone, organisation or
  address book, attachments by kind, size and position, sends by subject.
- Reduce Motion honoured; Increase Contrast honoured through the library's contrast maths.
- Nothing is conveyed by colour alone: unread is weight plus a bubble, starred is a glyph.

## Triage v2: tags, snooze, quick actions, pickers, shortcuts (WS-31)

Everything here acts on the same `Selection` v1's triage does (one row = one thread in the
threaded view), goes through `MutationQueue` and nothing else, and therefore works offline
exactly as online. Undo is `⌘Z` on the triage `UndoManager` (ADR-0051).

**Where the actions live.** Every action is a menu-bar item in **Message** (so it has a key
or can be given one), and the same items appear in the list's context menu and — for the
§4.5 header "…" — in the toolbar's **More ▾** menu. Sheets (tags, move, custom snooze) are
presented by the main window's `.triagePresentations` host, so the menu bar can open them.

**Tags (§4.8).** *Message ▸ Edit Tags…* opens a sheet titled "Tags" for every selected
message (threads expand to members).

```
Tags                                   [Done]
Add default tags
  ● Work            [Set tag]       …
  ● Personal        [Unset tag]     …
Add tag
  ● Later           [Set tag]       …
  [+ Add tag]  → "Tag name"  ⏎
```

- Order: default tags (`$label2`…`$label5`, i.e. `isDefaultTag`), then tags set on *every*
  envelope, then alphabetical. `$label1` (Important) and the hidden system tags (`forwarded`,
  `hasattachment`, `has_cal`, `has cal`, `hasnoattachment`, `notjunk`, `loadremoteimages`,
  `unsubscribe newsletter`, and `$hasattachment` / `$hasnoattachment` — the names a JMAP
  account's server gives those keywords — matched on lowercased display name) are never
  listed, nor shown as chips. `$follow_up`
  shows as "Follow up".
- A row shows **Unset tag** when every envelope has it, else **Set tag**; one press applies to
  all envelopes and the chips update from the store observation. Undoable: the inverse
  restores each message's own previous labels.
- **Add tag** creates with a random `#rrggbb` colour; validation inline (no toast):
  "Tag name cannot be empty", "Tag name is a hidden system tag", "Tag already exists". The
  new tag is a placeholder row (ADR-0081) and may be set on messages at once, offline.
- Row "…": **Edit name or color** (inline name field + `ColorPicker`, same validation) and
  **Delete tag** (non-default only) → confirmation "The tag will be deleted from all
  messages." Tag create/edit/delete are not undoable (the web confirms instead).

**Snooze (§4.4).** *Message ▸ Snooze ▸* with exactly these presets, computed from the local
clock and calendar at the moment the menu opens:

| Preset | Shown when | Fires at |
| --- | --- | --- |
| Later today – 18:00 | before 17:00 | today 18:00 |
| Tomorrow – Tue 08:00 | always | tomorrow 08:00 |
| This weekend – Sat 08:00 | Monday–Thursday | this Saturday 08:00 |
| Next week – Mon 08:00 | not on Sunday | next Monday 08:00 |
| Custom… | always | sheet: `DatePicker` (date + time, not before now) + "Set custom snooze" |

Times are on the hour exactly (the web keeps the current minutes through moment's
`hour()`; the checklist and this client say 18:00/08:00). Hidden when the selection is
already in the account's Snoozed mailbox; then **Unsnooze** is shown instead. If the account
has no snooze mailbox, the first snooze queues `createMailbox("Snoozed")` and
`patchAccount(snoozeMailboxId:)` before the snooze, all offline-safe; an existing mailbox
named "Snoozed" is reused instead of creating a second. Snooze is undoable (⌘Z unsnoozes);
unsnooze is not (the message is back where it came from).

**Spam (§4.4).** *Message ▸ Mark as Junk* (`J`) toggles like the web: when every selected
message is already `$junk` the item reads **Mark Not Junk** and does `junk=false,notjunk=true`
and moves messages in Junk back to Inbox; otherwise flags junk and moves to Junk. Both also
mark read and clear Important, as the web does. Undo restores flags and folders.

**Quick actions (§4.4, §8.7).** *Message ▸ Quick Actions ▸* lists the selected messages'
account's quick actions, filtered by ACL on the source mailbox (`myAcls`; absent = all
rights): spam/tag/remove tags/important/favorite need `w`, read/unread need `s`, move/delete need `t`+`e`.
Steps run in order as queued operations, as one undo group. A tag step whose tag is gone
shows "Could not apply tag, configured tag not found"; a move whose mailbox is gone, "Could
not move thread, destination mailbox not found" (the remaining steps still run). **Remove
tags** unsets every exposed tag (not Important, not the hidden system tags, not Follow up)
on every selected message, or every message of the selected threads. Last item:
**Manage Quick Actions…** opens Settings. Disabled with "No quick actions" when empty.

**Move picker (§4.7).** *Message ▸ Move to Folder…* and the toolbar Move button open
"Choose target folder": a search field, breadcrumbs from "/", a list of the current level's
children (chevron drills in, breadcrumb goes back). Typing searches the whole tree and shows
full paths "Parent / Child". Empty states "No more submailboxes in here" / "No results".
Only folders with ACL `i` that are selectable are pickable; the source folder is a no-op.
Button **Move thread**/**Move message** is disabled until a folder is picked.

**Forward and edit as new.** *Message ▸ Forward as Attachment* →
`openComposer(.forward(messageIds:asAttachment: true))` for the whole selection;
*Message ▸ Edit as New Message* → `.editAsNew(messageId:)` (single message).

**Shortcuts (§2.6).** All registered as menu items; the composer ones are enabled only while
a composer window is key (WS-27 supplies the handlers through `FocusedValues`).

| Key | Menu item |
| --- | --- |
| `C`, `⌘N` | Message ▸ New Message, File ▸ New Message |
| `←` `→` | Message ▸ Previous / Next Message |
| `S` `U` `A` `J` `⌫` `R` | Star, Mark as Unread, Archive, Junk, Delete, Refresh |
| `⌘P` | File ▸ Print Message… |
| `⌘⇧D`, `⌘↩` | File ▸ Send (composer); second item "Send Now" for the web's Ctrl/Cmd+Enter |
| `⌘S` | File ▸ Save Draft (composer) |
| `⌃⌥1` `⌃⌥2` `⌃⌥3` | Format ▸ Heading 1/2/3 (rich composer) |
| `⌘F`, `⌘⇧F` | Edit ▸ Search Mail, Search All Mail |
| `⌃⌘S` | View ▸ Toggle Sidebar |

The Message menu's items that act on the list (all but New Message and Refresh) are enabled only
while the window with the message list is key and its search field is not, so a `⌘` or `⌃` key
the user chose for one still edits text in a composer or the search field (ADR-0159).

`Enter`/`Space` on a thread header and `Esc` are focus-level, not menu commands (WS-30).
Help ▸ Keyboard Shortcuts lists the whole table.

## Message list v2: layouts, sections, adornments (WS-29)

Extends [Message list](#message-list); where the two disagree, this section is current.

**Layouts.** The server's `layout-mode` preference, as the web client spells it:

| Value | Window |
| --- | --- |
| `vertical-split` (default) | Three columns: sidebar, list, message |
| `horizontal-split` | Two columns: sidebar, then the list above the message, both full width. The divider opens half and half, keeps its proportion as the window resizes, and a drag sets the proportion, remembered on this Mac ([ADR-0109](../decisions/0109-the-horizontal-split-is-a-proportional-swiftui-split.md)) |
| `no-split` | Two columns: sidebar, then the list full width; opening a message (double-click, Return) replaces the list with the message and a Back button |

In both splits the message pane has a **Close message** button (×) beside the thread subject
(nextcloud/mail#13912). It clears the selection, so the pane shows "No message selected",
and gives keyboard focus back to the list, scrolled to the closed row; the next arrow key
moves from that row. It marks nothing. It
has no shortcut ([ADR-0118](../decisions/0118-close-message-has-no-shortcut.md)). The list
layout has Back instead, and a message window closes as a window.

The selection lives in the list's model, not in a view, so switching layout keeps the
selected messages and the open message. `compact-mode` (`true`/`false`) drops the avatar to
small, the preview line and the adornment line, leaving sender, subject, date and glyphs on
two lines. All three preferences are written to the server through the queue's
`setPreference` kind (offline-safe), and read back from the mirrored preference rows of the
first signed-in login (lowest login id) — one window, one layout. Writing a preference
writes it to every signed-in login. Settings ▸ Appearance (WS-38) holds the same controls;
the list's toolbar View menu (Layout, Compact, Sort, Favorites on top) stays as a shortcut.

**Sort order.** `sort-order` `newest` (default) or `oldest`, queued as a preference like the
web client does — never kept locally. The list queries order by it; the mirror's cursor
semantics follow it on the next sync run (ADR-0036).

**Sections.**

| List | Sections, top to bottom |
| --- | --- |
| A mailbox, `sort-favorites` = `true` and the mailbox has starred messages | Favorites (starred, ungrouped), then the rest (not starred) in date groups |
| A mailbox otherwise | Date groups |
| Unified inbox (every account's Inbox, merged) | Favorites when `sort-favorites` is on, then date groups |
| Favorites (`.favorites(inboxId:)`) | The Inbox's starred messages, date groups |
| Priority inbox (every Inbox) | Favorites (starred; only when `sort-favorites` is on) · Follow up (tagged `$follow_up`, sent at least 4 days ago, any mailbox; only when `follow-up-reminders` is not `false`) · Important (`isImportant`) · Other (not important). With Favorites on, Important and Other exclude starred messages. No date groups. Empty sections are hidden. |

Follow up shows the result of `ServerStateMirror.checkFollowUps(messageIds:)` for the rows it
shows (`serverResult` kind `followUp`): a message whose reply has arrived
(`wasFollowedUp: true`) is dropped from the section before the queued tag removal lands.

**Date groups**, as the web client's `groupEnvelopesByDate`: Last hour, Today, Yesterday,
This week (from the start of the calendar week up to before yesterday), Last week (the
previous calendar week), Last month (one calendar month back), then each earlier month of the
current year by name, then each earlier year. A message from a previous year is always in its
year's group, even when it is only a few weeks old (2 January shows December's mail under
"2025", not "Last month" — the web's rule, kept for parity). A future date (clock skew) is
"Last hour". With `oldest` first the groups run in reverse. The week starts on the Mac's first
weekday (System Settings ▸ General ▸ Language & Region), not the Nextcloud locale's
(ADR-0111). Early in the week This week is empty and not shown: on its first day yesterday
belongs to the previous week, and on its second day yesterday is the first day.

**Row adornments**, below the subject line, only when they apply and never in compact mode:

- **Tags** — one chip per tag, tinted with the tag's colour; `$label1` (Important, shown as
  a glyph) and the web client's hidden system labels are not shown, nor `$follow_up` inside
  Priority inbox, which has its own section.
- **Attachments** — up to three chips with the file name, then "+N", from the mirrored
  attachment rows; before a body is mirrored the clip glyph alone.
- **Preview** — the server's AI summary (`message.summary`, else a cached `threadSummary`
  server result), marked "AI summary", else the preview text.
- **Drafts** — the subject reads "Draft: …".
- **Important** gets its own glyph beside starred, answered and attachment.

**Hover.** Pointing at a row shows quick actions on its trailing edge: Reply, Star, Mark
read/unread, Archive, Delete, and a "…" menu (the right-click menu plus Open in New Window).
They act on that row only (WS-31's actions). Reply follows the message pane's primary
button: "Follow up" on a follow-up, Reply all (with a second "Reply to sender only") when To
plus Cc hold more than one address, else Reply; it opens the composer without selecting the
row (nextcloud/mail#13310).

**Multi-select.** With two or more selected, a header above the list reads "N selected" with
Mark read, Mark unread, Star, Archive, Delete and Clear selection. `⌘A` selects every loaded
row of every section.

**Drag.** Rows drag as `com.nextcloud.mail.message-drag` (`MessageDragPayload`: the dragged
selection, or the row alone when it is not selected) onto sidebar mailboxes (WS-28). A
selection spanning mailboxes drags only the rows sharing the dragged row's mailbox.

**Open in New Window.** Context and "…" menu item: a message window
(`WindowGroup(id: "message", for: Int64.self)`) showing that message alone.

## Message view v2 (WS-30)

Parity with the web client's §5 (checklist rows 5.1–5.8, 5.10, 5.12), except calendar
(WS-34) and the contact card itself (WS-26, embedded here). Everything below reads the
mirror; the only things that reach the network are queue rows, `ServerResultFetcher.request`
and the one-shot `MessageExporter`, none of which hands a response to a view.

**Thread mode.** The detail column shows the whole conversation in one column, oldest first
unless "Thread message order" says newest first
([ADR-0115](../decisions/0115-thread-order-reorders-rows-not-expansion.md)):

```
[ Thread summary — NCNoteCard .info ]            ≥ 3 messages, summaries not known-off
Subject                                          thread subject, "No subject" fallback
● Michel   Re: lunch preview…          Mon 9:12  collapsed envelope (NCListItem)
● Michel   Encrypted message           Mon 9:40  collapsed, PGP/S-MIME encrypted
┌ Lorelai <lorelai@…>  [AI content] [🔒 Signed]  Tue 14:22  [Reply all] [Forward] [⋯]
│ to (RecipientBubble ×3)  +2                    WS-26 bubbles, contact card on click
│ [banners — see below, in this order]
│ body (one WKWebView, fixed frame, scrolls inside)
│ 📎 chips… [Save all to Files] [Download zip]
│ [Reply all ▾]  [smart reply] [smart reply]  "Suggested replies are using AI"
└
● Sookie   Re: lunch…                          Wed 8:01  collapsed envelope
```

- Opening a message expands it and collapses the rest; clicking a collapsed envelope expands
  it in place (it does not change the list selection) and collapses the previous one —
  **one expanded message at a time**, so one web view
  ([ADR-0085](../decisions/0085-thread-mode-expands-one-message-at-a-time.md)). Clicking the
  expanded header collapses it, except in a single-message thread. Selecting another thread
  resets expansion. Expanding an unread message marks it read through the same
  mark-as-read delay as opening it from the list.
- Newest first reverses the envelopes and the whole-thread printout only: the selected
  message is still the expanded one wherever it lands, and the subject line is still the
  conversation's first message's.
- Collapsed envelope: avatar, sender (semibold when unread), preview text or "Encrypted
  message", the per-message subject when it differs from the thread subject ignoring
  `Re:`/`Fwd:`/`Fw:`, the "Contains AI content" chip, date with the full date as tooltip.
- Every message, collapsed or expanded, starts with its mailbox's icon (the sidebar's
  glyph), the mailbox name (translated for special folders) as tooltip and VoiceOver label
  (nextcloud/mail#13486, [ADR-0117](../decisions/0117-the-thread-mailbox-icon-shows-on-every-message.md)).
- The rows above and below the expanded message each scroll inside a capped band, so a
  200-message thread costs 200 rows and one web view.

**Header of the expanded message.** Sender as a `RecipientBubble` (WS-26; click opens
`ContactCardPopover`), recipients as bubbles collapsed past three, date. Chips, only when
they apply: **Contains AI content** (`hasAiGeneratedHeader`); S/MIME: **Encrypted &
verified** / **Signature verified** (`.success`) or **Signature unverified** (`.error`); no
chip for unsigned mail. Action bar: **Reply** (or **Reply all** when there is more than one
recipient, with "Reply to sender only" in the menu), **Forward**, and the **⋯** menu:

| Menu item | Behaviour |
| --- | --- |
| Reply to sender only | `openComposer(.reply(mode: .sender))` |
| Forward as attachment / Edit as new | `openComposer(.forward(asAttachment: true))` / `.editAsNew` |
| Star / Unstar, Mark as important / unimportant, Mark as unread / read | queued `setFlags` on this message — "Mark as …" as in the Message menu |
| Translate | the translation sheet — only when the login's `llmTranslationEnabled` is not false |
| Copy direct link | `ncmail://open/<Message-ID>` on the pasteboard, label "Link copied" for 2 s; disabled with "Message ID is missing" when there is none |
| View source | a sheet "Message source", monospaced, selectable; pending until the `messageSource` row lands, offline shows the cached row or "Not downloaded yet" |
| Print message | this message only |
| Download message | save panel → `.eml` through `MessageExporter` |
| Save message to Files | WS-33 `FilesPicker(.folder)` → queued `saveToFiles(attachmentId: nil)` |
| Always show images from {domain} | queued `trustDomain`; shows images now |
| Unsubscribe | the unsubscribe confirmation, when the message offers one |

**Banners**, between header and body, each only when it applies:

1. **Phishing** — `NCNoteCard(.error)` "This email might be a phishing attempt" when
   `phishingJSON.warning` is true, listing the message of every check whose `isPhishing` is
   true; "Show suspicious links" discloses each link check's `href` vs text pairs.
2. **S/MIME unverified** — `NCNoteCard(.error)` "This message has an invalid signature. The
   sender might be impersonating someone!" when signed and `signatureIsValid == false`.
3. **PGP** — `NCNoteCard(.info)` with exactly "This message is encrypted with PGP and can't be
   read in this app." and no body, no decrypt path (ADR-0064). PGP is the envelope's
   `encrypted` flag on a message that S/MIME did not decrypt, or a plain body that is an
   inline `-----BEGIN PGP MESSAGE-----` block. Printing a PGP message prints the header only.
4. **Read receipt** — `dispositionNotificationTo` set and `$mdnsent` not:
   "The sender of this message has asked to be notified when you read this message." with
   **Notify the sender** (queued `sendMDN`; the flag lands locally at once). Afterwards
   "You sent a read confirmation to the sender of this message."
5. **Follow-up** — the message carries `$follow_up`: "You've sent this message on {date}"
   with **Disable reminder** (queued `unsetTag $follow_up`). Hidden once the `followUp`
   server result says it was answered. The primary reply button reads **Follow up** and opens
   `.reply(mode: .followUp)`; no smart replies.
6. **Unsubscribe** — a **Unsubscribe** button when there is a List-Unsubscribe URL or mailto
   and DKIM is not known bad (`dkimValid != false`; the web requires `true`, which the mirror
   never knows because DKIM verification is a separate call). The confirmation reads
   "Unsubscribing will stop all messages from the mailing list {sender}". One-click (RFC 8058)
   → queued `unsubscribe`, "Unsubscribe request sent"; a plain URL opens in the browser; a
   mailto opens the composer (`.new(mailto:)`).
7. **Remote content** — v1's bar, plus **Always show images from {domain}**.
8. **Translation** — `NCNoteCard(.info)` "Translate this message to {language}" with
   **Translate**, when translation is not known-off, the plain body is ≥ 60 characters and the
   on-device language recogniser says it is not the UI language.

**Translation sheet.** From ("Detect language" or a language) and To (defaults to the UI
language) pickers built from `Locale`; changing either clears the result. **Translate**
requests the `translation` row and shows "Translating…" until it lands. Ready: the source and
the translation side by side as plain text (an HTML body's translation is shown as text, never
rendered — it did not come through the server's purifier), "This translation is generated
using AI and may contain inaccuracies", **Copy translated text** ("Translation copied to
clipboard"). Failed: "The message could not be translated". Empty: same. Not mirrored yet:
"Please wait for the message to load".

**Reply area** under the body: the primary button (**Reply all** / **Reply** / **Follow up**),
then up to three smart replies as `.secondary` buttons with "Suggested replies are using AI"
— only when free prompt is not known-off, the mailbox is not Trash or Junk and the message is
not a follow-up. Clicking one opens `.smartReply(messageId:text:)` (WS-27 adds the AI
disclaimer and "Mark as AI generated"). Pending shows nothing; failed or empty shows nothing
(the web's fetch failure is silent too).

**Thread summary.** For a conversation of three or more messages and summaries not
known-off: an `NCNoteCard(.info)` titled "Thread summary" over the subject, "Summarizing
thread…" while the row is pending, the summary when ready, nothing when empty or failed. The
count is the web's (`Thread.vue`): every mailbox of the account but Trash and Junk — the
reader's replies in Sent count — or only the open mailbox when that is Trash or Junk; so two
Inbox messages and a reply in Sent show the card although the pane lists two.

**Attachments.** Each chip previews in Quick Look (every type Quick Look can show, not only
images; a file not mirrored is downloaded to a temporary file by `MessageExporter` first).
Its context menu: **Download** (save panel → `MessageExporter`), **Save to Files** (picker →
queued `saveToFiles`). With more than one attachment: **Save all to Files** (one queued
`saveToFiles` per attachment) and **Download zip** (save panel → `.attachmentsZip`). Past six
chips the rest collapse behind "View {n} more attachments" / "View fewer attachments".
Embedded messages read "Embedded message".

**Printing.** `⌘P` prints the whole thread, collapsed messages included, from the mirror:
each message's escaped header then its body, separated by a rule, in one offscreen web view.
A message whose body is not mirrored prints its header and "This message has not been
downloaded yet."; a PGP message prints its header only. **Print message** in the ⋯ menu
prints only that message. A second `⌘P` while a print is up is ignored. Each header ends,
after the date, with `Attachments (N): a.pdf, b.xlsx` (`Attachment (1): …` for one) — the
non-inline attachments the message view lists, a nameless one as "Unnamed" — and has no
such line when there are none.

## Calendar in the message view (WS-34)

Parity with the web client's §5.9 (`Imip.vue`, `Itinerary.vue`, `EventModal.vue`,
`TaskModal.vue`, the attachment's "Import into calendar"). `MessageCalendarCards` sits under
the banners of the expanded message; the ⋯ menu gains **Create task** right after "Edit as new
message", as on the web, and with it **Create event** and **Reply with meeting**, which open the event
editor since [WS-56](#from-a-message-to-an-event). Everything reads the mirror — the
body row's `schedulingJSON` and attachments, the login's `calendar` rows, the account's
`imipCreate`, the login's account and alias addresses, and the `itinerary`/`eventData`
server results — and every write is queued by `queue.calendar`, so answering, importing and
creating work offline and say so ("Your answer will be sent to the organizer.").

**Calendar choices.** "Save to" and "Import into" offer writable calendars that take
events, preselecting the schedule-default calendar; "Create task" offers writable calendars
that take tasks. Calendars are listed by name in mirror order.

**iMIP card** — one per iMIP object in the message, an `NCNoteCard` with the event's title,
time (in the reader's zone; an all-day event by date), location, organiser, attendee count
and description; buttons sit beside the card, not in it.

| Method / situation | Card title | Below the card |
| --- | --- | --- |
| REQUEST, the user is an attendee, no answer, ahead | {address} has been invited to this event (the address as the invitation spells it) | **Accept** · Maybe · Decline · More options / Fewer options |
| REQUEST, no ORGANIZER/ATTENDEE matches an account or alias address, the organiser allows forwarding (no `X-NC-INVITATION-FORWARDING:FALSE`), no answer, ahead | You are not on the guest list. Your response is mailed to the organizer, whose calendar decides whether to add you. | **Accept** · Maybe · Decline · More options / Fewer options |
| REQUEST, answered on the event in the calendar or in the attached copy | You accepted / answered “Maybe” to / declined this invitation (else "You already reacted to this invitation") | Change answer |
| REQUEST, dates behind us (a series: its `UNTIL`) | The attendee or not-on-the-guest-list title above | "This message has an attached invitation but the invitation dates are in the past" |
| REQUEST, no ORGANIZER/ATTENDEE matches an account or alias address and the organiser forbids forwarding | Calendar event | "…does not contain a participant that matches any configured mail account address" |
| REPLY from one attendee | {name} accepted / answered “Maybe” to / declined / reacted to your invitation | — |
| REPLY with zero or several attendees | This event was updated | — |
| CANCEL | This event was cancelled (error card) | — |

**More options** opens, and **Fewer options** closes again, three things. First, "Save to":
a picker when more than one calendar can take events, the calendar's name when only one can.
When the account's "create tentative appointments" `imipCreate` is on, a caption takes its
place: the server puts the event in the default calendar itself, so the answer has to update
that copy. Second, a **Send a reply to the organizer** switch, on for each new card. Third, a
**Comment** field, shown only while the switch is on. The answer is the attached object
without METHOD, with PARTSTAT on the user's own ATTENDEE line in every VEVENT, RSVP cleared,
and the comment as `X-RESPONSE-COMMENT` and COMMENT. A user the invitation does not list is
first added to every VEVENT as `ATTENDEE;CN=<account name>:mailto:<account address>`, using
the account the message arrived in
([ADR-0123](../decisions/0123-an-uninvited-recipient-answers-as-the-receiving-account.md)).
Nextcloud's scheduling sends the organiser the REPLY. With the switch off, the put goes out
with `Schedule-Reply: F`, carries no comment, and the pane says "Your answer will be saved to
your calendar." When the calendar already holds the UID, the answer goes onto that event
([ADR-0199](../decisions/0199-an-answer-goes-onto-the-event-the-calendar-has.md)). What the card says
once the event is in a calendar, was changed or was answered elsewhere is in
[Calendar in mail](#invitation-card).

**Itinerary cards** — the `itinerary` server result for the message (kept 30 days), one card
per reservation, de-duplicated by UID: flights ("Flight LH123 from TXL to MUC", times,
reservation number), trains (by times, or by travel day as an all-day event), events (start,
two hours when there is no end, place and GEO). Other types read "Itinerary for {type} is not
supported yet". **Import into calendar** is a menu of calendars; afterwards it reads
"Imported into {calendar}". The UID is the web's `md5(messageId + …)`, so importing again
— here or from the web — updates the same event.

**`.ics` attachments** — one row per calendar attachment (`isCalendarEvent`, a calendar MIME
type, or `.ics`), not shown when the message carries an iMIP object: name and **Import into
calendar**. The file is split into one object per UID with its VTIMEZONEs, as the web does;
the bytes come from the mirror or the one-shot exporter.

**Create task** (sheet): Title, Task list, All day (on), optional Start and Due, Note. A
VTODO with CREATED, DESCRIPTION, DTSTART/DUE and `X-OC-HIDESUBTASKS:0`. With no task list
the sheet says "No task lists". "Task created".

Failures show one sentence under the cards ("That calendar is read-only.", "The file is not
a calendar file this app can read.", "Could not save to the calendar.").

## Files picker and Files actions (WS-33)

Everything that touches Nextcloud Files goes through one sheet and one engine
(`FilesListingSync`, one per login). The sheet reads `filesListing` rows and never the
network (ADR-0067).

```
┌ Choose files ─────────────────────────────────────────┐
│ ‹  Home › Documents › Invoices            [All ▾] ⟳   │
│ ─────────────────────────────────────────────────────│
│ 📁 2025                                     12 Sep    │
│ ☑ 📄 receipt-0412.pdf            39 KB     29 Sep     │
│ ☐ 🖼 scan.png                    1.2 MB    30 Sep     │
│ ─────────────────────────────────────────────────────│
│ ⚠ Offline — showing the listing from 10:42.           │
│                              [Cancel]  [Choose (1)]   │
└───────────────────────────────────────────────────────┘
```

- **Opening / navigating.** Every folder shown asks the engine for its listing
  (`request(path:)`); the list renders the cached row at once. With no row yet the
  sheet shows a spinner ("Loading…"); a `failed` row with nothing cached shows "Could
  not load this folder" with Try Again. A listing younger than 60 s is not re-fetched;
  the ⟳ button forces one.
- **Breadcrumbs.** "Home" then one crumb per folder; any crumb navigates. The back
  chevron goes to the parent. Double-click, Return or **Open Folder** opens the selected folder.
- **Filter by type.** Popup: All, Images, Documents, Audio & video. Folders always show.
  Images = png/jpeg/gif/bmp/webp (the Insert image set).
- **Multi-select.** In `.files(multiple: true)` ⌘/⇧-click selects several files; the
  primary button reads "Choose (n)". In file mode a folder can be selected, to open it from
  the keyboard, but never chosen: next to files it is left out, and the sheet says so.
- **Choose a folder mode** (`.folder`): files are listed dimmed, unselectable; the primary
  button "Choose ‹folder name›" returns the folder being shown (or the selected subfolder).
- **Offline.** Nothing is requested; the cached listing stays and a footer note reads
  "Offline — showing the listing from ‹time›." With no cache: "Offline — this folder has
  not been loaded yet."
- **Actions** (entry points belong to WS-27 composer and WS-30 message view):
  - *Attach from Files* — each chosen file becomes a `draftAttachment` row of kind
    `cloud` (`{"type":"cloud","fileName":path}`); the server copies it at send time.
    Works offline from the cache (the row is local).
  - *Insert image from Files* — filter preset to Images, single selection. Larger than
    10 MB or another type: alert "The selected image is too large to embed." / "Only PNG,
    JPEG, GIF, BMP and WebP images can be embedded." The engine downloads the bytes, the
    editor embeds a `data:` URL. Online-only.
  - *Add share link* — creates a public link (files_sharing OCS, `shareType` 3) per chosen
    file and inserts its URL at the caret. Online-only; offline shows "Share links need a
    connection."
  - *Save attachment / all attachments / message to Files* — folder mode, then one queued
    `saveToFiles` per attachment (or one with no attachment id for the message `.eml`).
    Works offline; the queue sends it later.

## Composer and outbox (WS-27)

The compose window (§6) and the Outbox list (§4.9). The composer writes the local `draft`
row and hands it to `OutboxSender` (ADR-0066, ADR-0083); it never makes a request itself.

```
┌ Reply — Quarterly numbers ──────────────────────── [📎▾] [ … ] [Send ▾] ┐
│ From  Me <me@example.com> ▾                                             │
│   To  (Alice ×) (Bob ×) type here…                         [Cc/Bcc]     │
│   Cc  (Carol ×)                                                          │
│ Subject Re: Quarterly numbers                                            │
├──────────────────────────────────────────────────────────────────────────┤
│ [ editor toolbar ]                                                       │
│ what the user writes                                                     │
│ signature (read-only, follows From)                                      │
│ [Hide quoted text]                               [Edit quoted text]      │
│ "Alice" alice@example.com – 4 October 2026 at 09:12                      │
│ ▌ original, sanitised server HTML, read-only (message web view)          │
├──────────────────────────────────────────────────────────────────────────┤
│ (📎 q3.pdf · 100 KB ×) (☁ report.ods ×) (✉ thread.eml ×)                 │
├──────────────────────────────────────────────────────────────────────────┤
│ Draft saved                                   Send later 5 Oct, 09:00    │
└──────────────────────────────────────────────────────────────────────────┘
```

**Windows.** `WindowGroup(id: "composer", for: ComposeRequest.self)`. One window per
request value: opening a request a window already shows brings that window forward (so a
second Reply to the same message, or a second click on the same draft, never forks the
draft). The web client's minimise is the window's minimise, its maximise the window's zoom.
Title: the subject, else "New message" / "Reply" / "Forward" / "Draft" / "Edit message"; the
kind is the subtitle once there is a subject.

**Routing** (`ComposeSeedBuilder`): `.new` (account named, else the mailbox on screen, else
the first; `mailto:` prefills To/Cc/Bcc/Subject/Body, named addresses kept, an HTML body
opens rich), `.reply` (§6.1 rules: Reply-To honoured except on mailing lists — a message
carrying an unsubscribe header is treated as one; my own sent message → its recipients;
reply-all drops my addresses and keeps Cc; self-sent → me), `.followUp` (the original
recipients), `.forward` (every attachment, inline included, as `message-attachment`
payloads; the forwarded-message header and original under the editor), `.forward(asAttachment:)`
(one `<subject>.eml` per message), `.editAsNew` ("Attachments were not copied. Please add
them manually."), `.draft` (the mirrored Drafts message; `replacesMessageId` makes the
server expunge that copy on first save), `.outbox` (see Outbox), `.smartReply` (text in the
body, "Mark as AI generated" on) and `.shared` (the Share extension's app-group inbox item,
format in `SharedInbox.swift`). Subjects get "Re:"/"Fwd:" unless they already start with a
reply/forward prefix in any of the listed languages (AW:, SV:, WG:, TR:, 回复:, …).

**Draft lifecycle.** A blank new message is not a draft until something changes. Every
change is written to the row within 0.4 s and `saveDraft` is called; the server hears 5 s
after the last edit. Status line: "Saving draft …" / "Draft saved" / "Error saving draft"
with "Save draft" (outbox edits say "message"). ⌘S saves now (WS-31's menu item). Closing
the window writes and calls `closeDraft` (offline: filed on reconnect). "… ▸ Discard &
close draft" asks once, then `discardDraft`. A restored window resumes its own row
(`@SceneStorage`), never a second draft.

**Fields.** From lists every account and alias as "Name <email>"; changing it replaces the
signature, switches to rich text when the new signature has an image, and turns S/MIME off
with a notice when the new identity has no certificate. Another account also brings its
"Place signature above quoted text", and turns a plain message rich when its writing mode is
rich; a rich message is never turned plain by From. To/Cc/Bcc are chip fields over
WS-26's `RecipientSuggestionProvider` (local first, server rows merged as they land):
Enter/blur/`,`/`;` turn valid text into chips, invalid text stays to be fixed, pasted lists
become several chips with names, duplicates are refused case-insensitively, ⌫ in an empty
field removes the last chip, more than three chips collapse to "+N" while unfocused. Cc/Bcc
rows show when toggled or prefilled. With `internal-addresses` configured, external chips
are red. Chip tooltip = address. New message focuses To, everything else the body.

**Signature and quote (§6.6).** The signature is not in the editor: it is shown read-only and
follows From, so changing identity replaces it exactly. In rich mode it is drawn as it is
sent, formatted and with its embedded images, in the message web view with remote images
blocked; plain mode shows the text under "-- ", which only plain mode adds and never twice. In
the plain-text part a table is one line per row with a space between cells. A stored signature
with no visible text and no image counts as none. The quote is the server's sanitised HTML in
`<blockquote type="cite">` under a `"Name" email – <date>` header (plain: "> " lines), drawn
the same way. A plain-text original is quoted in a rich message as escaped text with its line
breaks. "Edit quoted text" imports the quote into the editor (lossy, ADR-0065).

The signature, the quote and the editor are drawn in the order they are sent, which follows the
account's "Place signature above quoted text" and the `reply-mode` preference: with Top the
quote is under the editor and the signature above or below it; with Bottom the order is quote,
editor, signature.

The draft row keeps the three apart, so a restored composer is the same composer
([ADR-0131](../decisions/0131-draft-rows-keep-the-signature-and-quote-apart.md)); opening one
does not rewrite it. Outbox edits, Edit as new and server drafts have their signature block and
quote taken out of the body on opening. When the body has no signature block, none is added,
also not by changing From: its signature, if any, is ordinary text and would be doubled.

**Attachments (§6.7).** Paperclip menu: Upload attachment (open panel, multiple), Add
attachment from Files, Add share link from Files (WS-33's picker; the link goes in at the
caret). Drop onto the window, or paste/drop onto the editor, attaches — never inline. Chips
show name and size, a cloud for Files, an envelope for a forwarded message; × removes.
More than three get a collapsible "{count} attachments (total size)" header. Local files
are staged under Application Support and uploaded by the engine before the send.

**Warnings.** Inline: empty To with Cc/Bcc ("Messages with no 'To' recipients may be
rejected…"), replying to noreply@/no-reply@. Before send (one dialog, "Send anyway" skips
both): no subject; an attachment keyword ("attachment", "attached", and translations) in
the user's own text — before the first `>` or `--` line — with nothing attached. Send is
disabled with no recipient.

**"…" menu.** Smart picker (search sheet over the server-result engine's
`smartPickerResult` rows), Text blocks (own + shared, select → Insert; plain mode inserts
text), Insert image from Files (rich mode, WS-33's picker and size/type rules), Request a
read receipt, Mark as AI generated, Sign / Encrypt with S/MIME (enabled
only when the identity's certificate can), Save draft, Discard & close draft. Mailvelope is
excluded (ADR-0064).

**Sending (§6.8, §6.9).** Next to Send, the Send options menu has Send now,
Tomorrow morning 09:00, Tomorrow afternoon 14:00, Monday morning 09:00 (next week's on a
Monday) and Custom (graphical picker, default now + 1 h on a 5-minute step, nothing before
today). A chosen time shows as "Send later <date>" on the status line. Send hides the window
— it is not closed — and the main window shows "Sending “subject”… [Undo]" for the 10 s undo
window (immediate sends only; scheduled ones go straight to the Outbox). After it the button
goes, even while the send is still under way. Undo brings the
window back as "Edit message"; a failure brings it back with the reason and the banner says
"Could not send message “subject” [Edit]"; success shows "Message “subject” sent" and closes the window. Offline,
the send waits in the row and goes out on reconnect.

**Quit.** ⌘Q with composers holding unsent content asks: Save to Drafts (each is closed into
Drafts), Keep Editing, or Discard. A composer whose send is under way is not asked about.

### Outbox (§4.9)

`Outbox` in the sidebar shows `outboxMessage` rows across accounts, soonest first: avatar,
To+Cc+Bcc as a localized list, subject or "No subject", and the detail line — relative send
time, "Could not copy to "Sent" folder" (status 11), "Mail server error" (10) or "Message
could not be sent". Empty: "No messages in this folder — Pending or not sent messages will
show up here"; a failed observation: "Could not open outbox". Double-click (or "Edit
message") opens the composer; Sent-copy failures do not open. Context menu: Send now (not on
Sent-copy failures), Copy to "Sent" Folder (only on them, and not when the account's "Save a
copy of sent messages" is off — the server would drop the message uncopied), Delete, with "Message sent" /
"Could not send message", "Message copied…" / error, "Message deleted" / "Could not delete
message" at the bottom of the list. A success clears itself after 4 s; a failure stays until it
is dismissed, with Try again or Edit.

Editing an outbox entry converts it to a local draft at open time (Main's WS-27 decision):
the entry is cancelled straight away, which pauses its schedule; with attachments the
cancel waits for the draft's first server save, which re-links the uploads to the new
message. Closing without sending re-schedules the draft at its original time when that is
still in the future (restoring the send time, as the web does); otherwise it is filed in
Drafts.

## Account settings (WS-39)

§8 of the web client's checklist, per account. Hosted by the Settings window's **Accounts**
tab (WS-38 owns the tab, its sidebar and the account header; layout under "App settings
(WS-38)"): the tab's sidebar lists each account's **pages**, and selecting one shows
`AccountSettingsView(accountId:group:)`, which renders that one page as a grouped `Form` that
scrolls on its own. The sidebar's *Account settings…* and the "cannot connect" row open the
Settings window on that account (`SettingsTab.preferredAccountID`). Opening Settings re-reads
server state (`.settingsOpened`), so every section shows the mirror first and fresher rows a
moment later.

**Pages.** The sixteen §8 sections are grouped into nine pages (`AccountSettingsGroup`), in
this order; a page lists only the sections visible for the account (table below), and a page
with none is not listed. Each section is on exactly one page.

| Page | Sections |
| --- | --- |
| General | Aliases, Alias certificates, Writing mode, Classification, Calendar |
| Signature | Signature |
| Folders | Default folders, Automatic trash deletion, Folder search |
| Autoresponder | Autoresponder |
| Filters | Filters |
| Quick actions | Quick actions |
| Mail server | Mail server |
| Sieve | Sieve server, Sieve script |
| Delegation | Delegation |

Sections with sheets or dialogs (Signature, Autoresponder, Filters, Quick actions, Mail
server, Delegation) each have a page to themselves. Links between sections move the page:
Aliases' *Edit* opens Mail server, the Sieve hint card's *Go to Sieve settings* opens Sieve.
Switching to an account that lacks the page shown (a delegated account has no Mail server
or Delegation) shows General.

Every section reads the store. Writes go one of two ways (ADR-0068):

- **Queued** (offline-safe, applied locally at once): writing mode, signatures, the six
  default folders and the sent-copy switch, trash retention, body search, classification,
  calendar, aliases, quick actions. No toast, as the web; a refused replay surfaces later in the status footer.
- **Commands** (online only, spinner on the button, inline error under it — "Oh Snap!
  {message}" with the server's text): alias certificate, autoresponder, mail server,
  connection test, Sieve server, Sieve script, filters, delegation.

**Section visibility.**

| Section | Shown |
| --- | --- |
| Aliases, Alias certificates, Writing mode, Signature, Default folders, Automatic trash deletion, Folder search, Autoresponder, Classification, Quick actions | always |
| Calendar | when the server's account payload carries `imipCreate` (Mail on NC ≥ 33) |
| Filters | always: the list when Sieve is on, otherwise the hint card |
| Mail server | not delegated; provisioned → locked; a JMAP account's shows its JMAP server instead of IMAP and SMTP |
| Sieve server | provisioned → locked (also for a JMAP account, as on the web: ManageSieve is its own server) |
| Sieve script | Sieve on |
| Delegation | not delegated, not provisioned |

A **locked** section (provisioned account, `provisioningId != nil`) keeps its title and shows
only: "This account is managed by your administrator. Its server settings come from the
provisioning configuration and cannot be changed here." Nothing else is editable there.

**Aliases (§8.1).** First row is the primary identity, "**Name** <email>", not deletable;
for an unprovisioned account its *Edit* button opens the Mail server page. Each alias row: name and
address, *Rename alias* (inline name + email fields, *Update alias*; the email field is
disabled for a provisioned alias), *Delete alias* (hidden for provisioned aliases). *Add
alias* (not on a provisioned account): Name (prefilled with the account name) + Email, both
required, *Create alias* / *Cancel*. All queued: a created alias shows at once under a
placeholder id (ADR-0081) and may be renamed or deleted before it reaches the server.

**Alias certificates (§8.2).** *Select an alias* (primary + aliases) → certificate pop-up
"{commonName} - Valid until {date}" plus "No certificate", filtered to certificates with a
private key, the identity's email, still valid tomorrow, and able to sign and encrypt.
*Update Certificate* disabled until a choice differs from the current link; outcome inline:
"Certificate updated" / "Could not update certificate". An unverified chain shows the
warning "The selected certificate is not trusted by the server. Recipients might not be able
to verify your signature."

**Writing mode (§8.3).** Radio Plain text / Rich text, saves on change (`editorMode`
`plaintext`/`richtext`); the radio follows the store, so a refused patch rolls back with it.

**Signature (§8.3).** Switch "Place signature above quoted text" (queued patch). Identity
pop-up when the account has ≥ 1 alias. The editor is the composer's (`ComposerEditor`):
plain when the writing mode is plain and the loaded signature has no image or formatting,
otherwise rich. It always saves HTML, as the web client does.
The box is modest, like the web's: at most 520 pt wide (centred), 180–220 pt tall with the
text scrolling inside, and its full toolbar scrolls sideways rather than widening the
Settings window.
Warnings (note cards, live with the content): over 2 MB — "This signature is larger than
2 MB, usually because an image is embedded in it. It is added to every message you send and
may slow down the editor."; images on a plain account — "This signature contains images. New
messages will use rich text, even though your writing mode is set to plain text." *Save
signature* (queued, enabled once something was edited) and *Delete* (only when one exists).
An emptied signature is saved as none, and an unedited one is never rewritten. Under the
box: "Signature saved" once the server has it, a line while a retry is waiting, or the
server's refusal with the text still in the editor. The editor reads and writes what the web's does:
tables with editable cells, remote images (a labelled box here, never fetched), any font,
size or colour value, nested lists (Tab and Shift-Tab), image alignment and size, `@` and
`/`, and *Insert image from Files*
([ADR-0133](../decisions/0133-the-signature-editor-speaks-the-web-editors-html.md)). A style
sheet, embedded media or nested quotes show a warning, and saving an edit asks first. When
the signature changes elsewhere an untouched editor follows it; unsaved text stays, with a
note. A pasted or dropped image is embedded, since a signature has no attachments
([ADR-0132](../decisions/0132-the-signature-editor-never-loses-text-silently.md)).

**Default folders (§8.3).** Six `InlineMailboxPicker`s — Drafts, Sent, Deleted (trash),
Archived, Snoozed, Junk — each saves on change as one `patchAccount` field. Under Sent, the
switch "Save a copy of sent messages" (`saveSentCopy`, queued, saves on change; web
nextcloud/mail#13997): shown only when the account payload carries `saveSentCopy`, the
account is not JMAP (`account.mailProtocol`) and it is not provisioned — the administrator's
provisioning sets it there (#14209), and the web hides it too (ADR-0121).

**Automatic trash deletion (§8.3).** "Days after which messages in Trash will automatically
be deleted:" number ≥ 0, saved 1 s after the last keystroke; 0 or empty disables it.

**Folder search, Classification, Calendar (§8.3, §8).** One switch each: "Enable mail body
search", "Enable mark as important classification", "Automatically create tentative
appointments in calendar"; each saves on change.

**Autoresponder (§8.4).** Without Sieve: the hint card (below). With Sieve: "The
autoresponder replies at most once every 4 days per sender." Radios Off / On / "Follow
system settings" (only when the login's `enableSystemOutOfOffice` is not false), the last
with *Edit absence settings* opening `/settings/user/availability` in the browser. Form:
First day; "Last day (optional)" checkbox (on → first day + 6, and moving the first day keeps
the gap); Subject with the hint "${subject} will be replaced with the subject of the message
you are responding to"; Message. Fields are disabled unless On. *Save autoresponder* is
enabled for Off and Follow system, and for On once first day, subject and message are set
and the last day is not before the first. Values are re-read from the store after save.

**Sieve server (§8.5).** Intro: "Sieve is a powerful language for writing filters for your
mailbox. You can manage the sieve scripts in Mail if your email service supports it. Sieve
is also required to use Autoresponder and Filters." Switch "Enable sieve filter" reveals Host
(defaults to the IMAP host), Security None / SSL/TLS / STARTTLS (default STARTTLS), Port
4190, Credentials "IMAP credentials" / "Custom" (User + Password). *Save sieve settings*.
After enabling, Autoresponder, Filters and Sieve script switch from the hint to their form.

**Sieve hint.** "Your mail server does not support Sieve or Sieve is not enabled. Autoresponder
and filters require it." with *Go to Sieve settings* selecting Sieve server.

**Sieve script (§8.5).** A monospaced 20-line editor (`TextEditor`), disabled until the
script row has arrived; *Save sieve script*. A 422 shows, under the editor, "Oh Snap! The
syntax seems to be incorrect: {server message}" — the parser's own line and column.

**Filters (§8.6).** "Hang tight while the filters load" until the Sieve row has its filters.
Rows: name and "Filter is active" / "Filter is not active"; click opens the editor sheet;
row *Delete filter* → "Delete mail filter {name}?" / "Are you sure to delete the mail
filter?" → inline "Filter deleted" / "Could not delete filter". *New filter* opens the editor
with: name "New filter", enabled, all conditions, one Subject + "is exactly" condition, one
Move into folder action, priority max + 10. The sheet does not close on an outside click;
its title is the filter's name.
Editor: Name; operator pop-up "If all the conditions are met" / "If any of the conditions
are met" / "Perform the actions on all incoming messages" (operator `true`, nextcloud/mail#13915,
offered on Mail 6.0 or newer; an operator the app does not know shows as its raw value and is kept); a help popover
("contains" matches part of the text, "matches" takes `*` and `?`); condition rows Subject /
Sender / Recipient × is exactly / contains / matches × values (comma-separated tokens); *Add
condition*. All and any need at least one condition (nextcloud/mail#13867): with none, Save is
disabled and an error note says "Add at least one condition." "All incoming messages" hides
the Conditions section without clearing it, so switching back restores the rows; Save then
sends `tests: []` (ADR-0120). Under it, a Move into folder action shows the warning "All
incoming messages will be moved out of your inbox." and a Stop action "Filters after this one
and the autoresponder will not run for any incoming message." Actions: Mark message as
(Answered, Deleted, Draft, Flagged, Seen), Add flag (text), Move into folder (`InlineMailboxPicker`; the server
wants the folder's path), Stop ("Stop ends all processing", always kept last); *Add action*
inserts before a Stop. Priority (required) and "Enable filter". *Save filter* → the whole
list goes up as one `saveFilters` command; "Filter saved" / "Could not save filter"; the
Sieve script refreshes with it. The web's "Redirect to" is not offered: the Mail 5.12 server
this was built against does not compile it into Sieve.

**Quick actions (§8.7).** Empty: "No quick actions yet." Rows with *Edit* / *Delete*
("Quick action deleted" / "Failed to delete quick action"). *Add quick action* / *Edit*
opens a sheet: Name; "Do the following actions" — the steps in order; *Add another action*
menu: Mark as spam, Tag, Remove tags (Mail 6.0 or newer), Move thread, Delete thread, Mark as read, Mark as unread, Mark as
important, Mark as favorite. **Terminal steps** (spam, move, delete) end the run, so: at most
one, always last; once present the menu offers only non-terminal steps and inserts them
before it; it cannot be moved. Reorder with ↑/↓ (never past the terminal step). Remove (✕)
takes effect on Save, unlike the web, so Cancel keeps the step. Tag step: tags except Important and the hidden system
tags; Move step: folders with the `i` right. *Save* disabled until a name, ≥ 1 step, and
every tag/folder chosen. All queued, including a new action's steps against its placeholder
id.

**Delegation (§8.8).** "Allow users to send, receive, and delete mail on your behalf" and
the delegate list. *Add delegate*: a search field (300 ms debounce, user sharees, excluding
yourself and existing delegates); *Delegate access* disabled until a user is picked; outcome
"Delegated access to {name}" / "Could not delegate access". Row ✕ *Revoke access* →
"Revoke access?" / "{user} will no longer be able to act on your behalf" → "Revoked access
for {name}" / "Could not revoke delegation".

**Mail server (§8).** IMAP and SMTP: host, port, security (None / SSL/TLS / STARTTLS), user,
password (blank keeps the stored one; no password fields on an OAuth account); prefilled from
the account. *Save* runs `updateMailServer` → "Mail server saved" or "Oh Snap! {message}";
the command re-reads the account after the PUT, whose answer is partial (server-findings 33).
A **JMAP account** (`account.mailProtocol == .jmap`) has no IMAP or SMTP group: one "JMAP"
group with *JMAP Server* (a host or an http(s) URL with optional port and session path,
written back as `imapHost`/`imapPort`/`imapSslMode` `yes`|`no`/`path`), *JMAP User* and
*JMAP Password*; the PUT sends `protocol: "jmap"` and no SMTP fields. The web hid the whole
section for JMAP in nextcloud/mail#14130 and showed this form instead in #14216; the client
follows the later state.
*Test connection* runs `testConnection` and shows "Connection successful" / "Could not
connect" from its `serverResult` row. An OAuth account gets a *Sign-in* section first: the
expiry line when `oauthNeedsReauth` is set, "This account signs in through its provider.
Reconnecting opens Nextcloud Mail on the web." and *Reconnect in browser*, which opens the
web client's start page (ADR-0124).

## Mail account setup (WS-40)

Parity with the web client's `AccountForm.vue` (checklist §1.1–§1.5). A sheet,
`AccountSetupSheet`, presented by `AddMailAccountButton(sessionId:)` — the "Add mail
account" control WS-38 places in Settings, one per login. Account creation, discovery and
the connection test are online-only `SettingsCommands` (ADR-0068); the sheet awaits only
outcomes and reads discovered values back from `serverResult` rows.

**Hidden** when the login's `allowNewAccounts` is `false`: the button disappears (and
reappears if the admin re-allows); a sheet already open shows only "To add a mail account,
please contact your administrator." nil — not yet discovered — counts as allowed; the
server's own refusal then arrives as "There was an error while setting up your account".

**Mode.** Segmented "Auto" / "Manual", Auto by default, disabled while running.

**Auto mode.** Name (focused), Mail address, Password, "Enable mark as important
classification" (default from `importanceClassificationDefault`, else on). An address that
fails the web client's regex shows "Please enter an email of the format name@example.com"
live. Connect is disabled until the address is valid and a password is entered — the
password becomes optional only when *both* Google and Microsoft OAuth URLs are known (the
web client's rule).

**Button label sequence** while running, on the Connect button itself:
"Looking up configuration" → "Testing authentication" (`createAccount`) → ["Awaiting user
consent" for OAuth] → "Loading account" (until the new account's mailboxes are mirrored, at
most 30 s). Every field is disabled and a spinner shows while it runs. Whatever discovery
found is written into the Manual fields, so switching to Manual after a failure shows it.

"Looking up configuration" is the **unified discovery** (Mail 6.0, `POST /api/discovery`,
`discover` command): IMAP and JMAP candidates, JMAP preferred. Only usable ones count — IMAP
with an SMTP server, JMAP that accepts a password. None usable: the first candidate goes
into the Manual fields, the form switches to Manual and shows "Configuration discovery
failed. Please use the manual settings". One: it is used. Both: the form is replaced by
"Setting up your account" with a radio choice — "JMAP" (badge "Recommended", hint "Newer
protocol with faster synchronization", preselected) and "IMAP" ("Widely supported, sends
mail through SMTP") — under "Your mail server supports more than one protocol. Choose how
to connect." and a *Continue* button. The web's per-step progress lines are not shown: the
stream is read whole into a `serverResult` row (ADR-0125). A refused create of a discovered
configuration (`connectFailed`) switches to Manual with it filled in.

On a **server before Mail 6.0** the discovery route answers 404 and the same run falls back
to the old lookups (ADR-0125): ISPDB for the address's domain; then MX; then ISPDB for the
first MX host's last two labels — the known `.co.uk` limitation is kept — then "Checking
mail host connectivity" (first MX host, ports 993/143/465/587 in parallel; IMAP needs 993,
SMTP 465 or 587). A mirrored account payload without `protocol` skips the discovery request.

**Manual mode.** IMAP group (Host, Security None / SSL/TLS / STARTTLS, Port, User,
Password) and the same for SMTP. Defaults IMAP 993 SSL/TLS, SMTP 587 STARTTLS. Picking a
security sets the port: IMAP none/STARTTLS → 143, SSL/TLS → 993; SMTP none/STARTTLS → 587,
SSL/TLS → 465. Entering Manual fills empty users with the address and empty passwords with
the Auto password. Editing IMAP host, user or password mirrors into SMTP until any SMTP
field is edited; from then on the two are independent. Save is disabled until every field
is filled; hosts are trimmed when sent.

Above the groups, a segmented "IMAP/SMTP" / "JMAP" choice ("Mail server protocol", label
hidden) unless the server is known to predate JMAP creation (ADR-0125); going back to Auto
resets it to IMAP/SMTP. **JMAP** replaces both groups with "JMAP Settings": *JMAP Server*
(placeholder "For example mail.example.com or https://mail.example.com/.well-known/jmap"; a
bare host is HTTPS on 443 and the server's default session path; anything that is not a host
or an http(s) URL shows "Enter a server name or an http(s) address"), *JMAP User*, *JMAP
Password*, and the classification switch. The create sends `protocol: "jmap"`, the endpoint
in the `imap*` fields (`imapSslMode` `yes`/`no`), `path` (omitted when empty), `authMethod`
`password` and no SMTP fields. Google/Microsoft detection does not apply to JMAP.

**Google / Microsoft.** `imap.gmail.com`/`smtp.gmail.com` and `outlook.office365.com` are
detected. Without the provider's OAuth URL on the login row a hint shows (Google: app
password; Microsoft: ask the admin) — also after Auto discovery found such a host. With it,
password fields are hidden and the button reads "Sign in with Google" / "Sign in with
Microsoft". Flow: create (authMethod `xoauth2`) → "Account created. Please follow the pop-up
instructions to link your Google account" → `startOAuth` → the URL (`_state_`, `_email_`
filled) opens in an `ASWebAuthenticationSession` window; completion is observed by polling
the connection test every 2 s for up to 10 min (ADR-0094). If the session cannot start, the
default browser opens instead and the same poll runs, with a Cancel button. Closing the
window, Cancel, or the 10 min limit → "Authorization pop-up closed" and the temporary
account is deleted (`deleteAccount`).

**OIDC (nextcloud/mail#13317).** Given the admin's OIDC providers, an address whose domain
(after the last `@`, any case) matches one is an OIDC account unless the servers are
Google's or Microsoft's: the provider's IMAP/SMTP host, port and security fill the Manual
fields with the address as both users as soon as the domain matches; the Auto password field
disappears and Auto needs no password; the note "This email domain uses single sign-on. You
will be redirected to your identity provider to grant access to your mail account." shows;
the button reads "Connect to {provider}" (its name, else its domain) in both modes. Auto
skips discovery. Then the Google flow above with "Account created. Please follow the pop-up
instructions to link your {provider} account" and the provider's `authorizeUrl` (`_state_`
filled). No server gives the app that list today (ADR-0124), so instead every address that
is not Google's or Microsoft's shows "Does your email domain use single sign-on? Add the
account in Nextcloud Mail on the web." with *Open in browser*, which opens the web client's
setup page; the account it creates mirrors like any other.

**Errors (§1.5)**, one line under the form, cleared by editing any field:
"IMAP/SMTP/JMAP username or password is wrong", "IMAP/SMTP/JMAP server is not reachable",
"IMAP/SMTP/JMAP server denied authentication", "IMAP/SMTP authentication error",
"IMAP/SMTP/JMAP connection failed" (also JMAP's `AUTHENTICATION`),
"Configuration discovery failed. Please use the manual settings",
"Configuration discovery temporarily not available. Please try again later." (any 429),
"Authorization pop-up closed", "Password required", "There was an error while setting up
your account" (anything else).

**Done.** The sheet closes and the sidebar selects the new account's inbox.


## App settings (WS-38)

Web client §7 (`AppSettingsMenu.vue`) mapped onto the `Settings` scene. It supersedes the
three-tab layout in [Settings](#settings) above; Storage keeps its panel unchanged. One
`TabView`, `Form` + `.formStyle(.grouped)` in every tab. Tabs, in order: **General,
Accounts, Appearance, Messages, Privacy, Security, Assistance, Context Chat, Shortcuts,
Storage, About**. Each tab header carries a macOS-conventional SF Symbol above its title
(`SettingsTab.symbol`, via `MailSymbol`); nothing inside the tabs gains icons.

**Which login.** Preferences are per Nextcloud login on the server but one window has one
setting, so a switch is read from the first login (lowest id) and written through the
queue's `setPreference` to **every** login, exactly as WS-29's list preferences do
(ADR-0088, reusing `MessageListPreferenceStore.write`). Lists that belong to one server —
trusted senders, internal addresses, text blocks, S/MIME certificates — show a
"Nextcloud account" picker above them when more than one login is signed in, and act on the
picked login ([ADR-0091](../decisions/0091-app-settings-scope.md)).

**Saving.** Switches and pickers apply immediately: the queue applies the row in the same
transaction, so the control reflects the mirrored value at once and offline changes drain
later. A failure to queue shows the web's message inline under the control ("Could not
update preference", "Could not remove trusted sender {sender}", "Could not remove internal
address {sender}", "Could not add internal address {address}"). S/MIME import and delete are
ADR-0068 commands: a spinner while running, the server's verdict after.

**General** — "Set as default mail app" button. It calls
`NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL,
toOpenURLsWithScheme: "mailto")`; the label reads "Default mail app" (disabled) whenever
`NSWorkspace.shared.urlForApplication(toOpen: mailto:)` resolves to this bundle, re-checked
when the tab appears, after the call completes, and when the app becomes active (the user
may change it in Mail.app's settings meanwhile). Then "Account settings": one row per mail
account (`{email}`, or `{email} (delegated)` for a delegated account); clicking a row opens
the Accounts tab on that account (`SettingsTab.preferredAccountID`). Then WS-40's
`AddMailAccountButton` ("Add mail account", presenting `AccountSetupSheet`) once per login,
captioned "{login} on {host}" when several logins are signed in; it hides itself while the
login's server disallows new accounts (`login.allowNewAccounts == false`). A declined
Launch Services prompt shows "Could not set this app as the default mail app.".

**Accounts** — a sidebar (220 pt, `List(selection:)`, so arrow keys move through it): one
section per mirrored account, headed by its address (`NCNavigationCaption`), listing that
account's settings pages (`NCNavigationItem`, see "Account settings (WS-39)"); under the
list, the same "Add mail account" buttons as General, captioned per login when several are
signed in. The selection is the account (`SettingsTab.preferredAccountID`, defaulting to the
first account) and the page (General by default, kept across accounts that have it). On the
right, a header for the selected account — avatar, name, address, "{status} · Last synced
{time}", then *Open Web Client* and *Sign Out* — above the selected page. *Sign Out* runs the
two-question flow (pending actions, then keep or remove local copies).

**Window size.** One size for every tab, set on the tab view: at least 780 × 520 pt, ideally
820 × 580. No tab sets its own minimum, so the window does not jump between tabs; each tab's
`Form` scrolls inside it.

**Appearance** — the web's §2.4 controls over the same preferences WS-29 reads
(`MessageListPreferenceStore`): "Show all messages in thread" (`layout-message-view`,
`threaded`/`singleton`, default off), "Sort favorites up", Layout (Vertical split /
Horizontal split / List), "Use compact mode", Sorting (Newest first / Oldest first),
"Thread message order" (Oldest first / Newest first; `thread-order`, default `oldest`,
nextcloud/mail#12510). The
local Threaded/Flat picker that lived in General moves here as "Group messages" ("Kept on
this Mac only."); it groups list rows and is not the server preference.

**Messages** — "Avatars from Gravatar and favicons" (`external-avatars`, default on),
"Search the body of messages in priority Inbox" (`search-priority-body`, default off),
"Mark messages as read" Immediately / After 3 seconds / After 30 seconds / Manually
(`auto-mark-as-read` = `0`/`3000`/`30000`/`-1`, default 3 s on the server; the reader's
local delay is written in the same action so opening a message follows it at once),
"Reply position" Top / Bottom (`reply-mode`), then **Text blocks**:

- List of own blocks with title and a one-line plain-text preview, a share glyph on blocks
  that have shares, Edit (pencil, "Edit {title}") and Delete (trash; asks "Delete text block?" / "The text block {title} will be
  permanently deleted." with Cancel / Delete first). Empty:
  "No text blocks available". Below, "Shared with me" with blocks others shared, opening a
  read-only view.
- "New text block" sheet: title field + `RichTextEditor` (with the composer's toolbar);
  Ok disabled until both are non-empty; Cancel discards. Queued as `createTextBlock`.
- Edit sheet: the same fields plus **Shares** — a search field over the server's sharees
  (users then groups, excluding the signed-in user and existing sharees), the share list
  (users then groups) with a remove button each. Share/unshare are queued
  (`shareTextBlock`/`unshareTextBlock`) and show "Text block shared with {sharee}" / "Share
  deleted for {name}"; Ok queues `updateTextBlock`.

**Privacy** — "Data collection" (`collect-data`, default on, "Allow the app to collect and
process data locally to adapt to your preferences"). "Always show images"
(`always-show-external-images`, default off, "Load remote images in all messages without
asking. Senders can then track when you open their messages."): while on, every message
loads remote content with no blocked-content bar and no sender trusted (ADR-0114), and the
list below is hidden. "Always show images from": the
`trustedSender` rows, domain glyph for domains, person glyph for addresses, Remove on each
(queued `trustDomain`/`trustSender` with `trusted: false`). Empty: "No senders are trusted at
the moment."

**Security** — "Highlight external addresses" (`internal-addresses`, default off). The
internal-address list, domains first, Remove on each; "Add internal address" sheet with one
field: `@example.com` → domain `example.com`, `a@b` → address; Cancel / Add. Queued
`addInternalAddress`/`removeInternalAddress`. Then **S/MIME** → "Manage certificates…" sheet:

- Table Certificate name / E-mail address / Valid until, delete button per row asking
  "Delete certificate" / "The certificate {name} ({email}) will be deleted. Messages that
  require it can no longer be signed or decrypted." with Cancel / Delete first. Empty: "No certificate imported yet". Opening the sheet asks the server
  state mirror for a fresh pass (`settingsOpened`).
- "Import certificate": PKCS #12 (default) or PEM. PKCS #12: one `.p12`/`.pfx` file and a
  password field; PEM: a certificate file (`.crt`/`.pem`) and an optional private key
  (`.key`/`.pem`) with the hint that the key must not be passphrase protected. Import is
  disabled until a file is chosen; Back returns to the table.
- PKCS #12 is converted **on this Mac** (`SecPKCS12Import` in memory only, then
  `SecKeyCopyExternalRepresentation` / `SecCertificateCopyData` to PEM) and only the PEM
  reaches `SettingsCommands.importSMIME`. The password is used for the import call and
  dropped; it is never logged, stored or sent.
- Errors, verbatim from the web: "Failed to import the certificate. Please check the
  password." (wrong password / not PKCS #12), "The provided PKCS #12 certificate must contain
  at least one certificate and exactly one private key.", "Failed to import the certificate.
  Please make sure that the private key matches the certificate and is not protected by a
  passphrase." (any failed upload that carried a key — the web's rule; the server answers a
  mismatched key with a 500 like any other failure), "Failed to import the certificate"
  (otherwise). Success: "Certificate imported successfully". Mailvelope is excluded
  (ADR-0064).

**Assistance** — "Remind about messages that require a reply but received none"
(`follow-up-reminders`, default on). **Context Chat** — "Make mails available to Context
Chat" (`index-context-chat`, default on). Each control is enabled when at least one login's
server reports the feature (`llmFollowupAvailable`, `contextChatAvailable`); otherwise the
tab explains that the server does not offer it (ADR-0091: a tab that vanishes reads as a
bug in a native settings window).

**Shortcuts** — every command that can have a key (`ShortcutCommand`), in General, Messages and
Composer sections, each with its key as a button. Click, then press the new keys; Escape
cancels. A key that is already used or reserved is refused with the reason under the row.
Each row can remove its key or restore the default, and **Restore Defaults** resets all of them.
Help ▸ Keyboard Shortcuts stays a read-only list of the keys in use (ADR-0159).

**About** — app version, then "Acknowledgements": this build includes no CKEditor (the
native editor is `RichTextEditor`), so the web's GPLv2 CKEditor line is replaced by the
NextcloudUI and GRDB acknowledgements.

## Contacts (WS-35)

Browse, view and edit every contact of every signed-in login, offline included. Everything
here reads the mirror ([ADR-0069](../decisions/0069-contacts-same-database.md)); every write
is a queued operation that lands in the mirror at once and reaches the server when the
drainer runs. Address books, import/export, merge and batch actions are WS-36's; Teams are
WS-37's.

**Sidebar** ([ADR-0070](../decisions/0070-contacts-sidebar-section.md)), one section per login,
captioned "Contacts" (or "Contacts · *login*" when several logins are signed in), between the
accounts and the Outbox. Rows, each with its count: **All contacts**, **Favorites**, each
enabled address book except Recently contacted, the **contact groups** (every `CATEGORIES`
value of the login's cards, natural case-insensitive order), and **Recently contacted** while
the server's `contactsinteraction` book exists and is enabled. The Teams rows follow the
groups ([Teams, shared items and the organisation chart](#teams-shared-items-and-the-organisation-chart-ws-37)). The groups' menu, "Not grouped" and
"New group…" are in [Contact groups](#contact-groups-ws-64).

**List** (content column). People only — `KIND:group` cards are not listed, as in web
Contacts. Favourites first, then by the **sort setting**: web Contacts' `orderKey` (First name,
Last name, Phonetic first name, Phonetic last name, Display name — the default —, Last
modified), kept per Mac like the browser keeps it, in the toolbar's sort menu and under the
same key WS-36's Contacts settings row writes. The row's name follows the order as the web's
`Contact.displayName` does ("Kim, Lane" by last name), with the organisation under it, else the
first address, else the first number, as on the web; the address's avatar, and a star on
favourites. Ties keep a stable order; empty sort values go last; Last modified is newest first.
**Search** filters the scope by everything on the card ([ADR-0262](../decisions/0262-one-contact-search-table.md)):
names, addresses, organisation, numbers in any spelling, groups, title, notes, related people.
Rows can be dragged onto a group. **Multi-select** with ⌘/⇧-click; two or more selected show "*N* contacts selected"
in the detail column, where WS-36's batch actions go. Context menu: New message, Add to /
Remove from favorites, Delete. ⌫ deletes a single selected contact after a confirmation.
**New contact** (toolbar) opens an empty editor in the detail column; nothing is written until
Save.

**Detail and editor** (detail column): see
[The contact card and its editor](#the-contact-card-and-its-editor-ws-63).

**Photo.** Upload and From Nextcloud Files take a picture, then a square crop sheet (drag to move, or the
arrow keys and the position sliders; Zoom slider; Reset —
web Contacts' cropper is `aspectRatio: 1, dragMode: move`); the crop is scaled to at most
512 px like the web's, and saved as JPEG (`PHOTO;ENCODING=b;TYPE=JPEG` in 3.0, a `data:` URI in
4.0). Remove deletes PHOTO. Full size shows it in a sheet with Download…; Download writes the
bytes as stored. **Get picture from** lists web Contacts' `supportedSocial`: of the server's
supported networks (instagram, mastodon, tumblr, diaspora, xing, telegram, gravatar), those
the card has an `X-SOCIALPROFILE`/`IMPP` of that type for, plus Gravatar when it has an
address. It queues a `contactSocialAvatar`; the server fetches the picture and rewrites PHOTO,
and the pass the send wakes brings it in. The picture actions live on the card, not in edit
mode, and each saves at once.

**Favourites** are web Contacts' star — the `{http://nextcloud.com/ns}favorite` DAV property
on the card, not a vCard property
([ADR-0092](../decisions/0092-contact-favourites-are-a-dav-dead-property-refreshed-each-pass.md)).
The toggle flips the row at once and queues a `contactFavorite` (PROPPATCH); a star set in the
browser arrives with the next contacts pass.

**Read-only address books** (a share without write access): Edit, the star, Delete and the
picture actions other than Full size/Download are disabled, and the card says why — "*Book* is
shared read-only by *owner*, so its contacts cannot be edited." New contact never offers a
read-only book; with none writable it is disabled with "There is no address book you can add
contacts to."

**Offline.** All of the above works without a network: the list and card read the mirror, and
writes wait in the queue (a write refused because the login is signed out says "Sign in to
this account to edit contacts.").

## The contact card and its editor (WS-63)

Everything web Contacts shows and edits on one contact
([ADR-0152](../decisions/0152-contacts-parity-completion-scope.md)), read from the mirror and
saved through the queue, so all of it works offline but a picture from Nextcloud Files.

**Head.** An `NCProfileCard`: the card's own PHOTO, else the address's avatar; name; title ·
organisation; nicknames; address book. Under it:

```
   [New message][▾]  [Call][▾]  [☆]  [Edit]  [⋯]
   [View profile]  [Talk]  [Edit profile]          only those that apply
```

- **New message** writes to the preferred, else the first, address. With several addresses the
  menu beside it lists them all. **Call** is the same for numbers and hidden without one.
- **View profile** opens the card's Nextcloud profile (a social network of the type Nextcloud).
- **Talk** opens a conversation in the browser: only for an account of the server, that is a
  contact of the system address book, and only when the server has Talk
  ([ADR-0151](../decisions/0151-server-features-come-from-the-version-and-the-app-list.md)).
- **Edit profile**, on the user's own card in the system address book, opens the server's
  personal settings. That card has no "read-only" line: this button is where it is edited.

**What the card says**, one line each, the title and the type beside the value: Title,
Organization, then the fields in web Contacts' order (Phone, Email, Federated Cloud ID, Address,
Birthday, Website, Social network, Line manager, Place of birth, Anniversary, Date of death, Place
of death, Detailed name when it says more than the name, Nickname, phonetic names, Gender,
Pronouns, Instant messaging, Location, Spoken languages, Related contacts, Relationship to you,
Time zone), then **Groups**, **Notes** and **Other properties (*n*)**, the lines this app has no
place for, as written. Copy is in each value's context menu. VoiceOver hears title, type and value
as one. Below that come the meetings, the recent mail, the organisation and the shared items, and
last **Last modified**, from `REV`.

**Links.** A website opens when it is `http` or `https`; one without a scheme gets `https://`. A
social profile opens only with one of the two written out. Every other scheme is text: a shared
address book holds other people's input. Addresses open the composer and numbers `tel:`.

**⋯ menu.** Picture › (Upload picture…, From Nextcloud Files…, Show full size, Download picture…,
Remove picture, Get picture from › *network*), Export… (one `.vcf`), QR code…, Exclude from
birthday calendar / Add to birthday calendar (not in the system address book), Delete contact.

**QR code.** The card without its picture. One that is too large for a code says so and names the
export instead ([ADR-0264](../decisions/0264-a-qr-code-holds-the-whole-card-or-none.md)).

**Repairs.** A card with no name, a type twice on one line, or a gender in the place of a type
gets one line above its properties saying what a repair would change, and **Save**. Nothing is
repaired until then, not by an edit of something else either.

**Editor.** It replaces the card in place. Name, title and organisation are always there
(Department once there is an organisation), then only the fields the contact has. A new contact
starts with the web's: Phone, Email, Address, Notes.

- **Add more info** has the common fields (Phone, Email, Federated Cloud ID, Address, Birthday,
  Website, Social network, Line manager, Notes) and **More Fields** with the rest. The new field
  gets the keyboard. A field that may exist once and does is gone to, not added again.
- **Types** are the web's, by name and each name once, then **Custom label…**, which opens a text
  field for it above the value. A label the card has is in that field, and can be edited.
- **Dates** have a picker and **No year**. Without a year there is a menu for the day and one for
  the month. A date no picker can show ("about 1850") stays as text with Choose a date.
- **Menus** for gender, relationship, time zone (by continent) and language (the user's own, then
  by letter). Something the menu does not have is shown as the card has it.
- **Location** is latitude and longitude in one field, in the form maps copy it.
- **Line manager** is a search over the people of the same address book; Return takes the first.
- **Checks:** a new or changed address that is none, a website that is none and coordinates that
  are none are marked under the field, and Save waits. A value the user did not touch never is.
- **Save** (Return) queues one `contactPut` over the card as it was when Edit was pressed, so a
  change that arrived meanwhile is joined, not overwritten. A line that was not changed keeps every
  byte, a changed one its group and parameters, and `REV` is stamped. **Cancel** (Esc) discards.
- A new contact goes to `<book>/<UID>.vcf` in the shown book when writable, else the login's own
  "Contacts"; from a group list it starts in that group, from Favorites it is starred too.

**In mail.** The [contact card](#people-suggestions-bubbles-and-the-contact-card-ws-26) of a person
who is a contact has **Show details**, which opens the same lines, groups and notes, read-only.

## Contact groups (WS-64)

A group is a `CATEGORIES` value on the cards of its members and nothing else
([ADR-0154](../decisions/0154-a-contact-group-lives-on-its-cards.md)), so every action here is one
queued write for each contact. All of it works offline.

**In the sidebar**, after the address books: each group with its count and a ⋯ menu, which is also
the row's context menu; **Not grouped**, below them, while somebody has no group; **New group…**.

The menu of a group:
- **Add contacts…** opens a searchable list with a checkbox for each person. Members are not in it,
  nor are read-only contacts, whose number is under the list.
- **Rename…** asks for the name. When another group has it, the sheet says how many are in that one
  and that the two become one, and the button reads **Join groups**. Members that are read-only keep
  the old name, and the sheet says how many. A group that was open stays open under its new name.
- **Export…** saves the members as one `.vcf`.
- **Send email** and **Send email as BCC** open the composer with one address for each member, the
  preferred one, else the first. People without an address are named first, with **Write to the
  others** and Cancel. When nobody has one, that is all it says.
- **Delete…** asks first: "The contacts stay. Only the group is removed from them.", and how many
  read-only members keep it. While one does, the group stays in the sidebar.

Rename and Delete are disabled when every member is read-only.

**New group…** asks for a name and for people, in one sheet. **Create group** waits for both; the
sheet says that a group exists only through the people in it. A name that exists adds to that group.

**Dropping** contacts on a group adds them: the dragged row, or the whole selection when it is part
of it. The group lights up. There is no question, so what was left out as read-only is said afterwards
in a line under the groups. A group of another login takes nothing. Without a mouse, Add contacts… and
Add to groups… do the same.

**While it runs**, a bar under the groups says "Renaming “Band”" and "*k* of *n*", from a third of a
second on. The next group action waits until it is over. A contact that could not be changed does not
stop the others; the line says how many there were.

**Upper and lower case** make two groups, as on the web.

## Address books, import, merge (WS-36)

*Rewritten by WS-66.* Everything here is a queued write ([ADR-0096](../decisions/0096-address-book-import-and-merge-are-queued-card-writes.md)).
It shows up in the mirror at once and reaches the server when the drainer runs, so it all works
offline. What cannot be queued is said in a line under the sheet's controls ("Sign in to this
account to edit contacts.", "This address book is read-only."). What the server refuses later is
in [Refused changes](#refused-contact-changes).

**Entry point.** The Contacts section's caption in the sidebar has a ⋯ menu with **Manage
address books…**, **Import contacts…** and **Contacts settings…**. Each one opens a sheet.

**Manage address books** lists every book of the login, including disabled ones, in the
server's order. Each row has:
- a switch for on/off: web Contacts' `oc:enabled`, so turning a book off hides it in the
  browser too;
- the name, and the description under it when the book has one;
- a caption: "Shared by *owner*", "Read-only", "*n* contacts", "*n* groups", "Shared with *n*",
  or "Hidden".

The ⋯ menu on each row:
- **Rename** edits the name in place; Return saves it and Escape cancels.
- **Share…** opens the share sheet.
- **Export…** saves `Name.vcf` with every card in the book, read from the mirror, so it works
  offline and for hidden books.
- **Copy CardDAV URL** puts the collection URL on the clipboard.
- **Delete…** asks first: "Every contact in it is deleted from the server too, as soon as this
  Mac is online."
- **Unshare from me…** takes the place of Delete for a book somebody shared: "“*Name*” goes from
  your address books. *Owner* keeps it, with every contact." The button says **Unshare from me**.

Rename, Share and Delete are available only on the login's own books, and never on Recently
contacted. A field and **Create** make a new book at `<home>/<slug of the name>/`; a slug that is
already taken gets a number (`family-2`). Below it, **Other apps and devices** has the CardDAV
address and the server address for iOS and macOS, each with Copy.

**A book to write to.** When the books are known and none can be written to, the app creates
"Contacts", as web Contacts does.

**Share**
```
Share “Family”
[Search for users or groups      ]
   Sookie St. James  sookie          [Share]
Shared with
   ◐ Luke Danes                      Can edit [ ]  [Remove]
   ◐ Kitchen          Group          Can edit [x]  [Remove]
   ◐ Michel Gerard    Waiting to be removed
                                            [Done]
```
- A new share can only read, as on the web, until **Can edit** is on.
- A change that waits says so on its line: "Waiting to be sent", "Waiting to be removed". Until then
  the other person can do what they could before, so a removed share stays in the list.
- What the server refused is on the same line, "Your server did not allow this.", with **Discard**.
- Nobody: "Shared with nobody."

**Import contacts** takes any number of files: **Choose Files…** (`.vcf`, `.json`, `.xml`),
**From Nextcloud Files…**, or a `.vcf` opened in Finder, which opens the same view in a window of its
own. The app offers itself for these files and never becomes their default. Nothing is imported before
**Import** ([ADR-0156](../decisions/0156-every-import-format-becomes-vcards-on-this-mac.md)).

Each file has:
- its name, "*n* contacts", and how many cards in it cannot be read. A file that cannot be read at all
  says why, stays in the list and does not stop the others. So does one of more than 64 MB or 50,000
  contacts ([ADR-0290](../decisions/0290-a-contact-file-is-bounded-in-what-it-costs.md));
- **Import into**: the writable books, hidden ones too, and **New address book**, which asks for a name
  and suggests the file's. Files that name the same new book share it. With several logins each target
  says whose it is;
- when some are there already: "*n* of them are in this address book already" with **Update them** or
  **Skip them**. Updating replaces the card with the one in the file.

**Import *n*** counts what will be written. Then a bar, "Importing *k* of *n*", and "*n* contacts
imported. They reach the server as soon as this Mac is online.", with how many were skipped. **Stop**
stops between cards; those already queued stay.

**Batch actions.** When two or more contacts are selected, the detail column shows "*N*
contacts selected" with:
- **Merge…**, only for exactly two people, both in writable books;
- **Move or copy** ›, see [Moving and cloning](#moving-and-cloning-contacts);
- **Export…**, which saves the selection as one `.vcf`;
- **Add to groups…**, a sheet with a checkbox for each group and a field for a new one. A group
  that has all of them already is ticked and grey;
- **Delete**, which uses the list's own confirmation ("Delete *N* contacts?").

Add to groups and Delete work on the contacts that can be changed. The pane says how many are
read-only and left out, and the sheet and the confirmation say it again. They are disabled only when
all of them are.

**Merge** sheet:
- **Keep**: which contact survives. The default is the fuller card. The other is deleted once the
  server has the merged card, never before
  ([ADR-0276](../decisions/0276-a-merged-contact-is-deleted-after-the-result-is-saved.md)).
- **Address book**: where the result stays. The kept card's own by default.
- **Choose one**: a radio group for each property a card has once and the two disagree on. The kept
  card's value is the default; one that only the other card has is chosen. Notes and nicknames can also
  be **Both**, which is their default.
- **Keep**: a checkbox for each email, phone, address, website, messenger, social profile, related
  contact, cloud ID, location, pronoun and language. Every line is ticked; one that is on both cards is
  listed once, with the label or type of whichever card has one. The line shows its label.
- **Groups**: "Combine groups", on by default, with the resulting list.
- **Everything else** of the other card comes along, and a line says how many properties that is
  ([ADR-0277](../decisions/0277-a-merge-loses-only-what-the-user-unticks.md)). A favourite on either side is a
  favourite afterwards.

**Contacts settings**:
- **Sort contacts by**: the same `contacts.orderKey` as the list's toolbar menu. Per Mac.
- **Update avatars from social media**, "Your server looks for new pictures once a week.": the server's
  own setting for this login ([ADR-0158](../decisions/0158-the-social-picture-switch-is-the-servers.md)).
  Hidden when the server has no Contacts app.

### Moving and cloning contacts

In a contact's menu, in the list's context menu and for a selection
([ADR-0153](../decisions/0153-a-contact-moves-with-move-and-is-cloned-as-a-new-card.md)):
- **Move to** › the writable address books, those of other logins under their login's name;
- **Clone into** › the same, the contact's own book included. A clone of one contact is selected
  afterwards.
- For contacts in Recently contacted the first is **Add to address book** ›. One contact then opens in
  the editor.

There is no question first, because a move can be made back. What did not move is said afterwards, with
the reason: "“Lane Kim” is in “Work” already.", "3 contacts stayed where they are: 2 are in “Work”
already, 1 is in an address book that does not let contacts go."

### Refused contact changes

Every change of a contact, an address book or a share that is not on the server can be seen and taken back
([ADR-0278](../decisions/0278-every-waiting-contact-change-can-be-seen-and-taken-back.md)). A line in the
sidebar's footer says "3 contact changes were not saved" when the server refused some or they cannot be joined
with somebody else's ([ADR-0273](../decisions/0273-a-contact-change-the-server-refuses-waits-with-a-reason.md)),
and "200 contact changes are waiting" when others have waited for three seconds, online or not.

**Review…** opens the list, grouped by reason: Not accepted by the server, Already in that address book, Changed
on the server at the same time, Changed after they were copied, Waiting to be sent. Each group explains itself
in a sentence. Each line has the contact or address book and what was to happen ("Move to “Work”", "Delete",
"Share with Lane Kim"), with **Discard**. **Discard All…** takes back a whole group after a question. **Try
Again** sends everything once more. The sheet closes when nothing is left.

## Teams, shared items and the organisation chart (WS-37)

Three Contacts features that depend on the server: Teams (the Circles app), the items shared
with a Nextcloud user, and the organisation chart
([ADR-0097](../decisions/0097-teams-are-mirrored-rows-and-online-commands.md)). Lists read
the mirror; team edits are online-only and wait for the server's answer.

**The gate.** Teams appear only when the server says it runs Circles (its capabilities list
`circles`). On a server without it there is no Teams row, no "New team", no empty state and no
disabled control — nothing. Until the first answer arrives nothing shows either; a team list
from an earlier launch shows offline.

**Sidebar**, in each login's Contacts section:
- **Organization chart**, after All contacts, once any contact has a manager (WS-67);
- after the contact groups, one row per team, with the team icon and its member count, members of
  nested teams and groups included. The user's own teams come first, highest level first, then the
  teams that are visible to everyone. The context menu has **Copy link**, and **Request to join** for
  a team that is open;
- the groups an administrator put the user in, with the group icon and their size (WS-67);
- **New team…**, which opens a sheet: the web's one-line explanation, a name field, **Create
  team**. A name needs at least 3 characters, which the sheet says once something shorter was typed.
  On a global scale server there is also **Local team**, "This team will not be shared with the other
  instances of the global scale". The sheet closes when the server has created the team, and the new
  team is selected; a refusal shows the server's message under the field.

**Team** (content column, in place of the contact list when a team row is selected):
- its picture or initials, name, description, then "*N* members · Owned by *name*" (or "You own this
  team");
- **Add members** (moderators and up, or anyone when the team lets members invite), **Team
  settings** (owner and admins), and a ⋯ menu: Copy link, Open in browser, Leave team (anyone but the
  owner, after a confirmation), Delete team (owner only, after a confirmation; the server refuses it
  while the team has a collective, and the sentence it gives is shown);
- **Create**, a menu, for members (WS-67): **Folder…**, **Talk conversation…**, **Collective…**,
  **Calendar…**. Talk needs the Talk app and the right to make conversations, Collective the
  Collectives app and an administrator or the owner, and is gone once the team has one, Calendar the Calendar app. A sheet asks for the
  name, which starts as the team's; a collective always has the team's name, so the sheet only
  explains. It closes when the thing is there and shared with the team. When sharing fails, what was
  made is taken away again and the sheet says why
  ([ADR-0281](../decisions/0281-what-is-made-for-a-team-is-shared-or-gone.md));
- **resources** (Nextcloud 29), one section per kind as the server names it (Files, Collective, Team
  folders…): a click opens one in the browser. **Calendars** are the user's own that are shared with
  the team, from the mirror, because the server does not list them;
- **Members**, owner first, then by level, then by name: avatar, name, "*kind* · *level*"
  (User/Group/Email/Contact/Team; Member/Moderator/Admin/Owner, or "Requesting to join" /
  "Invited"). Each row's ⋯ (and context) menu offers what web Contacts offers for that member:
  Accept / Reject for a join request; "Promote to …" / "Demote to …" for the levels below
  the login's own (admins may also make admins; the owner may "Promote as sole owner"); Leave
  team on the login's own row; Remove member otherwise.

**A team the user is not in** (WS-67) shows the header without members and resources, and:
- "You are not a member of *team*", with **Request to join** when the team is open. The server does
  not say beforehand whether somebody has to approve: without approval the team simply opens;
- "Your request to join this team is pending approval", with **Cancel request**;
- "You are invited to join *team*", with **Join team**.

**Add members** sheet (WS-67, [ADR-0282](../decisions/0282-team-members-are-chosen-in-one-search-and-added-together.md)):
one search field over users, groups, teams, contacts and email addresses, and federated users when the
team allows them and their server is trusted. Before anything is typed it lists the people the server
recommends. A click chooses or drops somebody; the chosen ones are chips above the list, whose own
list keeps them while searching. **Add to *team*** adds all of them at once. Who is a member already
is not listed. When the server left somebody out, the sheet stays open and names them.

**Team settings** sheet:
- the **picture** (Nextcloud 34): **Upload…**, **Choose from Files…**, **Remove**. A new one is cropped
  to a square as a contact's picture is. It is sent with Save;
- Name (at least 3 characters) and Description;
- web Contacts' options, grouped as it groups them — Invites (Anyone can request membership; Members
  need to accept invitation; Memberships must be confirmed/accepted by a Moderator; Members can also
  invite), Membership (Prevent teams from being a member of another team), Federation (Allow federated
  members), Privacy (Visible to everyone). Switching federation on asks first: "Enabling this will
  prevent *team* from being a member of other teams";
- **Shared files** (WS-67): "Enforce password protection on files shared to this team" and, with it,
  "Use one password for all shares to this team" with a password field. A password that is set is never
  shown; the field then says "Leave empty to keep the current password".

**Save** sends only what changed.

**Group** (content column, for an admin-managed group, WS-67): its name, "This is a read-only group
managed by administrators", and its members. A member with a card in the server's address book shows
its name.

**Shared items** (contact card, after Recent mail), for a card in the system address book
other than the login's own: the files shared between the login and that user, both
directions, newest first — name, "Shared with you · *date*" or "You shared · *date*". A click
opens the file in the web Files app. "No shared items with this contact" when there are none.
On a server with the `related_resources` app (WS-67) up to five **Talk conversations**, **Calendars**
and **Deck boards** each follow under their own heading, and open in the browser. Without the
app there are no headings and nothing is said
([ADR-0280](../decisions/0280-an-app-without-an-entry-is-found-by-its-route.md)).

**Organization** (contact card, after Recent mail), for a card that has a manager or reports:
"Reports to" (the chain of managers, nearest first) and "Direct reports", each name a link
that selects that contact, and **Show organization chart**, a sheet with the card's whole
chart as indented levels (the card in bold; a click selects a person). The manager is web
Contacts' `X-MANAGERSNAME;UID=` (also what the server writes from a user profile's Manager
field), looked up in the card's own address book. A manager that is not in the book is said
so ("Manager *name* is not in this address book") and the card heads its own chart; a
reporting loop is cut at its alphabetically first member, which says so.

**Organization chart** (content column, WS-67): with more than one chart a picker, each named by the
organisation and person at its top, "Dragonfly Inn (Lorelai Gilmore)". Below, the chosen chart as
indented levels: avatar, name, title, and for a manager "Manages *n* · Oversees *m*" — the direct
reports, and everybody below. A click shows the contact in the detail column.

## External invitations (WS-68)

Inviting somebody on another server, so that each of you gets the other as a contact with a
Federated Cloud ID ([ADR-0157](../decisions/0157-external-invitations-are-online-commands.md)). The
list is read from the mirror. Everything else asks the server at once and shows its answer.

**The gate.** Nothing shows until the server has answered the list, which needs its Contacts app
and an administrator who switched invitations on. If that is taken back, the row goes, and a
window that was showing it goes to All contacts. A failed request keeps the last list.

**Sidebar**, after the teams: **External invitations**, with the number that are still open.

**List** (content column, in place of the contacts): **Invite…** and **Accept invitation…** on
top, then the open invitations, newest first. A row is the address it was sent to, or "Link
only", and "Expires *date*". With none: "No open invitations" and one line on what they are for.

**Invitation** (detail column): who it is for, **Sent to**, **Created**, **Expires**, and

- **Resend email** for one with an address, **Send by email…** for one without;
- **Copy link**, **Copy code** and **Copy encoded code**, the code in Base64 for a server that asks for it
  like that. They say "Link copied" and the like for a moment. None is ever shown on screen. A line
  below says that anybody who has them can accept;
- **Revoke…**, after a question: "The link and the code stop working."

An error appears under the buttons, in the server's words when it sent any. An invitation that is
no longer open says so and leaves the list.

**Invite** sheet: one line on what happens, **Email address (optional)**, **Personal message
(optional)**, which needs an address. The button says **Send invitation** with an address and
**Create invitation** without, and then a line says to copy the link or the code and pass it on.
Some servers insist on an address; their message appears under the fields. The new invitation is
selected when the sheet closes. **Send by email…** opens the same sheet with the address required.
**Email preview** folds out once there is an address: the sentences the recipient will read, with the
sender's name and the message
([ADR-0289](../decisions/0289-the-encoded-code-and-the-email-preview-are-made-here.md)).

**Accept invitation** sheet, in two steps:

1. **Invitation link or code**: paste either. Anything that is neither is refused here, before a
   request.
2. **The server** it comes from, then **What is sent there**: your Federated Cloud ID, name and
   email address, with their values. **Accept** sends them; **Back** and **Cancel** send nothing.
   An account without an email address cannot accept, and the sheet says so.

After accepting, the contacts are synced and the list says "Invitation accepted. *Name* is in your
contacts now." with **Show contact**, or that the contact arrives with the next sync.

## Calendar grid (WS-48)

One component, `CalendarGridView`, draws every calendar surface: the full calendar, the agenda
panel's day, and the times of a meeting proposal. It takes values and answers with intents
([ADR-0145](../decisions/0145-the-calendar-grid-is-ours.md)): it never reads the store, moves an
event itself or asks a question. What an event drop means (scope of a series, who is told) is
the caller's.

**Views.**

| View | Shows | Web name |
| --- | --- | --- |
| Day | One day on a time axis, all-day area on top | `timeGridDay` |
| Week | The week holding the date, seven columns, or the working days without weekends | `timeGridWeek` |
| Month | The weeks touching the month, days outside it dimmed | `dayGridMonth` |
| Year | Twelve small months; up to three marks under a day, one per event, in the event's colour | `multiMonthYear` |
| List | Days with events, a month at a time | `listMonth` |
| Year list | The same list over the twelve months starting with the date's month | `listRollingYear` |
| Compact day | The day view at 260 points, without a date header, for the agenda panel | — |

**Settings it obeys.** First weekday, week numbering, 12 or 24 hours and time zone come from the
`Calendar` and locale it is given, which are the system's unless the caller says otherwise.
Weekends can be hidden in week and month; day, compact day, year and lists always show them.
Week numbers are optional. Density is the length of one row of the time axis: 5, 10, 15, 20, 30
or 60 minutes. It sets the hour's height and the step a drag snaps to. A day always fills the
window, so a coarse density never leaves a gap below midnight. With the event limit off, month
rows grow to show everything and the month scrolls.

**Placing events.**

- Events that overlap share the day's width in columns; one with free space beside it widens
  into it. Two events that only touch (10:00 and 10:00) do not overlap.
- An event crossing midnight is drawn in both days, without a rounded corner or a resize handle
  where it continues.
- All-day events, and timed events of 24 hours or more, go in the all-day area, as bars over the
  days they cover ([ADR-0185](../decisions/0185-the-time-axis-is-the-wall-clock.md)).
- A bar that crosses the end of a week continues in the next row. Over a hidden weekend it runs
  from Friday and continues on Monday. An event only on a hidden day is not drawn.
- More events than fit in a month cell or the all-day area (five rows, three in compact day)
  become **+N more**, which opens a popover listing that whole day.
- On a daylight-saving day the axis keeps its 24 hours. The hour that does not exist is hatched;
  the hour that happens twice is drawn once.
- The current time is a red line with a dot in today's column. It moves every minute, and today
  moves at midnight.

**Event styles.** The web's legend, and what tells each apart without colour:

| Style | Look | Spoken |
| --- | --- | --- |
| Busy, accepted | Tinted fill, solid leading bar | — |
| Free | Hollow leading bar | "free" |
| Tentative | Diagonal stripes and a question mark | "tentative" |
| Invited, not answered | Outline without fill | "invitation, not answered" |
| Proposed (compact day beside a message) | Dashed outline without fill | "proposed" |
| Declined | Outline without fill, title struck through | "declined" |
| All declined | Outline without fill, warning triangle | "all participants declined" |
| Cancelled | Tinted fill, title struck through | "cancelled" |
| With attendees | People glyph | "with attendees" |
| Task, completed task | Empty or ticked box; completed is struck through | "task", "completed task" |
| Past | Fainter fill, title in regular weight | — (the date is read) |

A timed event that crosses midnight is a bar over both days in a month. One within a day has a marker instead of a fill: a solid dot, a hollow bar
for free, a ring for the outlined styles, a dashed ring for proposed. With Increase Contrast every
event gets a full border in its colour, darkened or lightened until it reaches 3:1 against the
page, and the fill gets paler; the bars, outlines and glyphs stay, so the styles are still told
apart. The web drops the stripes there and loses "tentative".
`CalendarGridLegend` shows the same list for Settings.

**States.** Loading and errors belong to the caller, since the grid reads what is already on
this Mac. An empty day, week, month or year is an empty grid. An empty list says "No events" /
"Create a new event or change the visible time range". An event without a title says "Untitled
event" or "Untitled task".

**Pointer.**

| Gesture | Where | Result |
| --- | --- | --- |
| Click | Event | Selects it |
| Double-click | Event | Open |
| Click | Empty slot or day | Puts the keyboard cursor there |
| Double-click | Empty slot or day | Create: one hour, or all-day in the all-day area and month. In the year: show that day |
| Drag | Empty slots or days | Create over the range, either direction; in month and year all-day |
| Drag | Event | Move. Keeps its length and its offset from the step. Between the all-day area and the axis only if the item allows it: it becomes one hour, or one day |
| Drag | Either end of an event | Resize that end, never shorter than one step or one day |
| Drop | From outside, on a slot or a day | Drop, with the range under the pointer |
| Click | Day name or number; week number | Show that day; that week |

While dragging, the original dims and an outlined copy with its new time follows the pointer. Near
the top or bottom edge the time axis scrolls. **Escape cancels** and nothing is sent. A drag that
ends where it started sends nothing. An item that cannot be moved has no handles.

**Keyboard.** The grid takes focus as one control and draws its own cursor.

| Key | Time axis | Month and year | Lists |
| --- | --- | --- | --- |
| `↑` `↓` | One step; above midnight is the all-day area | One week | Previous, next event |
| `←` `→` | Previous, next day | Previous, next day | — |
| `⇧` + arrow | Extends the range | Extends the range | — |
| `⇥` `⇧⇥` | Next, previous event in time order; leaves the grid after the last | Same | Same |
| `↩` | Opens the selected event, or creates in the range | Same; in the year with a single day: shows that day | Opens |
| `⎋` | Cancels a drag, then clears the selection | Same | Clears |

Moving past the visible days asks the caller to show that day. The arrows follow the reading
direction. These keys are not menu commands: they are selection inside a control, like a list's.

**VoiceOver.** Each day is a group named by its date and number of events, followed by its events
in time order, each read as title, times, then its style, place and calendar. The default action opens an event. Moving the keyboard cursor announces the range. "+N more" is a button that names its day.

**Right to left.** Days run from the right, the time axis is on the right, and bars, handles and
arrows mirror.

**Playground.** Debug builds have Window ▸ Calendar Grid Playground: every view over a generated
busy year, with each setting above and a log of the intents. It is not in a release build.

## Calendar beside mail and in full (WS-51)

Nothing in this section shows until a login has a calendar. Until then mail looks as it always did:
no button, no panel, and the menu items are disabled.

### Agenda panel

A column on the trailing edge of the window, 260 to 400 points wide, closed at first. A toolbar
button and **View ▸ Show Agenda** open and close it. Whether it is open, and its width, are
remembered.

```
┌────────────────────────────┐
│ Agenda                 [×] │
│ (waiting invitations)      │
│ ‹  January 2027         ›  │
│ M  T  W  T  F  S  S        │
│ 11 12 13 14 15 16 17  …    │
│ ‹  Thu 14 January  Today › │
│ all day ▐ Fair             │
│ 10 ┌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌┐   │
│    ╎ Menu tasting      ╎   │
│ 11 └╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌┘   │
└────────────────────────────┘
```

**Which day.** Today, unless the open message has a day of its own (WS-56). A day the user picks in
the mini month or with the arrows stays until another message is opened. **Today** goes back to
today. What the day is shown for, such as the message's invitation or the event in the editor, is
scrolled into view. At midnight a panel on today moves on; a picked day does not.

**The open message's invitation**, when it is not in a calendar yet, is drawn dashed among the
real events.

**Beside or over.** The panel stands beside the message as long as the message keeps the 420 points
it needs. Otherwise it slides over the trailing edge of the message, with a shadow, and nothing
behind it changes size. That depends on the layout and on how wide the other columns are, so there
is no fixed window width: with the default columns it is 1,260 points in three columns and 940 in
two ([ADR-0201](../decisions/0201-the-panel-docks-while-the-message-keeps-its-width.md)).

**Clicking an event**, or Return on it, opens the [quick editor](#event-editor-ws-53), for reading
first. A task, a card, the open message's invitation, and an event whose change needs a decision only
show a summary: title, when, whether it repeats, place, calendar, the people and their answers, the
description. Escape or a click elsewhere closes either.

### Full calendar

**The Calendar button** is in the toolbar above the sidebar, beside the button that hides the
sidebar, in every layout. **View ▸ Calendar** (`⌘⌥C`) does the same. It opens the full calendar in
the same window, on the day the panel shows, in the view used last. The button then reads **Mail**
and goes back.

- The sidebar shows the mini month and the calendars. The status footer stays.
- The rest of the window is the grid. The toolbar has the view (Day, Week, Month, Year, List,
  List of a Year), previous, today and next, and the title says what is on screen: "11 – 17 January 2027".
- The first time it opens in the month view, which is the server's default.
- Clicking a day name or a week number goes there. What else can be done is in
  [Working in the calendar](#working-in-the-calendar-ws-52).

**Going back changes nothing in mail.** Mail stays where it is underneath: the mailbox, the message,
both scroll positions, the open thread and a half-typed search
([ADR-0200](../decisions/0200-the-full-calendar-covers-mail.md)). Anything that asks for a mailbox or
a message, such as a clicked notification, goes back to mail by itself.

**In its own window:** option-click the button, or **File ▸ New Calendar Window**. Each window has
its own day and view. There is no Calendar button in it.

**After a relaunch** the window comes back in the calendar if it was left there, in the same view,
on today ([ADR-0204](../decisions/0204-a-day-is-a-date-and-today-moves.md)).

**No calendars** in the full view, for example after signing out: "No calendars", with **Back to
Mail**.

### Calendar list

Under the mini month, grouped **My calendars**, **Shared with me**, **Delegated by {name}** and
**Subscriptions**, in the server's order. With more than one login each heading names its login.
Empty groups are not shown, except **My calendars**, whose heading has the button for a new one. What
one does with a calendar is in [Managing calendars](#managing-calendars-ws-55).

A row is a checkbox in the calendar's colour and its name. Clearing it hides the calendar here and
on the web (`oc:calendar-enabled`). The tooltip and VoiceOver add who owns a shared calendar. Where
the change cannot be written, the row is not a control: it shows the colour, and a hidden calendar
says so.

### What an event looks like

The styles are the [grid's](#calendar-grid-ws-48). What decides them, as on the web:

| Style | When |
| --- | --- |
| Invited, declined, tentative | The answer of the user's own attendee line, for that occurrence |
| All declined | The user organises it and every attendee declined |
| Cancelled, tentative | `STATUS` |
| Free | `TRANSP:TRANSPARENT` |
| With attendees | One attendee or more, and not a task |
| Task | Its box, and "(40%)" after the title. With a due time only, half an hour long |
| Colour | The event's own `COLOR`, else the calendar's, else one made from its name |

Declined events and completed tasks are shown, which is the web's default, until
[Settings](#calendar-settings-ws-59) says otherwise.
All-day and floating times follow the clock of this Mac.

**A series that is not complete** says so: "Stand-up repeats in a way this app cannot show. Only its
first date is here.", or "Not every date of Stand-up could be worked out." It is a line under the
grid and in the event's summary.

### Keys

The third menu is **Message** while mail shows and **Calendar** while a calendar does. A key means
one thing at a time ([ADR-0202](../decisions/0202-a-key-follows-what-the-window-shows.md)):

| Key | In mail | In the calendar |
| --- | --- | --- |
| `C` | New Message | New Event |
| `J` | Junk | Next day, week, month or year |
| `K` | — | Previous |
| `T` | — | Today |
| `D` `W` `M` `Y` `L` | — | Day, week, month, year, list |
| `⌘⌥C` | Calendar | Mail |
| `⌘N` | New Message | New Message |

While the full calendar covers mail, no mail key works: `⌫` cannot delete a message nobody sees.
The keys inside the grid are the grid's, once it was clicked or reached with Tab.

## Event editor (WS-53)

One editor for every event, whoever opens it. It has two sizes. Nothing is sent before **Save**.

### Where it opens

| Asked from | Quick editor |
| --- | --- |
| A click, or Return, on an event | A popover pointing at the event |
| New Event in the full calendar | A popover at the new event, drawn dashed in the grid while it is edited |
| Anywhere while mail shows: a message, a contact, a link | Inside the agenda panel, which opens if it was closed. The day stays under the editor, with the event drawn dashed in it |

**More Details** opens all of it as a sheet on the same window, with what was typed so far. **Always
Open All Details**, in the ⋯ menu of both sizes, skips the quick editor from then on; it is remembered
on this Mac.

```
┌ quick, reading ───────────────┐   ┌ quick, editing ───────────────┐
│ ▐ Supplier meeting            │   │ Supplier meeting              │
│ Thu 14 January, 10:00 – 11:30 │   │ ● Dragonfly Inn            ▾  │
│ Every 2 weeks on Thursday     │   │ ☐ All day                     │
│ Library                       │   │ Starts  14/01/2027  10:00     │
│ Bring the price list.         │   │ Ends    14/01/2027  11:30     │
│ Sookie St. James   Accepted   │   │ Repeat  Every 2 weeks …    ▾  │
│ ⏰ 15 minutes before           │   │ Library                       │
│ [Accept] [Maybe] [Decline]    │   │ Bring the price list.         │
│ ⋯        [More Details][Edit] │   │ Sookie will get an email.     │
└───────────────────────────────┘   │ ⋯   [More Details]  [Update ▾]│
                                    └───────────────────────────────┘
```

An event that exists opens for reading, as on the web, and **Edit** makes it editable. A new one is
editable at once. The sheet is always editable, where the user may edit.

### All details

Two columns: on the leading side title, time, repeat, place, description, reminders and attachments;
on the trailing side calendar, status, visibility, free or busy, categories, colour and people.

- **Calendar.** Writable calendars that take events, grouped by login. Changing it moves the event.
  Another login's calendars cannot be chosen for an event with attendees, and the picker says why. A
  later date of a series cannot be moved on its own.
- **Time.** Start and end, each with a time zone of its own; the zones show when they are not the
  Mac's, or when asked for. A new start keeps the length. An end before the start pulls the start
  along; an end time earlier on the same day means the next day. New events start at the next full
  hour and last an hour. From all-day to a time: 10:00 to 11:00. Whether an event of a series is
  all-day can only be changed by whoever ends the series first, as on the web.
- **Repeat.** Never, or every *n* days, weeks, months or years; the weekdays; days of the month or
  "on the second Wednesday"; the months; until a date or for a number of times. The row says it in
  words: "Every 2 weeks on Wednesday, Friday until 30/06/2027". A rule this editor cannot show in
  full is kept as it is, with the notice "This event repeats in a way that cannot be shown here in
  full. If you change it, some dates may be lost."
- **Reminders.** Several. The web's list to choose from, then the kind (notification, email; sound
  where the event has it), and the time: an amount before the start, for an all-day event a number of
  days before at a time of day, or a fixed date. A kind this app does not know stays and is called
  "Other reminder". A calendar's default reminder is added to new events when the server has that
  feature, and follows a change of calendar.
- **Place and description.** Links in them can be opened. Typing a place suggests the addresses of
  contacts.
- **Categories.** The web's fifteen, those already used by the event, and new ones by typing.
- **Colour.** The calendar's, or one of the named colours an event can have. Picking any other colour
  takes the nearest of them, as on the web.
- **Attachments.** From Files, with the picker, or from this Mac, which uploads the file to the
  folder `/Calendar` first. Both need a connection. If other people are invited, saving asks once:
  "These people need access to the files", with **Share and Save**, **Save Without Sharing** and
  **Cancel**.

### Saving

The button says what it will do. New: **Save**. One event: **Update**. A date of a series: a menu with
**Update Entire Series**, **Update This and Future Dates**, **Update This Date**, or a button with the
only one that is possible:

| The user is on | Update and delete offer |
| --- | --- |
| The first date of a series | Entire series |
| A later date | All three |
| A later date, with a new repeat rule | This and future |
| A date that was already changed on its own | This date |
| Any date, as an attendee | Entire series |

Changing the time of a later date and choosing the entire series asks first: the series keeps its
time, because the web does the same.

**Who hears of it** is one line above the buttons, only when somebody does: "Sookie and Michel will get
an email.", and with a new time "… and are asked to answer again." Reminders, colour and categories
tell nobody. Deleting names them in the question.

**Changed meanwhile.** If the event got another time while it was being edited, or a waiting change
collides with the server's, the editor shows both: what differs, **Yours** and **In the calendar**, and
the buttons **Keep Mine**, **Use the Other** and **Go On Editing**. If it was deleted there: **Create It
Again** or **Close**.

**Closing** with changes asks "Discard your changes?", for Escape, a click elsewhere, Cancel, the
panel, the window, quitting, and opening another event alike. Nothing typed is lost without that
question. An editor without changes just closes.

### Who may do what

| State | What the user sees |
| --- | --- |
| Read-only calendar | Everything to read, no Edit. Export, copy link and Duplicate stay; the copy goes to the first calendar that can be written |
| Attendee | Title, time, repeat, place and visibility are the organiser's and cannot be changed. Description, status, free or busy, categories, colour, reminders and attachments can. The notice "Changes are not sent to the organiser." Accept, Maybe and Decline |
| Cancelled | "This event was cancelled", the title struck through, no answer buttons |
| A series this app cannot expand | The notice under Repeat |

⋯ has **Copy Link** (the web calendar's link; hidden without the Calendar app), **Export…** (the whole
event as `.ics`), **Duplicate**, and **Delete** with the same choice as saving. An event made from a
message has **Show Message**.

**Files** open from the event as it is read and from the editor. One on another server asks first.

**People** are listed with their answers, and are edited [as described below](#people-free-times-rooms-and-talk-ws-54). The
menu of a person has **Email…** and **Copy Address**.

### Keys

`C` New Event. While an editor is open: `⌘↩` Save, `⌘D` Duplicate, `⌘⌫` Delete, which deletes to the
start of the line while a text field has the caret, and Escape closes. `⌘↩` saves only where there is
one thing it can mean; otherwise it opens the menu's question. All are in the menu **Calendar** or
**Message**.

## Calendar in mail (WS-56)

What the calendar adds to a message, and the message to the calendar. Everything here is read from
the mirror, so it works offline. Nothing is created, answered or sent without a click
([ADR-0148](../decisions/0148-calendar-integrations-suggest-and-never-act.md)).

**When none of it shows.** Without a calendar in any login, mail looks as it always did. With **Show
the calendar in mail** off ([ADR-0219](../decisions/0219-one-switch-hides-the-calendar-in-mail.md))
the same is true, and the full calendar stays. The invitation card is part of mail and is there
either way; only what it says about the user's other events goes. **Create event**, **Reply with
meeting** and **Schedule Meeting** stay in their menus.

### Invitation card

The card of [WS-34](#calendar-in-the-message-view-ws-34), which now looks the event up in the login's
calendars by its UID ([ADR-0215](../decisions/0215-the-card-shows-the-event-the-calendar-has.md)).

```
┌──────────────────────────────────────────────┐
│ ⓘ sam@example.org has been invited to this event │
│   Menu tasting                               │
│   Thu, 14 Jan 2027, 10:00 – 11:00            │
│   Kitchen                                    │
│   Organizer: Sookie St. James                │
│   3 attendees: 1 accepted, 2 have not answered│
└──────────────────────────────────────────────┘
 ⚠ Overlaps “Supplier meeting”
 Answer for [All dates ▾]
 [Accept]  Maybe  Decline  More options
```

| Situation | What the card says |
| --- | --- |
| Not answered, ahead | The invited address or the guest-list notice, the buttons, and "You are free then" or "Overlaps …" |
| Answered, here, on the web or on a phone | "You accepted / answered “Maybe” to / declined this invitation". **Change answer** brings the buttons back |
| This message has a newer version than the last one | "An event you are invited to has changed". The old time or place is struck through beside the new one |
| The calendar has a newer version than this message | The event as it is now, with this message's time struck through, and "This message is out of date. The event has changed since." An answer is for the event as it is now |
| Cancelled, by this message or a later one | "This event was cancelled", no buttons |
| The new time is not in the calendar yet, and an answer was given to the old one | Not answered: an answer to 10:00 is not an answer to 15:00 |
| The dates are over | The past-dates line of WS-34, no buttons |
| The server refused the answer | The card in the warning colour, and "Your answer could not be saved." with **Try again** and **Discard** in place of the other buttons |

**Overlaps** names what the user has at that time in any login: at most two titles, then "and 2
more". Not counted: the event itself, declined, cancelled and free events, tasks, hidden calendars,
calendars set to never show the user as busy, subscriptions, and calendars of people who delegated
to the user ([ADR-0216](../decisions/0216-busy-is-what-the-server-calls-busy.md)). For a series the next
ten dates are looked at: "3 of the next 10 dates overlap, first “Supplier meeting” on Thu 21 Jan".

**Answer for** shows for a series only: **All dates**, or one of the next ten. A date that was
answered on its own is listed under the event: "Thu 21 Jan: declined".

**Save to** shows only while no calendar has the event. Afterwards the answer goes onto the event
where it is.

**Who has answered** counts the people on the event. A REPLY message counts for somebody who has no
answer there yet.

### The panel follows the message

- An invitation, an update, a cancellation or a reply moves the panel to its day: the next date of a
  series, or the last one when all are over.
- Otherwise the one date the message names moves it there.
- An unanswered invitation that no calendar has is drawn dashed among the events of the day.
- The day is scrolled to the time, so that the event is on screen.
- A day the user picked stays until another message is opened. Opening another message of the same
  thread is not that.

### Date chip

One line under the header, above the message, when the text names one date and the message carries no
invitation:

`▦ Thu 14 Jan at 10:00 · You are free            Create event`

Clicking the date opens the panel on that day. After the dot: "You are free", "Overlaps “Supplier
meeting”", or for a day without a time "Nothing planned" or "2 events". **Create event** is there when
there is an editor. No chip for a date that is over.

**Which date** ([ADR-0217](../decisions/0217-a-date-is-shown-only-when-there-is-one.md)). The subject and
the sender's own words: not quoted text, not the signature, not links. "Tomorrow" and "Thursday" are
counted from the day the message was sent. "Until 14 January" names the 14th. Dates that are still to come are preferred. If two are
left there is no chip, and also for "03/04/2027", which is two dates.

### Waiting for your answer

On top of the agenda panel, for every login, also for invitations that never arrived by mail: title,
when, who invites, the login where there is more than one, and what it overlaps with. **Accept**,
**Maybe**, **Decline**. Clicking the title moves the panel there. The next one first; two are shown,
because the day below is what the panel is for, and **Show all** the rest. Not there when nothing waits. A row goes when it is answered, wherever that
was.

### Thread and event

- A conversation of more than one message whose invitation is in a calendar has a line under its
  subject: "▦ Menu tasting, tomorrow at 10:00". Clicking it opens the panel on that day.
- The event, open for reading in the [quick editor](#event-editor-ws-53) or in a summary, lists the
  messages about it, newest first, five at most. Clicking one opens it. When a reply only came by mail,
  the count of answers is above them.

### From a message to an event

All of these open the [event editor](#event-editor-ws-53), beside the message. They need it and a
calendar, and are not there without.

- ⋯ ▸ **Create event**: title from the subject without "Re:", the sender and the To recipients
  without the user, the date found, and the message it came from. Nobody is invited from a mailing
  list or a no-reply address
  ([ADR-0218](../decisions/0218-an-event-from-a-message-starts-in-the-editor.md)).
- ⋯ ▸ **Reply with meeting**: the same with the opening of the message as description. Where the
  instance has an LLM, the editor says "Asking the server for a title and a description…", and what
  comes back replaces those two unless the user has changed them.
- **Dropping a message** on the agenda or the grid: Create event, at the time it was dropped on. Of
  several messages the first one counts.
- Composer ▸ … ▸ **Schedule Meeting**: the subject, and To and Cc as attendees.

### Contact card

On the popover and in the contact's details: "Next meeting" and "Last meeting" with this person, each
with title and when, a year either way. Clicking one opens the panel on that day. **Schedule Meeting**
opens the editor with the person invited. The lines are not there when there is no such meeting.

## Calendar-aware mail (WS-61)

What mail says and offers because it knows the calendar. Everything is read from the mirror; the one
thing that needs the server, a recipient's absence, is a row like any other. Nothing is created, sent or
changed without a click, and what is not known is not said
([ADR-0148](../decisions/0148-calendar-integrations-suggest-and-never-act.md)).

**When none of it shows.** All of this section goes with **Show the calendar in mail**
([ADR-0219](../decisions/0219-one-switch-hides-the-calendar-in-mail.md)), and without a calendar in any
login. What opens the editor is not there without one.

### Invitations in the message list

A message that carries an invitation has a chip on a line of its own, above its tags:

```
 (S) Sookie St. James                 09:12
     Menu tasting
     Shall we try the new menu?
     [▦ Thu 14 Jan, 10:00 · Needs answer]
```

| Chip ends in | When |
| --- | --- |
| Needs answer | The user is invited, has not answered, and it is ahead |
| Overlaps | The same, and something is in the way ([ADR-0216](../decisions/0216-busy-is-what-the-server-calls-busy.md)). In the warning colour. The tooltip and VoiceOver say what it is |
| Accepted, Maybe, Declined | The answer on the event, wherever it was given |
| Cancelled | By this message or a later one |

It follows the rules of the [invitation card](#invitation-card), so the two never disagree. No chip when
it is over, for answers and other people's events, and in compact mode, which has no line for it. In
threads it is about the message the row shows. Beyond a year ahead only the answer is said, not what it overlaps with.

**Accept**, **Maybe** and **Decline** are on top of the row's ⋯ menu and its context menu while the event
is ahead and the user is on the guest list. A forwarded invitation must be answered on the card,
where the user sees the guest-list notice. The answer from the row goes onto every date of a series;
single dates are answered on the card.

### Snooze and plan

- *Snooze ▸* has, under its presets, "After “Board meeting” – 15:00" for the next two events of today
  that make the user busy and have a time, and for one invitation "The morning of the event – Thu 08:00".
- *Plan Time for This Message* opens the editor at the next free half hour on a working day between
  9:00 and 17:00, on the quarter hour, within two weeks. Title and link are the message's, as when it is
  dropped on the agenda. Nobody is invited: it is time for oneself. Only for one message.

### Files of a message and its event

Under the attachments: **Attach to “Menu tasting”**, when the conversation's invitation is in a calendar
that can be written, or an event was made from this message. It opens the event in the editor and uploads
the files; saving asks as always who may open them. A file's own menu has **Attach to Event** for that file alone. It needs
a connection.

### The day beside the composer

The Agenda button in the composer's toolbar opens the day beside the text: the mini month, the day and the
user's events. The day is the composer's own and does not move the main window's.

- Dragging over empty time, or the key for a new range, picks a time. It is drawn dashed and can be dragged.
  The picked times are listed under the day, each with a button that takes it away.
- **Insert 2 Times** writes the picked times at the caret, **Insert Free Times** without any picked writes
  the free times of the day between 9:00 and 17:00 that are half an hour or longer:

  > I am free at these times (Berlin, GMT+1):
  > - Thu, 14 Jan 2027, 10:00 – 11:00

  The zone is always there. When the clocks change between two of them, each has its own.
- Clicking an event shows what it is.

### While writing

One line each under the subject. None of them stops a message from being sent.

- **A clash.** When the text names one time and something is there: "⚠ Thu 14 Jan, 10:00: you have
  “Supplier meeting” then". Clicking it opens the day. The rules for the date are
  [those of the chip](#date-chip), counted from now. Nothing is said when the user is free.
- **Somebody is away.** "Sookie is away until 12 January. Luke takes over." for each recipient with an account on the same
  server who has set an absence that is on now. Three are named, the others counted. The server is asked at
  most once an hour about somebody who is away, and every quarter of an hour about somebody who is not
  ([ADR-0247](../decisions/0247-a-recipients-absence-is-asked-by-their-account.md)). The last day is the one they
  chose, in every time zone ([ADR-0250](../decisions/0250-an-absence-is-its-days.md)).

In the composer's … menu:

- **Insert Booking Link ▸** the login's appointment schedules by name, with their length. The link goes in at the caret.
- **Propose Meeting Times…** starts a proposal with To and Cc in the main window.

Both are only there where the server has them and there is something to insert.

**Send later** has "Before your meeting with Sookie – Thu 09:00", an hour before it starts, and "After …"
when it ends, for the next meeting within two weeks that a recipient is in.

### People

- A team has **Schedule Meeting**: the editor with every member whose address is known. Under it, how many
  are left out because it is not. The user, and people who have not joined yet, are not counted.
- A birthday opened in the agenda or the calendar has **Show Contact** and **Write**. Only when the contact
  is on this Mac, and Write only when it has an address.

### Away

- An all-day event of the user's own whose title says that they are away ("Vacation", "Out of office",
  "Urlaub", "Congés", …) has **Set Autoresponder…** when opened: the autoresponder's settings for the same days, switched on. The
  words are the user's to write, and nothing is saved before **Save autoresponder**. Not offered for an account
  without an autoresponder, one that follows the system's absence, one already set for these days, and when
  the event is over.
- After saving an autoresponder with a last day: **Add to Calendar…**, the editor with an all-day event of the
  same days. Not offered when the calendar has such an event.

## Notifications and the Dock badge (WS-41)

Notification Center banners for new mail and for the Mail app's Nextcloud notifications, and
the Dock icon's unread badge. Everything reads the mirror
([ADR-0098](../decisions/0098-new-mail-notifications-gate-on-the-inbox-enumeration.md)).

**Permission.** Asked once, at the first launch (alert and sound). Refused, the app works the
same without banners; nothing in the app nags about it.

**New mail.** One banner per unread message the sync puts in an inbox, once that inbox's first
enumeration has finished — the first sync of an account, and a later re-download of the whole
inbox, never notify. Title: the sender's name (or address); body: the subject, or "No subject".
Banners of one thread stack together. More than five new messages in one sync pass of an
inbox give one banner instead: the account's address, "*N* new messages"; clicking it selects
that inbox.

**Show previews.** The app sets nothing of its own: with System Settings ▸ Notifications ▸
Nextcloud Mail ▸ Show previews set to *Never* (or *When Unlocked* on a locked Mac) the system
shows "New message" instead of the sender and subject: the categories set
`hiddenPreviewsBodyPlaceholder` and deliberately not `hiddenPreviewsShowTitle`, because the
title is the sender. That is the UserNotifications contract, not a measurement — an unsigned
development build is refused notification permission, so it could not be observed on screen.

**Actions** on a message banner: **Archive** (only when the account has an archive mailbox),
**Mark as read**, **Reply**. Archive and Mark as read are queued exactly as the toolbar's are,
so they work offline and show in the mirror at once. Reply brings the app forward and opens
the composer replying to the sender. Clicking the banner opens the message in its own window.

**When nothing is shown.** No banner while a main window is key *and* shows that inbox — the
inbox itself, Unified inbox or Priority inbox; the message is on screen already. Another
window key, another app frontmost or another mailbox selected: the banner is shown, even while
the app is frontmost. Read messages and drafts never notify.

**Nextcloud notifications.** Every five minutes per signed-in login the app reads the server's
notifications and keeps those of the Mail app (`app == "mail"`: mailbox nearly full, a
delegation). Each is shown once, as the server words it — title the subject, body the message —
and clicking it opens its link in the browser. Nothing is dismissed on the server: the web's
notification bell keeps it until the user dismisses it there, as the web client does. A server
without the notifications app (the route answers 404) is asked again only after the Mac wakes
or the app relaunches; any other failure keeps quiet until the next poll.

**Dock badge.** The unread count over every account's inbox — the same numbers the sidebar
shows next to each inbox, added up. No badge at zero.

## System integration (WS-42)

Nothing here draws its own window: every integration ends in a composer or a selection the
user already knows. The calendar's share is in
[a section of its own](#event-reminders-and-the-calendar-in-macos-ws-58), with two small windows.

**Links the app opens.** The app registers `mailto:` and `ncmail:` (Info.plist).

| Link | Result |
| --- | --- |
| `mailto:…` (from any app, once Nextcloud Mail is the default mail app — WS-38's button) | A new composer with every field the URL carries (`to`, `cc`, `bcc`, `subject`, `body`), the account the one on screen |
| `ncmail://open/<Message-ID>` (WS-30's "Copy direct link") | The main window comes forward, the sidebar selects the message's mailbox and the list selects the message; in the list layout it opens in place. Several copies (one message in two mailboxes): the newest. No main window: the message opens in its own window. A Message-ID the mirror does not have: nothing happens |
| `ncmail://message/<id>` (a widget row) | The same selection, by local id |
| `ncmail://shared/<item>` (the Share extension) | A composer for the shared item |

A link that arrives with the launch is handled after the saved selection is restored, so the
link wins.

**Spotlight.** Messages appear as email items — subject as the title, the preview as the
description, the sender as author — and contacts as contact items with their addresses. The
newest 5 000 messages across every mailbox are in Spotlight, and every contact card (not
groups) of every signed-in login (ADR-0099). A message deleted, moved past the newest 5 000, or
a login signed out leaves Spotlight. Opening a message result selects it as a link does;
opening a contact selects its address book in that login's Contacts section, then the card.

**Widgets.** Two widgets, small, medium and large: **Important** and **Unread**, each listing
the newest messages of that kind across every inbox — sender (semibold when unread) and
subject, one line each. Small shows 2, medium 3, large 7. Clicking a row opens the message.
Empty: "No important messages" / "No unread messages"; before the app has ever written a
snapshot: "Open Nextcloud Mail to sign in". The widgets are as fresh as the last sync pass that
changed inbox rows (ADR-0071).

**Share extension.** "Nextcloud Mail" in the share menu of Finder, Safari and any app that
shares files, images, a web page or text. Choosing it shows nothing of its own: the files are
copied, and Nextcloud Mail opens a new composer with them attached, the page's URL and any text
in the body, and the shared title as the subject. If the app was not running and the hand-off
link is lost, the composer opens on the next launch.

**Services.** Services ▸ "New Nextcloud Mail message with selection": a new composer with the
selected text as the body. With nothing selected macOS greys the item out.

## Event reminders and the calendar in macOS (WS-58)

### Reminders

Every reminder of the next 48 hours is handed to macOS, so it comes on time, offline, and after the
app has quit. At most 64 at once, the earliest first; the rest follow as those pass
([ADR-0252](../decisions/0252-reminders-ring-for-whom-the-server-rings.md)).

```
┌──────────────────────────────────────────────┐
│ ▦  Menu tasting                        now   │
│    10:00 – 11:00 · Kitchen                   │
│                                  [Options ▾] │
└──────────────────────────────────────────────┘
      Join · Snooze for 10 Minutes · Open · Open Thread · Running Late
```

- **Title:** the event's. **Text:** when, and where. The day is added when it is not the day the
  reminder comes. With "Show previews" off, macOS shows "Event reminder".
- **Join** when the event has a call link. It opens in the browser.
- **Snooze** rings again after 10 minutes (an option: 5, 10, 15, 30 or 60).
- **Open**, or clicking the reminder, opens the event.
- **Open Thread** when a mirrored message carries the event's invitation, or the event was made from
  a message.
- **Running Late** when there are other people and the login has a mail account: a new composer to
  everybody but the user, "Re: Menu tasting", "I am running late and will join as soon as I can."
  Nothing is sent by itself.

**What does not ring:** a declined or cancelled event, a completed or cancelled task, a muted
calendar, an email alarm, and calendars the server does not ring for either: subscriptions, a
delegator's, and those shared without the right to edit. A hidden calendar does ring, as on the web.
An event in two calendars rings once. The server's own reminder notifications are not shown.

**When the plan changes:** after a sync or an edit that touched an event with a reminder, on waking,
in another time zone, and every day. An event that moved takes its snoozed reminder away. Signing
out removes that login's reminders, also the ones already in Notification Centre.

**Off** is an option. It removes what is planned.

### Quiet during meetings

An option, off at first. While an event is running, new mail shows no banner. When it ends there is
one: "While you were busy", "7 new messages". Meetings back to back count as one. Mail that was read
or moved in the meantime is not counted, and if nothing is left there is no banner. The Dock badge
goes on counting.

What makes the user busy: an event with a time, in a shown calendar of their own, or one they
accepted. Not all-day events, not events shown as free, tentative, declined or unanswered, not
tasks ([ADR-0253](../decisions/0253-only-a-meeting-you-are-in-holds-mail-back.md)).

### Widgets

Beside Important and Unread:

| Widget | Shows |
| --- | --- |
| **Upcoming Events** | The next events of two weeks: a bar in the calendar's colour, title, when. Small 2, medium 3, large 7. "No upcoming events" |
| **Today** | The next event with its place, then the number of unread messages and the newest ones. Small and medium; small shows the event and the number. "Nothing else today" when the next event is on another day, with that event under it |

An event leaves the widget when it ends, also when the app is not running. Cancelled and declined
events, tasks and hidden calendars are not there. Clicking an event opens it. macOS hides titles and
senders in both the old and the new widgets where it hides private content, such as on a locked Mac.

### Spotlight

Events of shown calendars, a year back and a year ahead, by title, place and people. A result opens
the event. Hiding a calendar or signing out takes its events out of Spotlight.

### Opening an event from outside

From a reminder, a widget, Spotlight or a link: the full calendar opens on the event's day, and the
event opens as if it had been clicked. A link that names a series without a date opens the next one.

**The web calendar's links** (`…/apps/calendar/edit/…`, `…/apps/calendar/object/…`) in a message open
the event here when the link is to a signed-in server and the event is on this Mac. Otherwise the
browser opens, as before.

### Opening a calendar file

`.ics` files can be opened with the app: Finder ▸ Open With, a drop on the Dock icon, or Share. The
app never makes itself the default for them.

```
┌ Import Events ───────────────────────────────────────┐
│ holidays.ics                                         │
│ Import into  [● Personal                          ▾] │
│ ──────────────────────────────────────────────────── │
│ [x] New Year's Day              Fri 1 Jan 2027       │
│ [x] Stand-up                    Mon 4 Jan, 09:30     │
│     Repeats                                          │
│ [ ] Menu tasting                Thu 14 Jan, 10:00    │
│     Already in this calendar. Importing replaces it. │
│ ──────────────────────────────────────────────────── │
│ 2 of 3 selected              [Cancel]   [Import 2]   │
└──────────────────────────────────────────────────────┘
```

- An event whose UID a calendar of that login already has starts unselected and says where it is.
  In the chosen calendar it would be replaced, elsewhere there would be a second copy. The user
  decides per event.
- A task needs a calendar that takes tasks; in another one it cannot be selected and says so.
- "2 of these events have attendees. Your server may send them invitations." when that is so.
- Importing shows progress, can be stopped, and works offline.
- A file that is not a calendar, is empty, is larger than 10 MB or holds more than 5,000 events says
  so and imports nothing.

### Subscribing from a link

A `webcal:` or `webcals:` link opens a window with the address, a name (the host, to change) and,
with several logins, the account. **Subscribe** adds it; nothing happens before that. A link that is
already subscribed to says so.

### New event from any app

- **Services ▸ New Nextcloud Event with Selection**, for selected text, and for files in Finder.
- **Share ▸ Nextcloud Event**, for text, a web page or a file.

Text gives the title (its first line), the notes, and the first date found in it. A web page gives
the title and its address. A `.ics` file opens the import window; another file gives its name, and
its text if it is a text file. All of it goes to the event editor, and nothing is created before the
user saves ([ADR-0223](../decisions/0223-a-share-extension-of-its-own-for-events.md)).

## Working in the calendar (WS-52)

The same in the full calendar and in the agenda panel's day, except where it says so.

### Changing events with the pointer

Dragging an event moves it, dragging an end changes its length, dragging over empty time makes a new
one. The grid's own rules are [above](#calendar-grid-ws-48); this is what happens after the drop.

**Who may.** The web's rule. An event moves when its calendar can be written and the user organises it,
or nobody does. In a calendar somebody delegated, that person's events move too. Everything else has no
handles and the pointer does not change: an invitation, a subscription, birthdays, and a series this
app cannot expand.

**At once, or after a question.** An event nobody else is in, and that does not repeat, moves at once.
Otherwise a question stands between the drop and the change, and the event is already drawn in its new
place behind it:

```
        Move “Menu tasting”?
  Thursday 14 January, 11:00 to 12:00
  Sookie St. James and Luke will be emailed,
  and asked to answer again.

  [ This Event ] [ This and All Future Events ] [ All Events ]   [ Cancel ]
```

- The scopes are the ones `ICalendar.scopes` offers. The first date of a series offers only all of
  them, and the question says why. A date that was changed on its own is asked nothing about scope.
- **All Events** moves every date by the same distance, also when a later date was dragged. A weekly
  meeting dragged from Monday to Tuesday is on Tuesdays afterwards
  ([ADR-0205](../decisions/0205-a-dragged-series-moves-as-a-whole.md)).
- A repetition that cannot follow, such as "the first working day", offers this event alone. On its
  first date that is nothing, and the app says that it cannot be dragged.
- Who is emailed: the other attendees by name, up to three, then "and 4 others". Nobody when the event
  is over, because the server does not write then. An event that does not repeat has **Move** in place of
  the scopes. Return is the first button, the answer that changes least.
- Cancel and Escape put the event back.

**Undo.** A line at the bottom of the grid says what happened, “Stand-up” moved to Thu 14 Jan, 10:00,
with **Undo**, for ten seconds. `⌘Z` and `⇧⌘Z` do the same while the calendar is in front; a change
made in the agenda panel is on mail's stack
([ADR-0206](../decisions/0206-a-drag-asks-only-when-others-notice.md)). Undoing "this and future" joins
the series again. What somebody else changed in between stays.

**When it cannot be saved**, an alert says so and the event is where it was.

**Creating** opens the event editor on the range. While there is no editor nothing opens, and the range
stays selected.

**Dropping from outside.** A message makes a new event with its subject, its people and a link to it.
Text makes one with its first line as the title and the rest as notes. A task from the panel gets that
time as its due time, or that day in the month, the year and the all-day area.

### Tasks

Tasks with a date are among the events, with a box. Completed ones are ticked and struck through.
They move like events.

**A click** opens the task in the Tasks app in the browser, where the server has it. Return does the
same. Without it, a click shows the summary.

**Unscheduled tasks.** When there are open tasks without a date, the toolbar has a button for them. It
opens a panel at the trailing edge of the grid: each task with its calendar's colour, by calendar, then
by title. Dragging one onto the grid gives it that time and it leaves the panel. The panel closes with
the last one.

### Deck cards

A Deck board is a calendar and its cards are tasks. A click shows the card: title, due date, board,
labels, description, and **Open in Deck** and **Show Board** where the server has Deck.

### Searching the calendar

A field in the toolbar, `⌘F` while the calendar is in front. While something is in it:

- the grid shows only what matches, as on the web: **any** of the words, anywhere in the title, place,
  description, organiser or attendees, whatever the case or accents;
- a panel at the trailing edge lists every match on this Mac, whatever its date: the next ones first,
  then the past ones, newest first. A click goes to that day and shows the event.

Tasks without a date that match are between the two. Escape clears the field and gives the keyboard back
to the grid.

**From mail.** Searching **All Mail** (`⌘⇧F`) also lists up to three events above the messages, with
their next date, and **Show All in Calendar** when there are more. A click opens the calendar there.

### When two changes collide

An event whose change is waiting for the user has a warning sign in the grid and says "Needs your
decision" to VoiceOver. Its summary has **Choose…**. The footer says "1 calendar change needs your
decision" with **Review…**, before anything else it could say, and that lists all of them.

| What happened | Shown | Choices |
| --- | --- | --- |
| Moved here and elsewhere | Both times, "Yours" and "On the server" | Keep Mine, Use the Server’s |
| Changed here, deleted elsewhere | Yours | Create Again, Delete |
| Changed again while saving | Both times | Keep Mine, Use the Server’s |
| The calendar has this event already | Both times | Update It, Discard Mine |
| Refused | Yours | Try Again, Discard |

Nothing is chosen by closing the sheet.

### The keyboard

The grid has the keyboard as soon as the full calendar opens, so the arrows work without a click.
Opening the agenda panel leaves the keyboard in the message list.

### What the styles mean

A button in the toolbar shows the legend of the event styles.

## Appointments and meeting proposals (WS-57)

Two ways to let others pick the time. Both belong to a Nextcloud login, are kept by the server and are
shown only where its Calendar app has them.

### In the calendar's sidebar

Under the calendars, for each login:

- **Appointment schedules**, by name. A click opens the form. The menu of a row (right click, or the
  button that appears with the pointer) has Preview, Copy Link, Duplicate, Edit… and Delete….
- **Meeting proposals**, with how many of the people answered ("2/5"), and a tick once all did. A click
  shows the answers. The menu has Show Answers, Edit… and Delete….

The heading of each has a **+**. With nothing in it, the section says so in one line. The toolbar has a
**New** button with New Event, New Appointment Schedule… and New Meeting Proposal…, by account where
there are several.

The server uses the login's email address to invite. Without one the section has one line that opens the
personal settings in the browser.

### Appointment schedule

A sheet with one column of fields, in the web's order.

| Field | Notes |
| --- | --- |
| Name | Needed |
| Location | Disabled while a Talk conversation is made for each booking |
| Create a Talk conversation | Only with Talk |
| Description | |
| Duration, and a start every | Minutes, at least 1; 5 minutes to an hour |
| Booking calendar | Writable ones for events. If the chosen one is gone, the first one |
| Also busy when | Other calendars whose events block a time. The booking calendar always does |
| Who can find it | "Private – only with the link", or "Public – on your profile page" |
| Weekly hours | Any number of stretches a day, in the time zone shown under them. A new schedule starts with the working hours from the personal settings, or Monday to Friday, 9 to 17 ([ADR-0251](../decisions/0251-a-new-schedule-starts-with-the-working-hours.md)) |
| Time before and after | Off, or 5 minutes to an hour |
| Shortest notice | None to a week |
| Most bookings per day | Empty is no limit |
| How far ahead | Off, or a week to a year |
| First and last day | Off, or a date. The server knows them, the web's form does not show them |

**Save** creates it, **Update** changes it. Afterwards the sheet says so and offers **Preview** and
**Copy Link**. Deleting asks first, because the link stops working at once.

### Meeting proposal

**The answers.** Title, description, place, length, "2 of 5 people answered", and a table: the times in
rows, by day, the people in columns, and in each cell Yes, Maybe, No or nothing yet, as a symbol with a
name for VoiceOver. At the end of each row **Create Meeting…** asks once more and then makes the event in
the default calendar, invites everybody and ends the proposal.

**The form.** Leading: title, description, place or a Talk conversation, length, "Notify me when people
answer", people with required or optional (until it is sent: the server keeps that), the times. Trailing: a week or a day of the user's calendar.
A drag or a double click adds a time of the chosen length, a time can be dragged elsewhere. A date field
does the same for the keyboard. Times in the past are refused.

**People** are found as [in an event](#who-is-invited): contacts, users, teams, contact groups, any
address. A group or team is added as its members. Whoever has no email address cannot be chosen.

**When they are busy** stands in the calendar beside the user's own events, and in words in the form:

| | In the calendar | Under the person | Under each time |
| --- | --- | --- | --- |
| Busy, maybe, away | The stretch, with the name and the word | "Busy at times" | "Sookie is busy at this time." |
| Free | Nothing | "Free on the days shown" | "Everyone is free at this time." |
| Asking | A bar over the days shown, "Rory: Asking…" | "Asking…" | "Asking when everybody is free…" |
| Not known | A bar over the days shown, "Luke: Times not known" | "Times not known" | "Times not known: Luke" |

Not known is never shown as free. Only the week in the calendar and the one after it are asked about; a
time on another day says "Show it in the calendar to see who is free." The times the server holds for the
proposal itself do not count ([ADR-0238](../decisions/0238-a-proposals-own-times-are-not-busy.md)).

It needs a title, a length, one person and one time. The line above the buttons says who gets an email.
The server refuses HTML in the texts, so the form does too.

### No connection, and too many requests

Lists and answers stay readable. The forms are disabled and say "You are offline"; what was typed stays.
Where the server's limit is reached (ten changes a minute, ten new schedules in twenty minutes), the form
stays open and says until when.

## Managing calendars (WS-55)

Everything here starts in the calendar list, and is in the menu bar as well.

### Where to find it

```
┌ My calendars                [+] ┐      ┌ + ───────────────────────────┐
│ ☑ Personal               ♪  … │      │ New Calendar…                │
│ ☑ Dragonfly Inn          ⚭  … │      │ New Subscription…            │
│ Shared with me                  │      │ Public Holidays…             │
│ ☑ Kitchen                   … │      ├──────────────────────────────┤
│ Subscriptions                   │      │ Import Events…               │
│ ☑ School holidays           … │      └──────────────────────────────┘
│                                 │
│ 🗑 Trash Bin                    │
│ ⚇ Delegates                     │
└─────────────────────────────────┘
```

- Every calendar has a `…` button, and the same menu on a right click: **Edit…**, **Share…**, **Copy
  Public Link**, **Copy Internal Link**, **Export…**, **Import Events…**, **Move Up**, **Move Down**, and
  **Delete…**, **Unsubscribe…** or **Leave…**. What does not apply is not there.
- A small sign before the button: a crossed bell for muted reminders, else a share sign when it is
  shared or published. Both are in the tooltip and in what VoiceOver says.
- Dragging a calendar changes its place within its group. Every device follows. Delegated calendars
  cannot be moved: their order is the delegator's ([ADR-0230](../decisions/0230-the-order-of-delegated-calendars-is-not-ours.md)).
- **Trash Bin** is missing where the server has it switched off, **Delegates** where the server has no
  delegation.
- **File ▸** New Calendar…, New Calendar Subscription…, Import Events…, Export Calendar ▸. **Calendar ▸**
  Trash Bin…, Delegates…. They are for the calendar window in front.

### New calendar

Name, colour, "Also holds tasks", and the account when there are several. Whether it holds tasks cannot
be changed later, and the sheet says so. The colour follows the name, as on the web, until one is
picked. Works offline.

### New subscription

An address, `http:`, `https:`, `webcal:` or `webcals:`. **Continue** opens the same review as
[clicking such a link](#subscribing-from-a-link). Anything else says what an address looks like.

**Public holidays** is the web app's list, with a filter field. Each has **Subscribe**, or says that it
is there already. Under the list: who provides it, and that the server gets it from thunderbird.net.

### Editing

```
┌ Edit “Dragonfly Inn” ────────────────────────────────┐
│ Name    [Dragonfly Inn                             ] │
│ Colour  ● ● ● ● ● ● ● ●   Other colour [▢]           │
│ [ ] Never show me as busy                            │
│ [ ] Mute reminders                                   │
│ Default reminder   [15 minutes before             ▾] │
│ For all-day events [1 day before at 09:00         ▾] │
│ New events in this calendar get these reminders.     │
│                                 [Cancel]   [Save]    │
└──────────────────────────────────────────────────────┘
```

Only what was changed is written, and it works offline. "Never show me as busy" is only for the user's own
calendars, "Mute reminders" and the default reminders only where the server has them. A calendar that
somebody shared is renamed and recoloured for the user alone; one that somebody delegated is changed for
the delegator too, and the sheet says so.

### Sharing

```
┌ Share “Dragonfly Inn” ───────────────────────────────┐
│ [Search for people, groups or teams                ] │
│   Sookie St. James  sookie@example.com      [Share]  │
│ ──────────────────────────────────────────────────── │
│ Michel Gerard              [Can view ▾]  [Remove]    │
│ Front desk (group)         [Can edit ▾]  [Remove]    │
│ Who can edit also sees confidential events.          │
│ ──────────────────────────────────────────────────── │
│ Public link                                          │
│ Anyone with the link can see this calendar.          │
│ [Copy Link] [Copy Subscription Link] [Copy Embed Code]│
│ [Email Link…]                  [Delete Public Link…] │
│ ──────────────────────────────────────────────────── │
│ Internal link, for other calendar apps  [Copy]       │
│                                             [Done]   │
└──────────────────────────────────────────────────────┘
```

- Each change goes to the server at once. While one is on its way its row waits; when it fails the
  sheet says so and shows what the server has. Offline the sheet says that sharing needs a connection,
  and its controls are off.
- A new share can view. Read-only calendars can only be shared for viewing.
- People on other servers are found by their whole address. Teams and other servers are only offered
  where the server has them.
- **Email Link…** has the server send it where the Calendar app is there. Without it, and without its
  public page, a new message with the subscription link opens.
- Deleting the public link asks first: it stops working for everybody who has it, and a new one will be a
  different one.

### Deleting, unsubscribing, leaving

Always asks, and says what is lost and for whom:

| Calendar | What it says |
| --- | --- |
| Own | How many events go, on every device; who else loses it; that the public link stops; how long it can be restored, or that it cannot |
| Subscription | Its events go from here. The original calendar does not change |
| Birthdays | The contacts stay |
| Shared by somebody | Nothing changes for the owner and the others. Only the owner can share it again |

After the answer it is gone from the list, and a line at the bottom of the list has **Undo** for ten seconds.
Until then nothing was sent, also when the app quits in between
([ADR-0231](../decisions/0231-a-deleted-calendar-waits-ten-seconds.md)). A delegated calendar cannot be
deleted here: it is somebody else's.

### Trash bin

Deleted calendars and events, the last deleted first: name, calendar, date, when it was deleted.
**Restore** and **Delete…** on each, **Empty Trash Bin…** for all. Both kinds of deletion ask. It says after
how many days the server deletes what is in it. What came from a calendar the user may only read has no
buttons, and a line says why. The list is the last one the server gave; offline it can be read and not
changed.

### Delegates

Who may act for the user: name, address, **Viewer** or **Editor**, **Revoke…**. A search field adds
somebody as a viewer or an editor. It says what a delegate can do: see every calendar of the user, and
as an editor also change events and answer invitations in their name.

### Import and export

**Import Events…** asks for one or more `.ics` files and opens
[the import window](#opening-a-calendar-file) for each, so every file has its own target. From a calendar's menu that calendar is chosen already.

**Export…** writes the calendar as it is on this Mac, so it works offline and holds changes that have not been
sent ([ADR-0232](../decisions/0232-a-calendar-is-exported-from-the-mirror.md)). A calendar that was not read yet says so.

## Calendar settings (WS-59)

A **Calendar** tab in the Settings window, after Messages, in the look of the other tabs. A change is
there at once, in every window. Closing the window saves nothing, because everything is saved already.

```
  GENERAL
  Time zone            [ Automatic (Europe/Berlin)          ⌄ ]
  Show the calendar beside mail                          (●)

  APPEARANCE
  Weekends                                               (●)
  Week numbers                                           ( )
  Limit the number of events shown in month view         (●)
  Declined events                                        (●)
  Density in day and week view               [ 30 minutes  ⌄ ]

  TASKS
  Tasks in the calendar                                  (●)
  Completed tasks                                        (●)

  EDITING
  Simple event editor                                    (●)
  Default reminder                           [ None        ⌄ ]
  Default reminder for all-day events        [ None        ⌄ ]
  Attachments folder            /Calendar          [ Choose… ]
    These choices are also saved for Nextcloud Calendar in the
    browser. Changes made there do not appear here.

  REMINDERS ON THIS MAC
  Show event reminders                                   (●)
  Snooze for                                 [ 10 minutes  ⌄ ]
  Hold back new-mail banners during meetings             ( )

  LORELAI ON CLOUD.EXAMPLE.COM
  Default calendar for invitations           [ ● Personal  ⌄ ]
  Birthday calendar                                      (●)
  Availability                           [ Open in Browser… ]
  CalDAV address                                     [ Copy ]
  Server address for iOS and macOS                   [ Copy ]
  Nextcloud 36.0.0, checked 3 minutes ago
                                    [ Check Server Features ]

  WHAT THE STYLES MEAN
  (the legend)                       [ Keyboard shortcuts: Show… ]
```

**Time zone.** Automatic is the Mac's, and follows it. A fixed one applies to everything that belongs to
the calendar: every view, the agenda panel, the editor and the zone of a new event, the invitation card
and the date found in a message, reminders, quiet during meetings, and the widgets. "Today" changes at
that zone's midnight. Mail's own dates, Send later and Snooze stay on the Mac's clock, and so does
Spotlight, which writes its dates itself.

**Completed tasks** is there only while tasks are shown. **Snooze for** needs reminders to be on.

**Default reminder.** A calendar's own default wins, as on the web.

**Attachments folder.** The Files picker, on the first login. The path is used for every login and is
made when it is missing.

**One section per login.** Default calendar: the login's own calendars that take events. Birthday
calendar: switching it off deletes the calendar, as on the web, and switching it on makes the server
write it again from the contacts. Both work offline and are sent later. Copy says "Copied" for a moment.

**Check Server Features** asks the server again what it can do. It turns while it asks, and is off while
offline. When there is no answer the line beside it says so and nothing changes.

**What is missing.** A login without a calendar app, or whose server was not checked yet, is not told
about the web's options. When no login has the app, the note says "Kept on this Mac." Without any
calendar, only the login sections are there: switching on the birthday calendar works then as well.

## People, free times, rooms and Talk (WS-54)

Part of the event editor. The quick editor has the people and their times; everything else is in all
details.

### Who is invited

```
 People                                              ⋯
 [ Add a person, team or address                      ]
   ✕ Luke Danes is busy at this time.
   ? Times not known: Taylor
   Suggested  [ Thu 14 Jan, 14:00 – 15:00 ]
              [ Fri 15 Jan, 9:00 – 10:00 ]
   [ Find a Time… ]
   Lorelai Gilmore
   Organizer   ✓ Free
   Sookie St. James                                 ⋯
   sookie@example.com
   ✓ Accepted   ✓ Free
   Luke Danes                                       ⋯
   – Will be invited   ✕ Busy
   ▸ Kitchen (4 members)                            ✕
```

- **Finding people.** Contacts, contact groups and addresses from mail come from this Mac while typing;
  users of the server follow. Teams are listed where the server has them. A complete address that nobody
  has is offered as it is. Return adds the first one, the arrows choose another, Escape closes the list.
  Whoever is invited already is not listed. A user of the server without an email address is listed and
  cannot be chosen, with the reason: the server can only invite addresses.
- **Groups and teams** are added with their members, as on the web, and shown folded. Removing one
  removes the members nobody else brought.
- **The ⋯ of a person:** chairperson, required, optional, not taking part; request a reply; remove.
- **The ⋯ of the section:** Email Attendees, which opens our composer, and Copy Attendees, a table for a
  spreadsheet.
- **The answer** has a sign and words: accepted, maybe, declined, delegated, no answer yet, will be
  invited, could not be delivered.
- **The organiser** is shown as soon as somebody is invited. In a delegated calendar that is the person
  who delegated it ([ADR-0225](../decisions/0225-in-a-delegated-calendar-the-user-is-its-owner.md)). In
  a shared calendar the user can choose between themselves and the owner, and whether the other one
  attends.
- When the organiser has no email address, nobody can be invited, and the section says so.
- An invitation from somebody else shows the people and offers no change.

### Whether the time suits them

Between the field and the people, who may be more than there is room for. For the time in the editor. Three
states, each with its own sign and words, never by
colour alone: **free**, **busy**, and **not known**. Not known is everybody outside this server, and
everybody while offline. An answer from before is shown until a new one comes. Somebody who told the
server they are away has a line: "Sookie is away, 10 to 17 January", and their replacement.

Suggested times are when everybody who is known is free: up to three, within a week, between 8:00 and
20:00 ([ADR-0227](../decisions/0227-suggested-times-stay-in-the-day.md)). A click changes the event's
time. Nothing moves by itself.

### Find a Time

A sheet with the calendar's grid, day or week.

```
 [ Today ] ‹ ›   11 – 17 January 2027                    [ Day | Week ]
 ┌───────────────────┬───────────────────────────────────────────────┐
 │ Suggested times   │        Mon 11  Tue 12  Wed 13  Thu 14  Fri 15 │
 │  Thu 14, 14:00    │ all-day ? Taylor: not known                   │
 │  Fri 15, 09:00    │ 09                              Sookie        │
 │ People            │ 10     Luke                    ┌ your time ┐  │
 │  ✓ Sookie   Free  │ 11     Luke                    └           ┘  │
 │  ✕ Luke     Busy  │                                               │
 │  ? Taylor   …     │                                               │
 └───────────────────┴───────────────────────────────────────────────┘
 Thursday 14 January, 10:00 to 11:00              [ Cancel ] [ Use This Time ]
```

- Every busy stretch has the person's name and says "busy", "maybe" or "away".
- The event is the dashed block. It is dragged and resized like any other, or dragged out anew.
- Whoever is not known is a bar over all the days that are shown, not an empty column.
- People can be added here too.

### Rooms and resources

Only where the server has any. The rooms of the event are listed with what is known: available, already
booked, will be booked when saved. While there is none, up to three free rooms with enough seats are
suggested. **Choose a Room…** opens the list: search, building, floor, seats and equipment, by building,
the free ones first, each marked free, booked or not known. The first room gives its address to an event
without a place.

### Talk

**Add Talk Conversation…** only where the server has Talk. It lists the conversations the user moderates
and offers a new one, public or private. The link goes into the place, or under the description when
there is a place already. After saving, the attendees are added to the conversation.

### Forwarding

**Allow forwarding**: Anyone, or Invited people, from Nextcloud 34, for events with attendees.
