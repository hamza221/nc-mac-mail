<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0111: Date-group weeks start on the Mac's first weekday, not the Nextcloud locale's

**Status:** Accepted
**Date:** 2026-12-16
**Decided by:** the parity port of nextcloud/mail#14250, from reading the PR and
`@nextcloud/l10n`

## Context

nextcloud/mail#14250 groups the message list by calendar week: This week runs from the start
of the week up to before yesterday, and Last week is the previous calendar week. The web
finds the start with `getFirstDay()` from `@nextcloud/l10n`. That reads `window.firstDay`,
which the server fills from the user's Nextcloud locale, and falls back to the browser
locale's week info.

The native client has no copy of the Nextcloud locale's first day. It is not in the Mail
preferences the app mirrors, nor in any endpoint the app already calls. macOS has its own
answer: `Calendar.firstWeekday`, from the region and the "First day of week" choice in
System Settings ▸ General ▸ Language & Region.

## Decision

`MessageDateGroup.of` uses `calendar.firstWeekday` of the calendar it is given, which in the
app is `Calendar.autoupdatingCurrent`. The arithmetic is the web's: step back
`(weekday − firstWeekday + 7) % 7` days from the start of today, then seven more for Last
week.

## Consequences

- A user whose Mac and Nextcloud locale disagree (a Mac set to Monday, a Nextcloud profile
  left on an English (US) locale) sees the week boundary move by a day between the two
  clients. Everything else about the groups matches.
- The boundary agrees with every other calendar on the Mac, including Calendar.app and the
  date pickers in this app.
- It updates live: `autoupdatingCurrent` follows a change in System Settings without a
  relaunch.

## Alternatives considered

- **Mirror the Nextcloud locale and derive its first day.** It needs the user's locale from
  the provisioning API (`cloud/user`), a new mirrored field and a CLDR lookup of the locale's
  first day, all to move a section header by one day for users whose two settings disagree.
  Worth revisiting if the app ever mirrors the Nextcloud locale for something else.
- **Fixed Monday (ISO 8601).** Simpler, but wrong for every region whose week starts on
  Sunday or Saturday, and the web does not do it either.
