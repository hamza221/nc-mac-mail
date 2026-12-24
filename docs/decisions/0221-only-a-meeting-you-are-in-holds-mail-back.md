<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0221: Only a meeting the user is in holds mail banners back

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-58

## Context

I22 lets new-mail banners wait until the current event ends. A calendar has much that is running and
is no meeting: holidays, a colleague's shared calendar, "Conference, Monday to Wednesday". Waiting for
those would silence mail for days.

## Decision

- **Busy** is a confirmed event with a time, shorter than a day, not shown as free, that the user
  accepted, or that nobody was asked about in a calendar of their own. The calendar has to be shown
  and not marked "never show me as busy".
- **One summary** when it ends, for all inboxes, counting what is still unread in an inbox then.
- It is asked again every minute while something waits, so moving, shortening or deleting the event,
  or switching the option off, ends the wait. The next meeting right after continues it.
- Only banners for new mail wait. The Dock badge, Nextcloud notifications and event reminders do not.
- Off at first.

## Consequences

- Tentative and unanswered events do not hold mail back.
- Quitting during a meeting loses the summary, not the mail.

## Alternatives considered

**A macOS Focus.** The user can set one up, but an app cannot switch it on.

**One summary per inbox.** With three accounts that is the pile of banners the option is there to
avoid.

## Revisit when

People ask for exceptions, such as mail from those in the meeting.
