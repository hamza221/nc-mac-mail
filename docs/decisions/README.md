<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Decision records

*Why the app is the way it is. One file per decision, numbered, never edited into
agreement — a decision that changes gets a new record that supersedes the old one, and the
old one stays.*

## Index

| # | Decision | Status |
| --- | --- | --- |
| [0001](0001-xcode-project-in-git.md) | Check an Xcode project into git rather than ship a pure SwiftPM app | Accepted |
| [0002](0002-app-password-login-flow-v2.md) | Authenticate with an app password obtained through Login Flow v2 | Accepted |
| [0003](0003-local-first-full-mirror.md) | Keep a complete local mirror and read from it always | Accepted — supersedes `plan/macos-client.md` "No local database" |
| [0004](0004-grdb-over-swiftdata.md) | GRDB.swift over SwiftData | Accepted |
| [0005](0005-offline-mutation-queue.md) | Queue mutations locally and replay them | Accepted |
| [0006](0006-data-at-rest.md) | Sandbox container plus FileVault, not an encrypted database | Accepted, with a named trigger to revisit |
| [0007](0007-subscribed-mailboxes-only.md) | Mirror subscribed mailboxes only | Accepted |
| [0008](0008-no-automatic-eviction.md) | No automatic eviction; the user manages storage | Accepted |
| [0009](0009-sanitised-html-not-raw-mime.md) | Store the server's sanitised HTML, not raw MIME | Accepted |
| [0010](0010-webview-scheme-handler.md) | Serve body images through a custom URL scheme | Accepted |
| [0011](0011-fts5-standalone-index.md) | FTS5 table holding its own copy of the text | Accepted |
| [0012](0012-read-and-triage-scope.md) | v1 is read and triage; no composer | Superseded by 0064 |
| [0013](0013-module-layout.md) | Four local packages plus one app target | Accepted |
| [0014](0014-singleton-enumeration.md) | Enumerate with `view=singleton`; thread locally | Accepted |
| [0015](0015-bounded-sync-window.md) | Bounded sync window plus periodic deep reconcile | Accepted |
| [0016](0016-warnings-as-errors-at-the-build-command.md) | Ask for warnings-as-errors at the build command, not in the manifests | Accepted |
| [0017](0017-file-system-synchronized-group.md) | The app target reads its sources from a synchronised folder | Accepted |
| [0018](0018-ad-hoc-signature-in-the-checked-in-project.md) | The checked-in project signs ad hoc | Accepted |
| [0019](0019-login-flow-verifies-the-mail-app.md) | `LoginFlow` proves the Mail app exists before reporting success | Accepted |
| [0020](0020-raw-json-in-a-wrapper.md) | Carry the server's JSON in a `RawBacked` wrapper, not in every model | Accepted |
| [0021](0021-one-message-flags-type.md) | One `MessageFlags` type for the envelope and the body | Accepted |
| [0022](0022-fixtures-by-path-not-bundle.md) | Tests read fixtures by path, not through `Bundle.module` | Superseded by ADR-0026 for `NCMailCoreTests`/`NCMailStoreTests`; still Accepted for `NCMailNetTests` |
| [0023](0023-store-records-are-not-wire-models.md) | Store records are their own types, and a write is narrower than a row | Accepted |
| [0024](0024-fts-deletes-in-a-trigger.md) | Delete the search index row from a trigger, not from Swift | Accepted |
| [0025](0025-rowid-tables-for-anything-observed.md) | Only unobserved tables may be `WITHOUT ROWID` | Accepted |
| [0026](0026-fixtures-through-a-dependency-free-target.md) | Fixtures through a dependency-free `NCMailFixtures` target | Accepted |
| [0027](0027-userdefaults-cache-for-the-launch-theme.md) | Cache the launch theme colour in `UserDefaults` for boot, `meta` for everything else | Accepted |
| [0028](0028-no-force-unwrap-even-in-tests.md) | No force unwrap anywhere, including tests — `#require` instead | Accepted |
| [0029](0029-app-test-target-borrows-its-modules-from-the-host.md) | The app's test target borrows its modules from the host app | Accepted; its workaround removed by ADR-0034 |
| [0030](0030-stage-one-owns-its-cursor.md) | Stage 1 owns its cursor — envelopes commit first, and priming never moves it | Accepted |
| [0031](0031-conditions-pushed-power-read.md) | The app pushes the network path into the mirror; the mirror reads the power state itself | Accepted |
| [0032](0032-body-text-is-not-kept-twice.md) | `messageBody.rawJSON` drops the `body` field | Accepted — narrows ADR-0020 |
| [0033](0033-accounts-have-a-local-identity.md) | Rows the server numbers get a local id and keep the server's as `remoteId` | Accepted |
| [0034](0034-the-store-returns-its-own-sequence.md) | `NCMailStore` returns its own `AsyncSequence`; no GRDB type crosses its boundary | Accepted |
| [0035](0035-sync-has-its-own-concurrency-limit.md) | The sync engine has its own concurrency limit and does not draw on the body budget | Accepted |
| [0036](0036-sort-order-decides-the-cursor.md) | The server-side sort order decides what a cursor means, and the tail scan needs newest-first | Accepted |
| [0037](0037-the-queue-is-read-twice-around-the-sync-write.md) | The operation queue is read twice around a sync write, until the store can read it inside one | Accepted, with a named replacement |
| [0038](0038-the-message-view-observes-the-thread.md) | The message view observes its thread, because the store cannot observe one body | Superseded by ADR-0045 |
| [0039](0039-a-rendered-message-holds-only-urls-we-would-fetch.md) | A rendered message holds only URLs we would fetch | Accepted |
| [0040](0040-list-view-is-remembered-per-app.md) | Threaded or flat is remembered once for the app, not once per account | Accepted |
| [0041](0041-unread-is-the-threads-unread-count.md) | A row is unread when its thread has unread messages, in both views | Accepted |
| [0042](0042-the-list-watches-one-mailbox-through-its-account.md) | The message list watches one mailbox through its account's mailbox observation | Superseded by ADR-0045 |
| [0043](0043-the-queue-names-the-storage-it-needs.md) | The mutation queue talks to a protocol, because `NCMailStore` has no queue DAO | Superseded by ADR-0045 |
| [0044](0044-the-queue-type-is-not-called-operationqueue.md) | The queue type is `MutationQueue`, not `OperationQueue` | Accepted |
| [0045](0045-the-store-grows-the-queue-dao-and-the-readers.md) | `NCMailStore` grows the queue DAO and the four readers the views worked around | Accepted — supersedes 0038, 0042, 0043 |
| [0046](0046-mailboxtree-takes-its-own-row-type.md) | `MailboxTree` takes its own row type, not `NCMailCore.Mailbox` | Accepted |
| [0047](0047-the-account-row-starts-the-engine.md) | The account row starts the engine, not the Keychain entry | Accepted |
| [0048](0048-one-footer-for-every-account.md) | The status footer adds every account's progress into one line | Accepted |
| [0049](0049-the-arrow-keys-stay-with-the-list.md) | `↑` and `↓` stay with the list; every other shortcut is a menu item | Accepted |
| [0050](0050-an-unavailable-action-says-why-in-the-menu.md) | An unavailable action says why in the menu, because a disabled button cannot | Accepted |
| [0051](0051-triage-owns-its-undo-manager.md) | Triage owns its `UndoManager`, and undo is the inverse operation | Accepted |
| [0052](0052-move-is-a-popover-because-a-menu-cannot-hold-a-field.md) | Move ▾ is a popover, because a menu cannot hold a filter field | Accepted |
| [0053](0053-settings-builds-its-own-short-lived-coordinators.md) | Settings builds its own short-lived sync objects rather than reaching into `AccountEngine` | Accepted |
| [0054](0054-the-passwords-are-read-off-the-main-thread.md) | Keychain attributes at launch, passwords off the main thread | Accepted |
| [0055](0055-the-search-field-cannot-reach-the-fts5-grammar.md) | The search field cannot reach the FTS5 grammar | Accepted |
| [0056](0056-search-results-are-flat-and-ranked.md) | Search results are a flat ranked list, whatever the list is set to | Accepted |
| [0057](0057-search-borrows-the-message-list.md) | Search borrows the message list instead of drawing its own | Accepted, with one thing still owed |
| [0058](0058-the-sidebar-opens-settings-through-userdefaults-and-a-selector.md) | The sidebar opens Settings through a `UserDefaults` key and an AppKit selector | Superseded by 0062 |
| [0059](0059-keychain-items-carry-a-security-domain.md) | Keychain items carry a security domain, and every query filters on it | Accepted |
| [0060](0060-unread-counts-come-from-the-mirror-once-complete.md) | A mailbox's unread count comes from the mirror once the mirror is complete | Accepted |
| [0061](0061-avatars-are-fetched-into-the-mirror-by-sync.md) | Avatars are fetched into the mirror by a sync worker, through the server's image route only | Accepted |
| [0062](0062-the-sidebar-opens-settings-with-opensettings.md) | The sidebar opens Settings with `openSettings`, and the tab is bound to its key | Accepted |
| [0063](0063-printing-uses-an-offscreen-web-view.md) | Printing builds its own offscreen web view, with the live view's configuration | Accepted |
| [0064](0064-v2-parity-scope.md) | v2 is parity with the Nextcloud Mail web client's user surfaces, plus Contacts | Accepted — supersedes 0012 |
| [0065](0065-native-rich-text-editor.md) | The composer is a TextKit 2 `NSTextView` this app owns, serialising to HTML itself | Accepted |
| [0066](0066-drafts-and-outbox.md) | Drafts are local rows synced to the server's draft API; sending goes through the server outbox | Accepted — send sequence refined by 0083 |
| [0067](0067-server-results-are-rows.md) | Server-computed results are cached rows | Accepted |
| [0068](0068-settings-commands.md) | Settings the server must validate are online-only commands | Accepted |
| [0069](0069-contacts-same-database.md) | Contacts use the same database and the same five modules, keyed by Nextcloud login | Accepted — 412 rule refined by 0082 |
| [0070](0070-contacts-sidebar-section.md) | Contacts appear as a sidebar section, under the mail accounts | Accepted |
| [0071](0071-widgets-read-snapshot.md) | Widgets read a snapshot file in the app group, never the database | Accepted (WS-42) |
| [0072](0072-local-first-autocomplete.md) | Recipient autocomplete is local-first | Accepted |
| [0073](0073-editor-canonical-html.md) | The editor serialises one canonical HTML form, and import makes any input canonical | Accepted |
| [0074](0074-editor-triggers.md) | Editor triggers are one session API; `:` opens the system emoji palette | Accepted |
| [0075](0075-lossless-raw-line-retention.md) | vCard and iCalendar properties keep their unfolded original line; untouched properties re-emit it | Accepted |
| [0076](0076-sync-truncation-is-a-flag.md) | A truncated sync-collection is a flag on a successful result, not an error | Accepted |
| [0077](0077-a-202-with-the-success-envelope-is-success.md) | A 202 carrying the success envelope is a success, not a sync in progress | Accepted |
| [0078](0078-flags-come-from-apis-or-default-on.md) | Server flags come from user-readable APIs or default to on; the web page is never scraped | Accepted |
| [0079](0079-a-login-table-roots-instance-state.md) | A `login` table is the local identity for instance-scoped state, and sign-out is two cascade roots | Accepted |
| [0080](0080-recorder-scratch-lifecycles-and-send-to-self.md) | The fixture recorder mutates only scratch objects, and sends only to the account itself | Accepted |
| [0081](0081-queued-rows-are-keyed-by-server-id.md) | Queued v2 settings rows are named by server id; offline creates get negative placeholders | Accepted |
| [0082](0082-contact-writes-reapply-per-property.md) | A contact write that meets a 412 reapplies the edited properties once; local wins a same-field race; a second 412 parks a conflict row | Accepted — refines 0069's 412 rule |
| [0083](0083-send-converts-the-server-draft-in-place.md) | A send converts the server draft in place, with `sendAt` pinned, and its state lives on the draft row | Accepted — refines 0066's send sequence |
| [0084](0084-the-shell-starts-logins-before-accounts.md) | The shell starts a login's engines before its accounts', stops them in reverse, and restores the local selection before the server's start mailbox | Accepted |
| [0085](0085-thread-mode-expands-one-message-at-a-time.md) | Thread mode expands one message at a time; whole-thread print is one document and the scheme handler takes a context per message | Accepted — refines 0063 |
| [0086](0086-a-provisioned-account-that-cannot-connect-is-disabled.md) | A provisioned account whose connection test fails is the sidebar's disabled row | Accepted |
| [0087](0087-files-actions-are-online-commands-with-row-results.md) | Files share links and image embeds are online-only commands whose results are `serverResult` rows; Files attachments are `cloud` draft attachments | Accepted — applies 0067/0068 |
| [0088](0088-list-layout-preferences-follow-the-first-login.md) | The list's layout preferences are read from the first login and written to every login; the selection lives in the list model | Accepted |
| [0089](0089-composer-keeps-signature-and-quote-outside-the-editor.md) | The composer keeps the signature and the quote outside the editor, and hides its window during a send | Accepted |
| [0090](0090-editing-an-outbox-entry-converts-it-to-a-local-draft.md) | Editing an outbox entry converts it to a local draft | Accepted |
| [0091](0091-app-settings-scope.md) | App settings: switches are read from the first login and written to every login; server-scoped lists follow a picked login; feature-gated tabs stay visible | Accepted — extends 0088 |
| [0092](0092-contact-favourites-are-a-dav-dead-property-refreshed-each-pass.md) | Contact favourites are web Contacts' `nc:favorite` DAV property, refreshed by a Depth-1 listing every pass | Accepted |
| [0093](0093-a-calendar-write-whose-uid-exists-updates-the-servers-copy.md) | A `calendarPut` refused with CalDAV `no-uid-conflict` is written once more onto the server's copy of that UID, without `If-Match`; a second 409 parks | Accepted |
| [0094](0094-oauth-account-setup-polls-the-connection-test.md) | OAuth account setup observes completion by polling the connection test; closing the window deletes the temporary account | Accepted |
| [0096](0096-address-book-import-and-merge-are-queued-card-writes.md) | Address-book management, vCard import (one `contactPut` per card; a UID in the book updates it) and merge (one put + one delete) are queued writes; export is written from the mirror; social auto-update is a per-Mac on-view switch | Accepted |
| [0097](0097-teams-are-mirrored-rows-and-online-commands.md) | Teams: one `teams` server-result row is the Circles capability gate and the `team`/`teamMember` refresh; team edits are online-only commands that refresh before answering; Shared items filters the files_sharing listings; the org chart is computed from `X-MANAGERSNAME` | Accepted |
| [0098](0098-new-mail-notifications-gate-on-the-inbox-enumeration.md) | New-mail banners: per inbox, the gate is `envelopesComplete` and the watermark the highest local id at that moment; more than five at once become one summary; suppressed when the key main window shows that inbox; Mail-app Nextcloud notifications are shown once each and never deleted on the server | Accepted |
| [0099](0099-spotlight-indexes-the-newest-window-of-the-mirror.md) | Spotlight mirrors the newest 5 000 messages and every contact card, diffed from store observations; envelope fields only | Accepted |
| [0100](0100-app-group-and-extension-targets.md) | Team-prefixed app group `$(TeamIdentifierPrefix)com.nextcloud.mail.macos` (no profile under ad-hoc signing); extensions signed ad hoc like the app and embedded by it; `NextcloudMailShared/` compiled into all three | Accepted |
| [0101](0101-an-answered-invitation-shows-its-buttons-again-once-sent.md) | An invitation answered here shows its answer while it is queued and Accept/Decline again once sent, because calendar objects are not mirrored; mirroring them is the revisit trigger | Accepted |
| [0102](0102-no-not-grouped-contacts-entry.md) | The Contacts sidebar has no "Not grouped" entry; a `ContactsScope.notGrouped` case is the revisit trigger | Accepted |
| [0103](0103-the-test-host-launches-inert.md) | A hosted test run launches inert: in-memory mirror, no `AppSession.start()`, so no Keychain consent prompt and no real engines under the suites | Accepted |
| [0104](0104-one-fold-for-the-avatar-key.md) | The avatar key is SQLite's `lower()` of the address, computed by SQLite | Accepted |
| [0105](0105-removed-mail-leaves-the-search-index.md) | Removed mail leaves the file: the search indexes are rebuilt before every removal's `VACUUM` | Accepted |
| [0106](0106-link-disagreement-is-recorded-per-anchor.md) | Link disagreement is recorded per anchor, keyed by a normalised target | Accepted |
| [0107](0107-the-message-web-view-strips-loading-menu-items.md) | The message web view strips the context-menu items that start a load | Accepted |
| [0108](0108-in-app-updates-use-sparkle-outside-ncmailnet.md) | In-app updates use Sparkle 2, outside NCMailNet, with a stable and a beta channel | Accepted |
| [0109](0109-the-horizontal-split-is-a-proportional-swiftui-split.md) | The horizontal split is a proportional SwiftUI split (half and half, kept on resize, remembered per Mac), not `VSplitView` | Accepted |
| [0110](0110-debug-builds-sign-into-the-dev-server.md) | Debug builds can sign themselves into the local dev server | Accepted |
| [0111](0111-date-group-weeks-start-on-the-macs-first-weekday.md) | Date-group weeks (This week, Last week) start on the Mac's first weekday, not the Nextcloud locale's | Accepted |
| [0114](0114-always-show-images-reads-the-messages-login.md) | "Always show images" is read from the open message's login and lifts the block the way Show images does | Accepted — narrows 0091 for the reader |
| [0115](0115-thread-order-reorders-rows-not-expansion.md) | Thread order reorders the thread's rows and printout; the selection stays expanded and the title stays the first subject | Accepted — extends 0085 and 0091 |
| [0116](0116-account-fold-lives-in-the-account-settings-preference.md) | An account's fold lives in the server's `account-settings` preference, behind a leading disclosure | Accepted |
| [0117](0117-the-thread-mailbox-icon-shows-on-every-message.md) | The thread view's mailbox icon shows on every message; the thread stays one mailbox | Accepted |
| [0118](0118-close-message-has-no-shortcut.md) | Close message is a button in the splits' message pane with no shortcut and no menu item; Esc and ⌘W keep their meanings | Accepted |
| [0120](0120-all-incoming-filters-hide-conditions-and-drop-them-on-save.md) | "All incoming messages" filters hide their conditions and drop them on save; unknown filter operators are kept raw | Accepted |
| [0121](0121-the-sent-copy-switch-needs-the-field-and-gates-copy-to-sent.md) | The sent-copy switch is a column, shown only where the server has it, and off means no Copy to Sent | Accepted |
| [0122](0122-image-alignment-is-a-figure-paragraph.md) | An aligned image is an image alone in its paragraph, serialised as the web's `figure.image`; extends ADR-0073's tag set | Accepted |
| [0123](0123-an-uninvited-recipient-answers-as-the-receiving-account.md) | Someone an invitation does not list answers it as the mail account it arrived in, added as ATTENDEE to every VEVENT; "Send a reply" off is `Schedule-Reply: F` on the queued put | Accepted |
| [0124](0124-oidc-accounts-are-set-up-in-the-browser-until-mail-exposes-its-providers.md) | OIDC accounts are set up and reconnected in the browser until Mail exposes its provider list; the native OIDC flow is built and tested | Accepted |
| [0125](0125-unified-discovery-is-gated-on-the-routes-own-404.md) | Unified IMAP/JMAP discovery and JMAP account creation are gated on the discovery route's own 404, not on a version or the payload's `protocol` | Accepted |
| [0130](0130-queued-settings-are-column-changes-and-a-refused-signature-is-reported.md) | Queued account and alias changes are column changes the store re-applies over a refresh; a signature the server refuses is put back and reported | Accepted |
| [0131](0131-draft-rows-keep-the-signature-and-quote-apart.md) | Draft rows keep the signature and quote apart from the editor, and reopened bodies are taken apart by their markers | Accepted — amends 0089 |
| [0132](0132-the-signature-editor-never-loses-text-silently.md) | The signature editor never loses text silently, and ⌘Z belongs to text | Accepted |
| [0133](0133-the-signature-editor-speaks-the-web-editors-html.md) | The signature editor speaks the web editor's HTML: tables, remote images and CSS values as written | Accepted — extends 0065 and 0073 |
| [0134](0134-images-resize-by-an-overlay-and-one-width.md) | Images resize through an overlay of corner handles, and a resize is one change of `width` | Accepted |
| [0140](0140-v3-calendar-parity-scope.md) | v3 is every signed-in feature of the Nextcloud Calendar web client, integrated with mail and contacts | Accepted |
| [0141](0141-calendar-lives-in-mail-and-opens-full-from-a-button.md) | Calendar lives in mail as an agenda panel and a card that knows the calendar; a toolbar button opens the full view and returns to the same message | Proposed |
| [0142](0142-calendar-objects-are-mirrored-whole-and-expanded-on-read.md) | Calendar objects are mirrored whole; occurrences are computed on read | Proposed |
| [0143](0143-our-own-recurrence-engine-tested-against-the-server.md) | Recurrence is our own code, tested against the server's expansion | Proposed |
| [0144](0144-a-calendar-conflict-merges-details-and-stops-on-time.md) | A calendar 412 merges details, and asks when both sides moved the event | Proposed |
| [0145](0145-the-calendar-grid-is-ours.md) | The calendar grid is our own component, with no mail or store types | Proposed |
| [0146](0146-calendar-preferences-are-local-and-written-through.md) | Calendar preferences live on this Mac and are written through, because the server's cannot be read | Proposed |
| [0147](0147-reminders-are-scheduled-from-the-mirror.md) | Reminders are scheduled on this Mac from the mirror | Proposed |
| [0148](0148-calendar-integrations-suggest-and-never-act.md) | Calendar integrations read the mirror, suggest, and never act on their own | Proposed |
| [0149](0149-calendar-and-contact-writes-belong-to-the-login.md) | Calendar and contact writes belong to the Nextcloud login, not to a mail account | Accepted |
| [0150](0150-stable-from-prod-beta-from-main.md) | Stable versions are released from `prod`, betas from `main`; the feed stays on `main`, and version order must match build order | Accepted — refines 0108 |
| [0151](0151-server-features-come-from-the-version-and-the-app-list.md) | A feature the server lacks is hidden: minimum versions are in code, read from release tags; both are read at setup, at every launch and on request; plain CalDAV needs neither | Accepted |
| [0152](0152-contacts-parity-completion-scope.md) | Contacts parity is completed against the web client's source: rows C14 to C45 | Proposed |
| [0153](0153-a-contact-moves-with-move-and-is-cloned-as-a-new-card.md) | A contact moves with WebDAV `MOVE`; a clone is a new card with its own UID | Proposed |
| [0154](0154-a-contact-group-lives-on-its-cards.md) | A contact group exists only on its cards, so a group action is one write per card; "Not grouped" becomes a scope | Proposed — would supersede 0102 |
| [0155](0155-address-book-shares-are-mirrored-and-can-be-ended.md) | Address book shares are mirrored, and can be changed and ended | Proposed |
| [0156](0156-every-import-format-becomes-vcards-on-this-mac.md) | Every import format becomes vCards on this Mac, not on the server | Proposed |
| [0157](0157-external-invitations-are-online-commands.md) | External invitations are a cached list with online commands | Proposed |
| [0158](0158-the-social-picture-switch-is-the-servers.md) | "Update avatars from social media" is the server's setting, not this Mac's | Proposed — would replace point 6 of 0096 |
| [0159](0159-shortcuts-are-configurable-and-unique.md) | Shortcuts are configurable, kept per Mac, and never shared by two commands | Accepted — extends 0049 |
| [0160](0160-typed-text-is-never-dropped.md) | A send, search or save takes in the text still in a field, or stops and says why; Undo ends with the sender's deadline | Accepted — refines 0066 |
| [0161](0161-one-zoom-and-one-undo-target.md) | One zoom for every message body; Edit ▸ Undo acts on the focused text or the list, and is grey when there is nothing to undo | Accepted — refines 0051 |
| [0162](0162-blocked-images-show-their-alt-text.md) | A blocked image shows its alt text, which counts as link text | Accepted — extends 0106 |
| [0163](0163-the-toolbar-replies-to-the-open-message.md) | The toolbar's Reply, Reply all and Forward act on the open message, not the selection | Accepted |
| [0164](0164-search-asks-the-server-while-a-mailbox-is-incomplete.md) | Search asks the server while the current mailbox is incomplete, without body search; the hits are written to the mirror | Accepted — narrows 0003 |
| [0220](0220-the-first-mirror-asks-for-everything-once.md) | The first mirror asks for everything once, and stores bodies together | Accepted |
| [0221](0221-a-sync-pass-does-only-what-changed.md) | A sync pass does only what changed | Accepted |

## Which ones matter most

**0003** is the spine. The mirror is why the product is worth building and why most of the
other decisions look the way they do. **0015** is the one most likely to be got wrong by
someone who reads the sync endpoint's parameter names and assumes they mean what they
say. **0006** is the one most likely to be challenged, and the record says what would
change our minds.

## Format

```markdown
# ADR-NNNN: Short imperative title

**Status:** Proposed | Accepted | Superseded by ADR-MMMM
**Date:** YYYY-MM-DD
**Decided by:** who, and on what evidence

## Context
The forces. What is true that makes this a question at all.

## Decision
What we are doing, in the present tense.

## Consequences
What this buys, what it costs, and what it forecloses. Costs are not optional to write.

## Alternatives considered
Each with the reason it lost. "We did not think of it" is a valid reason and should be
written down as one.

## Revisit when
The concrete trigger that would reopen this.
```

## Adding one

Any agent that makes a decision another agent could reasonably have made differently
writes a record. Cheap test: if you had to think for more than a minute, or if you can
imagine a reviewer asking "why not X", it is a decision.

Number sequentially, add a row above, and link it from whichever architecture document it
governs. Do not edit an existing record to match new reality — write the new one and mark
the old **Superseded by**.
