<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0141: Calendar lives inside mail, and a button opens the full view

**Status:** Proposed
**Date:** 2026-12-24
**Decided by:** product owner for the mail-first shape and the button (2026-12-24); the details are proposed by the v3 calendar plan

## Context

Contacts are a sidebar section ([ADR-0070](0070-contacts-sidebar-section.md)). The calendar is
different in two ways. Most of the time a mail user needs a glance ("am I free on Thursday?"),
without leaving the message. Now and then they need the whole grid, and that does not fit in
one column. The product owner asked for seamless integration in mail and a button that opens
the full calendar.

## Decision

**In mail, without leaving the message:**

- An **agenda panel** on the trailing edge of the window, opened and closed from the toolbar
  and remembered. It shows the day's events as a small day view with a mini month above it.
- The panel follows the message. Opening an invitation, or a message whose text names a date,
  moves it to that day, and the invitation is drawn in place among the real events. Otherwise
  it shows today. A day the user picked stays until the next message is opened.
- The invitation card says what it collides with, and Accept works from the card or the panel.
- "Create event from message" opens the quick editor in the panel, beside the message.

**The full calendar:**

- A **Calendar button** in the main toolbar, always in the same place, also View ▸ Calendar
  and `⌘⌥C`. It opens the full view in the same window, on the day the panel was showing.
- In the full view the sidebar shows the calendar list and mini month in place of the
  mailboxes, and the grid takes the other columns. The same button, now **Mail**, goes back.
- Going back restores the mailbox, the message and the scroll position exactly. The full view
  is therefore a flag on `NavigationState`, not a `SidebarSelection`: opening it never
  replaces the mail selection.
- Option-click, or File ▸ New Calendar Window, opens it in a window of its own.

**A calendar belongs to a Nextcloud login, never to a mail account.** All mail accounts of one
login share its calendars, and a login without a mail account still has them. An invitation
is answered in the calendars of the login its mail account belongs to. With several Nextcloud
logins, the panel and the full view show them together, and the calendar list is grouped by
login. Hiding a calendar writes `oc:calendar-enabled`, so the web
follows.

## Consequences

- Answering an invitation needs no context switch, which is the point of having both in one
  app.
- The panel and the full view share the grid component, the store observation and the quick
  editor. There is one of each.
- A fourth column needs room. Where the message would get less than 420 points, the panel slides
  over it instead of squeezing it: 1,260 points of window with the default columns, not the 1,100
  first written here ([ADR-0201](0201-the-panel-docks-while-the-message-keeps-its-width.md)).
- Finding a date in a message happens on this Mac with `NSDataDetector` over the mirrored
  text. It only moves the panel. It never creates anything.
- Contacts and Calendar are placed by different rules. The reason is in the context above.

## Alternatives considered

**A sidebar entry, like Contacts.** Selecting it would replace the mail selection, so a glance
at the week costs you your place in the inbox.

**A view per login.** Cannot show a conflict between two Nextcloud logins.

**Only a separate window.** The user has to arrange two windows to answer one invitation. It
stays available as an extra.

## Revisit when

The panel is rarely opened, or most users live in the full view and want it at launch.
