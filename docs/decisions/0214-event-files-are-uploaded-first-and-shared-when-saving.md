<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0214: A file from this Mac is uploaded when it is attached, and shared when the event is saved

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-53, from the web client's `attachmentService.js` and probes of the dev server

## Context

An attachment of a Nextcloud event is a link to a file. A file of this Mac has to be on the server
before there is a link, and the people invited cannot open the file's own page. Both need an answer from
the server now, so they cannot wait in the queue.

## Decision

- `FilesListingSync.upload(_:toFolder:)` is an online command of ADR-0068's shape: the result is a
  `serverResult` row, and the view never sees a request.
- It goes to `/Calendar`, the web client's default, or to the folder in `meta` under
  `calendar.attachmentsFolder`, which Settings lets the user choose (WS-59). The folder is made when missing.
  A folder somebody else shared is not used.
- It never replaces a file. A taken name gets a number. The web client overwrites.
- Saving an event with other people and new files asks once whether to share them. Yes makes a public
  link per file and puts it in the place of the file's page, as on the web.
- Links are written with the server's address. The web client writes them from the root of the server,
  which means nothing elsewhere. Both are opened.
- The link from an event to the message it was made from is the `URL` property: `ncmail:` for an event of
  one's own, the web Mail app's page when somebody is invited.

## Consequences

- A file stays in Files when the event is given up, as on the web.
- Offline the two items are disabled and the rest of the editor works.
- A failed share leaves the event unsaved with the reason, and nothing has been sent.

## Alternatives considered

**Uploading when the event is saved.** Saving would wait for a large file, and could half succeed.

**The file inside the event.** Every sync of every guest would carry it.

## Revisit when

The server attaches files itself (RFC 8607 managed attachments).
