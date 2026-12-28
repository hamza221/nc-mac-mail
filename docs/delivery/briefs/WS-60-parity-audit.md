<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-60 — Calendar parity audit

**Runs at the end, after every other v3 workstream. Size: M.**

## Goal

Every Calendar row of `docs/product/parity.md` and every row of `docs/product/calendar-integrations.md` says
what is true, with evidence. The calendar shows nothing a smaller or older server cannot do.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../v3-calendar-plan.md](../v3-calendar-plan.md)
- [ADR-0140](../../decisions/0140-v3-calendar-parity-scope.md) and
  [ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md)
- The web client at the plan's baseline commit

## You own

The status and evidence of both tables, the state of the plan, and
`NextcloudMailTests/App/Calendar/OlderServerHostedTests.swift`.

## Build

- Read each row against the code, the tests it names, and the web client's source. A row is `Done` only when a
  user can reach the feature from a menu, a button or a gesture.
- Fix small gaps, each with a test. Report large ones with how much they matter.
- Test each surface on Nextcloud 31 without the Calendar app and on 33 with it.
- Remove what several workstreams built twice, and words that differ for one thing.

Rules that are easy to get wrong:

- What was not seen is not `Done`: a feature without a server to try it on is "built, not audited".
- The dev server is shared. Delete what you made, the trash bin included.

## Acceptance

- No row is `Planned`, and no text says a finished workstream is still to come.
- Every test and ADR a row names exists.

## Out of scope

Calendar features the web client does not have, beyond the integration catalogue.

## Report

The rows that changed and why, the gaps that stay, and what only a person or another server can check.
