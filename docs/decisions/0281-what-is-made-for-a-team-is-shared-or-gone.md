<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0281: What is made for a team is shared with it, or gone again

**Status:** Accepted, extends ADR-0068, ADR-0097
**Date:** 2026-12-28
**Decided by:** WS-67, on the answers of Nextcloud 36

## Context

The team view makes a folder, a Talk conversation, a collective or a calendar for a team. For all but the
collective the server needs two requests: make it, then share it with the team. The second can fail when the
first has worked. The web client leaves the unshared thing behind.

## Decision

- When sharing fails, the thing just made is deleted, and the person sees why sharing failed.
- Something that was there before is never touched: a folder that exists answers 405, and the person is asked
  for another name.
- A folder is shared with all rights, as on the web. A calendar is shared read-only, as on the web.
- Folder, conversation and collective are online commands (ADR-0068). A calendar goes through the
  calendar's own queue (`CalendarWriter`), because the mirror must know it. The sheet waits up to 30 seconds
  for the server to have it, and then shares it.
- A collective has the team's name. Only an administrator or the owner of the team is offered one, because the
  Collectives app refuses others. The name sent is the one the server made of it (`sanitizedName`): the app
  looks the team up by that, and makes a second team when it finds none.
- Calendars of the team are listed from the mirror. The server's list of team resources has no calendars.

## Consequences

- The list shows only the calendars that the reader shared with the team or has from it.
- A team that has a collective cannot be deleted until the collective is. The server says so, and the app
  shows the server's sentence.
- If the clean-up fails as well, for example when the connection is lost between the two, the unshared thing
  stays in the person's own files, conversations or calendars.

## Alternatives considered

**Keep it and offer "Share again".** It needs a state for something that is neither the team's nor wanted.
