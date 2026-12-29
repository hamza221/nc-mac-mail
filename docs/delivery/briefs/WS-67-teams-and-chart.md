<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-67 — Teams, user groups, organisation chart, shared items

**v3 contacts wave 2, after WS-46 and WS-55. Size: L.**

## Goal

Everything web Contacts does with a team can be done here, and each part is hidden on a server
that cannot do it.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../../architecture/overview.md](../../architecture/overview.md)
- [../v3-contacts-plan.md](../v3-contacts-plan.md)
- C36 to C43 in [../../product/parity.md](../../product/parity.md#contacts-what-is-missing)
- [ADR-0097](../../decisions/0097-teams-are-mirrored-rows-and-online-commands.md), [ADR-0067](../../decisions/0067-server-results-are-rows.md), [ADR-0068](../../decisions/0068-settings-commands.md), [ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md)

## You own

`NextcloudMail/Views/Contacts/Teams/**`, `NCMailSync/Mirror/ServerResultFetcher+Teams*.swift` and
`NCMailNet/Endpoints/Endpoints+Teams.swift`. Elsewhere: two cases of `ContactsScope`, one row in
`ContactsSidebarSection`, the new `ServerResultKind`s and `ServerFeature`s.

## Build

First commit: the new screens in `docs/product/ux-spec.md`.

- **Organisation chart** from the sidebar: every chart, a picker, "Manages" and "Oversees" counts.
- **Joining:** Request to join, "pending approval", and what a non-member sees.
- **Adding members:** suggestions, several at once, federated users where the team allows them,
  contacts. A question before allowing federation.
- **Copy link**, the member count with nested members, at least three characters in a name,
  **Local team** only on a global scale server.
- **Team picture:** upload, from Files, remove. Reuse the contact picture's crop and the Files picker.
- **Passwords for shared files** (the Circles `setting` route).
- **Team resources:** list them, and make a folder, Talk conversation, collective or calendar for the
  team. Each hidden without its app. The calendar uses `Views/CalendarManagement` and
  `CalendarWriter`.
- **Admin-managed groups** beside the teams, with read-only members.
- **Talk, calendar and Deck items shared with a user**, only with the `related_resources` app.
- A reliable check for apps that have no navigation entry.

Results are cached rows, changes are online commands, as in WS-37.

## Acceptance

- C36 to C42 `Done` with evidence. C43 built, its hiding tested.
- A fixture recorded from the dev server for each new route, failure paths included.
- Live with `ws67-` teams, deleted afterwards: join and approve, add three members at once, picture up
  and gone, a password set, a folder, a collective and a calendar made for the team.
- Each changed screen looked at as a picture, in light, dark and right to left.

## Out of scope

What only the Teams app has: invitation links, tabs, favourites, managing team folders (ADR-0152).

## Report

Also: what could not be tested because the dev server has no Talk, Deck or `related_resources`.
