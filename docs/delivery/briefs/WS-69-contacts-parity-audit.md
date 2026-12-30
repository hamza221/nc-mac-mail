<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# WS-69 — Contacts parity audit

**Runs at the end, after every other contacts workstream. Size: S.**

## Goal

Rows C14 to C46 of `docs/product/parity.md` say what is true, with evidence. Contacts shows nothing a smaller or
older server cannot do, and works there otherwise.

## Before you start

- [../../../AGENTS.md](../../../AGENTS.md)
- [../v3-contacts-plan.md](../v3-contacts-plan.md)
- [ADR-0152](../../decisions/0152-contacts-parity-completion-scope.md) and
  [ADR-0151](../../decisions/0151-server-features-come-from-the-version-and-the-app-list.md)
- The web client at the plan's baseline commit

## You own

The status and evidence of C14 to C46, the state of the plan, and `NextcloudMailTests/Contacts/Servers/**`.

## Build

- Read each row against the code, the tests it names, and the web client's source. A row is `Done` only when a user
  can reach the feature from a menu, a button or a gesture.
- Fix small gaps, each with a test. Report large ones with how much they matter.
- Run the app against Nextcloud 31 without the Contacts app, without Teams and without Calendar, and against the
  newest release with Talk, Deck, Calendar, Collectives and `related_resources`. Use throwaway containers.
- Close what the reviews left open: discarding while a request is out, secrets in logs, the cost of the largest
  import, and signing in again without a relaunch.

Rules that are easy to get wrong:

- What was not seen is not `Done`: a feature without a server to try it on is "built, not audited".
- The dev server is shared. Delete what you made, and take away containers, volumes and images.

## Acceptance

- No row is `Planned`, and no text says a finished workstream is still to come.
- Every test and ADR a row names exists.
- Every fix has a test that was run.

## Out of scope

Contacts features the web client does not have.

## Report

The rows, how each was verified and on which server, the gaps that stay, and what only a person can check.
