<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0278: Every waiting contact change can be seen and taken back

**Status:** Accepted
**Date:** 2026-12-29
**Decided by:** WS-66. Extends [ADR-0273](0273-a-contact-change-the-server-refuses-waits-with-a-reason.md)

## Context

WS-64 measured what 200 queued contact changes look like: nothing while online, "Offline" while offline, and
"200 actions waiting" with **Retry** after failures. Which contacts, and why, was nowhere, and contact changes
had no **Discard** in the app at all.

## Decision

- The footer has a line of its own for contacts: "3 contact changes were not saved", or "200 contact changes
  are waiting" once they have waited for three seconds. Ordinary edits are gone before that.
- **Review…** lists all of them, by reason, with the contact, what was to happen, and **Discard** for one or,
  after a question, for all with that reason. Those that only wait are in the list too.
- **Try Again** is one button for the login, because the queue sends everything at once.
- The line stands beside the calendar's and beside "Offline". It takes the place of "actions waiting" while
  something was refused.
- The count is read at most a few times a second, and names are looked up only while the list is open.

## Consequences

- A long import says how much is left, also after its sheet was closed.
- The two edits of one contact are one line, and one Discard takes both back.

## Alternatives considered

**One list for mail, calendars and contacts.** Better for the user, and a change to three workstreams' views.

## Revisit when

That list is built.
