<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0240: What Settings chooses about calendars waits in the login's queue

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-59

## Context

Three things on the Calendar page go to the server: the web client's own settings, the calendar for
invitations and the birthday calendar. The web sends each at once and shows an error when that fails.
[ADR-0068](0068-settings-commands.md) does the same for settings the server has to check.

None of these needs a verdict. A setting is a fixed value, a default calendar is one of a list that is
in the mirror, and the birthday calendar is a switch.

## Decision

All three are rows of the login's queue ([ADR-0149](0149-calendar-and-contact-writes-belong-to-the-login.md)).

- **`calendarSetting`** is a POST of the Calendar app. This Mac's copy is written in the transaction that
  queues it. Several changes of one setting are one request. **Discard** drops the request and keeps the
  copy, because the choice was made for this Mac first. A 400 or 422 means an app that does not know the
  setting, and the row is dropped: `showDeclined` and `showCompletedTasks` are newer than Calendar 6.6.
- **`calendarDefault`** is a PROPPATCH of `schedule-default-calendar-URL`. On Nextcloud that is a property
  of the **principal**, not of the schedule inbox. It is refused or put back like any calendar write
  ([ADR-0198](0198-a-refused-calendar-write-waits-for-the-user.md)), only the last choice is sent, and it
  waits for a calendar that is still being created. A list pass does not put the old one back meanwhile.
- **`calendarBirthdays`** is treated as the creation of a calendar whose name is known. Its row is there at
  once and empty. Off is the deletion that exists already. The request takes no properties, so a name, a
  colour or an order chosen while it waited goes out right after it, in the same operation.

Choosing the calendar for invitations is possible from Nextcloud 29.0.0 on and hidden before
(`ServerFeature.defaultInvitationCalendar`).

## Consequences

- Every choice works on a train.
- A default calendar the server does not take is seen in the footer, like other refused changes.

## Alternatives considered

**Online commands.** Simpler to send, and the switches would be dead without a network.

**The mail account's queue, as for Mail's preferences.** A login without a mail account has none.

## Revisit when

The Calendar app offers a way to read its settings. Then a refused one can be put back.
