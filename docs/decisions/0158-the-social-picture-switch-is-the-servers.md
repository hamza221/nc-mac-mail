<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0158: "Update avatars from social media" is the server's setting, not this Mac's

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** v3 contacts plan, measured on the dev server, confirmed by WS-65. Replaces point 6 of [ADR-0096](0096-address-book-import-and-merge-are-queued-card-writes.md)

## Context

On the web this switch turns on a weekly job on the server. Ours is a local switch that asks
for a picture whenever a contact is opened, because the app had no client for the route. So
the same words do two different things, and neither follows the user to the other client.
The route can be read as well as written: `GET` and `PUT
/index.php/apps/contacts/api/v1/social/config/user/enableSocialSync` (`"null"` when never set).

## Decision

- The switch shows and writes the server's value, one per Nextcloud login, mirrored like the
  mail preferences: the `preference` row `contacts.enableSocialSync`, read with every contacts pass and
  written by the queue kind `contactSocialSetting`.
- The request on opening a contact is removed. "Get picture from" on the card stays.
- Someone who had the local switch on is not switched on at the server silently. The setting
  shows off, and the release notes say why.
- Without the Contacts app the switch is hidden.

## Consequences

- One meaning in both clients, and no requests caused by looking at a contact.
- New pictures arrive within a week instead of on first view.
- An administrator who forbids it can only be noticed by its having no effect: that flag is
  given to the web page alone, so it counts as allowed
  ([ADR-0078](0078-flags-come-from-apis-or-default-on.md)).

## Alternatives considered

**Keep both.** Two switches with nearly the same name.

## Revisit when

The administrator's flag becomes readable.
