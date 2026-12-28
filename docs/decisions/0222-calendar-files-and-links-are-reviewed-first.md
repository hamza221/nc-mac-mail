<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0222: Calendar files and links are reviewed in a window, and the app is never made the default

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-58

## Context

`.ics` files and `webcal:` links come from anywhere. The web client imports a file without saying what
is in it and updates an event whose UID it knows. On a Mac, Apple Calendar opens both.

## Decision

- **A window of its own** lists what a file has before anything is written. It works without the main
  window, and several files are several windows.
- **A known UID starts unselected**, with where it is and what importing would do: replace it, or add a
  second copy. Something that arrives between the review and the write is not replaced either: the
  server answers 409, and the user decides ([ADR-0198](0198-a-refused-calendar-write-waits-for-the-user.md)).
- **Limits before parsing:** 10 MB, 5,000 events, 8 levels. The parser builds nested components, and a
  deep enough nest overflows the stack when it is freed (measured with 100,000).
- **`webcal:`** opens a small window with the address and a name. The link is sent to the server as it
  is, like the web does.
- **Handlers.** The app is an `Alternate` viewer of `com.apple.ical.ics`, `webcal:` and `webcals:`. It
  never calls the API that makes it the default. macOS has no other app for `webcals:`, so there it is
  the one that opens.
- **The web calendar's event links** cannot be claimed: https belongs to the browser. They are caught
  where the app opens links itself, in a message, and only for signed-in servers. An event that is
  not in the mirror opens in the browser.

## Consequences

- One more click than the web to import a file.
- Event links clicked in other apps open in the browser.

## Alternatives considered

**A sheet on the main window.** There may be none, and it would cover the message that has the file.

**Ask per duplicate while importing.** Fifty questions for a re-exported calendar.

**Associated domains for https.** They need a file on every server.

## Revisit when

WS-55's import of files from the calendar list lands: both should be this window.
