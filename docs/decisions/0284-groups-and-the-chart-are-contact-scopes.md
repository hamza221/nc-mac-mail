<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0284: Groups and the organization chart are scopes of the contact list

**Status:** Accepted, extends ADR-0097
**Date:** 2026-12-28
**Decided by:** WS-67, on the answers of Nextcloud 36

## Context

On the web, the organization chart, the teams and the user groups are entries of the contacts sidebar. Here
the chart was only a sheet on a card, and groups were not shown.

## Decision

- Both are values of `ContactsScope`: selected in the sidebar, remembered, and drawn over the list. The
  contact chosen in them opens beside them.
- The chart stays an indented list, with a picker when there are several charts, and "Manages n · Oversees m"
  on each manager: those who report directly, and all below.
- One model computes the charts of an account for the sidebar, the sheet and the card.
- The row for the chart shows only when a contact has a manager.
- Groups are read-only, and show only with Teams, as on the web. There is no "Copy link" for a group: the web
  page for it is gone in Nextcloud 35.

## Consequences

- An indented list works with the keyboard and VoiceOver without special code, and fits a narrow column. It
  does not look like the drawing on the web.
- A saved scope that no longer exists falls back to all contacts.

## Alternatives considered

**A drawn tree with zoom.** It needs its own keyboard and VoiceOver model to say the same.
