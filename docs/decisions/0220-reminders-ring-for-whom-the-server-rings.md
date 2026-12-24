<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0220: Reminders ring for whom the server rings, and a plan is compared, not replaced

**Status:** Accepted, confirms [ADR-0147](0147-reminders-are-scheduled-from-the-mirror.md)
**Date:** 2026-12-24
**Decided by:** WS-58, from `ReminderService.php` of Nextcloud 36 and a live check

## Context

ADR-0147 schedules reminders from the mirror. The mirror has more than the user's own calendars, and
it does not say whose alarms are theirs. macOS holds what we give it while the app is closed, so a
plan made after a launch or a wake meets an older one.

## Decision

**Whose alarms.** The server's rule: the owner, and people a calendar is shared to with the right to
edit. So not subscriptions, a delegator's calendars, or those shared to read. A hidden calendar rings,
because the server never asks whether it is shown; muting is the switch for that. A declined event is
silent here although the server rings, as ADR-0147 decided.

**Which alarms.** `DISPLAY` and `AUDIO`, both with the system's sound. An alarm may be up to 366 days
before its event and 31 after.

**How many.** 64, snoozed ones included. When there are more, the next plan is made when half of them
have passed instead of after a day.

**Once.** The same UID, date and moment in two calendars, or from two alarms, is one reminder. An
alarm at a fixed date belongs to the next occurrence after it.

**Comparing.** The whole reminder travels in the notification. A plan reads what macOS holds, and adds,
replaces and removes only what differs.

- What was due in the last two days is left alone. A Mac that wakes up plans before macOS has shown
  what it slept through.
- A snoozed reminder stays while its occurrence is still there at the same time.
- Before the Keychain has answered, nothing is touched.

**Join** is https only, without a user name in the address. The fields made for a link (`CONFERENCE`,
or a location that is nothing else) may name any host. In running text only known services count, and
`/call/` on a signed-in server.

**Running Late** is a new message to the people on the event, not a reply in the thread: an invitation
is a message to one person, so replying to it reaches the organiser alone. The text is ours; the
title is only in the subject.

## Consequences

- No double reminders after a relaunch and no lost ones after a sleep.
- Hiding a noisy calendar does not silence it. WS-59 and WS-55 show "Mute reminders".
- The notification database on this Mac has titles and places of two days of events, and the
  addresses for Running Late.

## Alternatives considered

**Remove all and add all.** Simpler, and loses whatever was due during a sleep.

**Reminders for shown calendars only.** The phone would ring and the Mac not.

**Any https link in the description as a call.** Join would open an agenda, or a phishing page.

## Revisit when

macOS documents a limit on pending notifications, or a call service is missing from the list.
