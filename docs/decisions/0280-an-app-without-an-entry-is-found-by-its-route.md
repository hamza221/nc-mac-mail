<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0280: An app without an entry is found by its own route

**Status:** Accepted, extends ADR-0151
**Date:** 2026-12-28
**Decided by:** WS-67, on the answers of Nextcloud 36

## Context

A feature that belongs to an app is hidden without the app. Most apps are found in the capabilities or in
the list of apps, which is the list of navigation entries. The app `related_resources`, which finds the
conversations, events and cards shared with somebody, is in neither. Web Contacts loads its panel and hides
it when the request fails.

## Decision

- Its route is asked for the person on screen. The route takes no object that could be missing, so 404 (OCS
  998) can only mean that the app is not there.
- The row becomes `empty`, and the server's snapshot notes the feature as refused, as for a 404 on any other
  feature. No other card asks until the next check of the server, which clears the note.
- Any other failure keeps what was shown before.
- Other apps stay with what the server says of itself: Talk by its capability, Deck and Collectives by the app
  list, team folders by the capability. Teams are still read from the capability only (ADR-0097).

## Consequences

- Each check of a server without the app costs one request, when a contact is opened.
- An administrator who installs the app sees it work after the next check, at the latest an hour later.
- Shared items shows files on every server, and conversations, events and cards where the app is.

## Alternatives considered

**`GET /cloud/apps`.** Answers administrators only.

**Show the sections empty.** It says "nothing is shared" when the truth is "not known".
