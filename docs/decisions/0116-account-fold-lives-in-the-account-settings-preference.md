<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0116: An account's fold lives in the server's `account-settings` preference, behind a leading disclosure

**Status:** Accepted
**Date:** 2026-12-16
**Decided by:** the fold-account parity workstream, from nextcloud/mail#13736 and #14285 and
the web client's `mainStore` (`setAccountSetting`, `toggleAccountFolded`) at main 0ce4d5b9f

## Context

nextcloud/mail#13736 lets the user fold an account in the navigation to one line: its
address and its Inbox's unread count. The web keeps that state on the server, in the
`account-settings` user preference, an array of `{accountId, collapsed, folded}` that the
web saves whole on every change. `collapsed` in the same array is the web's "Show all
folders"; this app already keeps that one locally, in `meta` (`sidebar.showAllFolders.<id>`).

So there were two shapes to copy: the web's (server preference) or this app's own sidebar
state (local `meta`). And the header needed a native form: the sidebar's section header is
`NCNavigationCaption`, whose title is plain text.

## Decision

- **The fold is the server's.** `SidebarStore` follows the login's mirrored
  `account-settings` row (`ServerStateMirror` already mirrors the key) and reads `folded`
  for the account's **server** id, `AccountRecord.remoteId`. A fold queues
  `.setPreference(key: "account-settings", value:)` with the whole array, this account's
  `folded` changed and every other entry and key kept (`AccountSettingsPreference`). The
  queue writes the row locally in its own transaction, which is what folds the sidebar; a
  server refusal rolls the row back, which unfolds it again, matching the web's revert.
- **Fold writes are chained** in `SidebarStore`, so two in flight never start from the same
  array, as the web queues its saves for the same reason. All of them go through the login's
  one queue (`MutationQueue.queueAccountId(loginId:)`), so a retried older array cannot reach
  the server after a newer one.
- **The header is a leading disclosure**, the same chevron-before-the-name the folder rows
  draw and the web draws, plus "Collapse account" / "Expand account" in the account menu.
  It is a hand-built header with the caption's typography, not `NCNavigationCaption`, because
  the name has to be a button that opens the Inbox and a counter has to follow it.
- Adding a folder to a folded account unfolds it; a message drag over a folded header opens
  the account until the drag ends, as "Show all folders" does (§3.4). SwiftUI does not report
  a cancelled drag, so the store watches the mouse button.
- The section is `Section(isExpanded: .constant(true))` with `.collapsible(false)`. A sidebar
  `List` keeps its own expanded state per section and an accessibility press on the header
  toggles it along with the disclosure, so after one mouse click the two were out of step and
  the account read "Expanded" with no rows. `.collapsible(false)` alone hides the control but
  leaves the press toggling the state.
- `List` merges the header into one accessibility element whose press is the disclosure's, so
  "Open the inbox" is a named action on it.

## Consequences

- A fold made here shows up in the web client and the other way round, and survives a
  reinstall. That is why the web put it on the server.
- The fold is per login: an account whose login is not in the mirror yet (a just-added
  account) cannot fold until the server-state mirror has run once; the alert says so in
  #14285's words.
- Fold and "Show all folders" now persist differently, though the web stores both in the
  same array. The app writes `collapsed` back untouched, so the web's value is never lost,
  but the app does not read it.

## Alternatives considered

- **Local `meta`, like "Show all folders".** Simpler, no queue row, but the web and the app
  would disagree about every folded account, and the next web user would wonder why. Lost
  to parity.
- **`Section(isExpanded:)`**, the system's own sidebar section disclosure. It is the most
  native form, but it hides the whole section, and the web keeps the "Connection failed"
  row visible under a folded account. Its chevron also only appears on hover, at the
  trailing edge, where the account menu already sits.
- **Mirroring `collapsed` too, in the same change.** Would make "Show all folders" follow
  the web as well, but changes a shipped behaviour this row does not ask for.

## Revisit when

"Show all folders" moves to the server's `collapsed` (then both read one array and the
divergence above goes away), or `NCNavigationCaption` gains an interactive title and a
counter slot.
