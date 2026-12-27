<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0249: An absence is offered both ways and never set

**Status:** Accepted
**Date:** 2026-12-27
**Decided by:** WS-61

## Context

Somebody who puts "Vacation" into the calendar forgets the autoresponder, and the other way round. An
autoresponder that switches itself on writes to strangers.

## Decision

- An all-day event of the user's own that does not repeat and has a usual word for being away in its title,
  in English, German or French, offers **Set Autoresponder…** when it is opened. Whole words only.
- The button opens Settings on the account with the days filled in and the autoresponder switched on in the
  form. The user writes the words and saves. Nothing is sent before.
- It is offered for accounts with Sieve, not for those that follow the system's absence, and not when an
  autoresponder is on for all of these days.
- After an autoresponder with a last day was saved, **Add to Calendar…** opens the editor with an all-day
  event, unless the user's calendars have such an event on one of these days or could not be read.
- An event with a time is never an absence here. The server's own entry for a system absence is one, and
  its accounts already follow it.
- The request goes over `CalendarShell`, because an event can be open in a popover, which cannot open
  Settings. The main window does it.

## Consequences

- "Vacation planning" as an all-day event gets the offer too. It costs a line in the event.
- Other languages get no offer from the event. The offer after saving works in all.

## Alternatives considered

**Asking after saving the event.** A question for everybody who writes "holiday" into a shared calendar.

**The category or the busy state of the event.** Nobody sets them.

## Revisit when

The server lets a client set the system's absence, which would do both at once.
