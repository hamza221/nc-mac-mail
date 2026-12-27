<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0237: The server makes the meeting of a proposal, not our calendar queue

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-57, from `ProposalService.php`; tried live

## Context

Choosing a time makes an event and ends the proposal. This app has a queue for events (WS-50) that works
offline and an editor that could open on the result (WS-53). The server has a route that does it in one
step.

While a proposal is open the server also keeps a tentative event called "[Proposed] …" with all its times
in the organiser's calendar, under the UID the meeting will have.

## Decision

- **Create Meeting** is the server's `convert`, an online command. The event arrives by sync, which is
  asked to run at once.
- Votes for that time become the people's answers, as on the web.
- The tentative event is left alone in the calendar, and left out of the grid of the form, where the times
  themselves are.
- Required or optional can only be chosen until the proposal is sent. The server takes a change of it for
  somebody it has, answers 200 and keeps the old value (found live).

## Consequences

- One step that either happens or does not. With the queue the event, the removal of the tentative one and
  the end of the proposal would be three, and an interruption would leave people with two invitations.
- It needs a connection, and the event goes to the default calendar. It can be moved afterwards.

## Alternatives considered

**Opening the event editor on the chosen time.** Nicer to finish with, but the proposal would have to be
deleted separately, which emails everybody that the meeting is cancelled.

## Revisit when

The route takes a calendar, or the server stops emailing a cancellation for a proposal that was decided.
