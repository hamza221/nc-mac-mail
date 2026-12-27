<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0223: Events have a Share extension of their own

**Status:** Accepted, extends [ADR-0100](0100-app-group-and-extension-targets.md)
**Date:** 2026-12-24
**Decided by:** WS-58

## Context

The Share extension has no window: whatever is shared opens in a composer. The same text or page can
also become an event, and something has to ask which.

## Decision

- A second extension, "Nextcloud Event", beside "Nextcloud Mail" in the share menu. The menu is the
  question.
- It is the same code from `NextcloudMailShare/`. Its Info.plist has `NCMailSharePurpose = event`,
  which goes into the shared item, so an item whose link was lost still becomes the right thing.
- It opens the event editor through `EventEditorRequest`. A `.ics` file opens the import window. While
  there is no editor the item becomes a message, so nothing is lost.
- The Services menu has one entry more, for text and for files in Finder.

## Consequences

- Sharing to mail is as quick as before.
- One more target to sign. Its bundle id is `com.nextcloud.mail.macos.share-event`.

## Alternatives considered

**A choice inside the existing extension.** A click more for everybody who shares to mail.

**Guess from the content.** A page about a concert is as likely to be sent to a friend.

## Revisit when

The app gets a third thing to share to.
