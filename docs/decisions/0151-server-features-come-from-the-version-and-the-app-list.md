<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0151: A feature the server lacks is hidden, decided by its version and its apps

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** product owner, 2026-12-24; the versions were read from the release tags on GitHub

## Context

The app signs in to servers it does not control. They run different Nextcloud versions with
different apps enabled, and both change while the app is installed.
[ADR-0078](0078-flags-come-from-apis-or-default-on.md) treats a flag it cannot read as "on".
That is right for an administrator's switch on a feature every server has, and wrong for a
feature an older server never had: the user meets a button that can only fail.

Asking the server feature by feature would cost requests, and is not reliable.
`default-alarm-part-day` answers the same 404 on a server that has never heard of it and on
one where nothing is set (measured). The server's version is in the capabilities answer, which
the app already fetches at launch for the first login's theme colour.

## Decision

**Plain CalDAV is used without a check and needs no app.** Calendars, events, invitations,
sharing and free/busy come from the server itself.

**Newer server features have a minimum version in code.** One table, `ServerFeature`, names
the first release that has each one. The evidence is in
[server-features.md](../reference/server-features.md). A version enters the table only after
reading the code that implements the feature **in the published release tag** on GitHub. A
matching name is not enough: `disable-alarm-notifications` appears in 33.0.12, 34.0.7 and
35.0.4, but nothing there stores it.

**Apps are asked about.** Whether an app is installed, and enabled for this user, does not
follow from the version. Appointments, proposals and saved view settings need `calendar` in
the user's app list; Talk and Teams need their capability.

**What is read:** two requests at the same time, capabilities and
`GET /ocs/v2.php/core/navigation/apps`. The answer is one `serverSnapshot` row per login:
version, apps, capabilities, time. Whether a feature is there is a pure function of that row.

**When:**

- during sign-in setup, before the calendar first appears;
- at every launch, for every login, after the window is up: it never delays the start;
- from **Settings ▸ Accounts ▸ Check server features**, which shows when it last ran;
- when a route answers 404, 405 or 501. That feature is hidden until the next check.

**What the user sees:** a missing feature is hidden. No disabled button, no error. Before the
first check only plain CalDAV shows. A failed check changes nothing, so a bad connection
never makes features disappear. With several logins, a feature shows for the calendars of the
logins that have it.

## Consequences

- Two small requests per login at launch, one of which the first login already makes, and no
  probing and no timer.
- One build works on old and new servers. A server upgrade, or an app being added or removed,
  is noticed at the next launch, or at once with the button.
- Hiding a feature never touches its data. A property the server does not know stays in the
  event.
- A queued write for a feature that has gone is parked with a reason, like any refused write.
- The table has to be kept. A feature from an unreleased version is marked as such and read
  again when that version is published.
- ADR-0078 still holds for administrator switches on features the server has.
- Existing mail and contacts features keep their current checks. Moving them to this table is
  worth doing, but is not part of v3.

## Alternatives considered

**Probe every feature.** More requests, and some features cannot be told apart from "not set".

**Check on a timer, such as every 30 days.** Reading at launch is fresher and simpler. The
button covers an app that stays open for weeks.

**Compare versions for apps too.** Wrong whenever an app is missing, disabled for a group, or
updated on its own.

**Try it and show the server's error.** Every user of an older server would find the gaps by
hand.

## Revisit when

The Calendar app publishes capabilities of its own.
