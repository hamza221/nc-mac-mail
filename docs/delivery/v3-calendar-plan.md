<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# v3 plan: Nextcloud Calendar, inside this app

*Your calendar beside the message you are reading, and the full Nextcloud Calendar one button
away. Same window, database, queue and search as mail. The feature rows are in
[parity.md](../product/parity.md#calendar), the decisions are ADR-0140 to ADR-0151 (0150 is about releases).*

**Status: built and audited** on `claude/calendar-build`, not merged. Decided: the scope is every feature of
the web client (ADR-0140), and calendars and their edits belong to the Nextcloud login, not a mail account
(ADR-0149). ADR-0141, ADR-0142 and ADR-0148 are built as written and still `Proposed`. What is left is in
[Milestones](#milestones).

## Baseline

- Web client: `nextcloud/calendar` main at `49f09b9` (2026-12-22, `6.8.0-dev.1`), read in
  source. The dev server runs the same version on Nextcloud 36.
- This app: `main` at `0d66998` (1.0.0).

## What exists

| Layer | Have | Missing |
| --- | --- | --- |
| Formats | Lossless iCalendar parse and serialise, `ICalEvent`, `ICalTodo`, iMIP helpers; since WS-45 recurrence, floating times, `VTIMEZONE` lookup and writing, alarms, free/busy, per-occurrence edits | — |
| Network | The CalDAV surface: sync, writes, MOVE, sharing, publishing, subscriptions, trash bin, free/busy, principals, delegation, working hours; the Calendar app's appointment, proposal and settings routes; Talk rooms | Deck's assignees, from the reference API |
| Store | Calendars with all their properties, objects whole, attendees, event search, appointments, proposals, server snapshots | — |
| Sync | Since WS-49: calendars, delegated homes and every object, by token or ETag; the server check | — |
| Queue | Since WS-50: create, update, delete, move, "this and future", answer, and calendars themselves, sent by a drainer per login, with 412 merge and optimistic rows | — |
| UI | Cards in the message view, the agenda panel, every calendar view, the event editor with people, free times, rooms and Talk, calendar management, appointments and proposals, settings, reminders, widget, and the hooks in mail | A day of all rooms side by side |

## Measured on the dev server, 2026-12-24

Read-only requests over basic authentication, Nextcloud 36 and Calendar 6.8.0-dev.1.

| Question | Answer | Consequence |
| --- | --- | --- |
| Does `sync-collection` work on calendars? | Yes, on own and birthday calendars. `inbox`, `outbox` and `trashbin` answer 415 | The contacts sync loop carries over |
| Can a client read the Calendar app's settings? | No. `config/{key}` is POST only (GET answers 405), and so is the provisioning route | [ADR-0146](../decisions/0146-calendar-preferences-are-local-and-written-through.md) |
| Can it read appointments and proposals? | Yes: `GET /index.php/apps/calendar/v1/appointment_configs` with `OCS-APIRequest` (412 without it), and `POST /ocs/v2.php/calendar/proposal/list` | Both can be mirrored rows |
| Does free/busy work? | Yes: POST a `VFREEBUSY` to the schedule outbox. An unknown attendee comes back as `3.7` inside a 200 | Unknown is a state of its own, never "free" |
| Does the server expand recurrences? | Yes: `calendar-query` with `<c:expand>` | It is the test oracle for our engine ([ADR-0143](../decisions/0143-our-own-recurrence-engine-tested-against-the-server.md)) |
| Can the trash bin be listed with PROPFIND? | No, 501. The web client uses a REPORT | WS-46 records that request |
| Where are delegation and rooms? | `calendar-proxy-{read,write}` groups on the principal; `principals/calendar-rooms/` | Plain DAV, no app route |

Read in source, not probed: proposals are limited to 10 requests a minute per route and
creating an appointment configuration to 10 per 20 minutes. Calendar properties
`default-alarm-part-day`, `default-alarm-full-day` and `disable-alarm-notifications` live in
`http://nextcloud.com/ns`. Subscriptions sync as calendars only when the request carries
`X-NC-CalDAV-Webcal-Caching: On`.

## The shape

```mermaid
flowchart LR
    S[CalDAV server] -->|sync-collection + multiget| M[CalendarMirror]
    M --> DB[(calendarObject)]
    DB -->|objects overlapping a range| X[Recurrence engine]
    X --> V[Day, week, month, year, list]
    X --> A[Reminders, widget, Spotlight]
    DB --> I[Invitation card in mail]
    V -->|edit| Q[Queue row + local row]
    I -->|answer| Q
    Q -->|PUT, DELETE, MOVE| S
```

The invariant holds unchanged: the network only writes to the database. Free/busy, room
search and proposals are server-computed, so their answers are `serverResult` rows
([ADR-0067](../decisions/0067-server-results-are-rows.md)). Sharing, publishing, delegation,
appointments and proposals need the server's verdict, so they are online commands
([ADR-0068](../decisions/0068-settings-commands.md)).

## Servers differ

Plain CalDAV is used directly and needs no app. Everything newer has a minimum server version
in code, taken from the published releases, and everything that belongs to an app is shown
only where that app is enabled for the user. The app reads both during setup, at every
launch, and from a button in Settings. What the server lacks is hidden
([ADR-0151](../decisions/0151-server-features-come-from-the-version-and-the-app-list.md)). The
versions are in [server-features.md](../reference/server-features.md).

A workstream is not done until its feature was seen hidden on a server without it, as well as
working on one that has it.

## Calendar in mail

This is the product; parity is what stands behind it
([ADR-0141](../decisions/0141-calendar-lives-in-mail-and-opens-full-from-a-button.md)).

```
┌──────────┬───────────────┬──────────────────────────────┬──────────────────┐
│ MAILBOXES│ MESSAGES      │ MESSAGE        [▦ Calendar]  │ AGENDA       [×] │
│          │               │                              │  ‹  Thu 14 Jan › │
│ Inbox  7 │ ● Lorelai     │ Menu tasting                 │ 09 ┌───────────┐ │
│ Sent     │   Menu tasting│ ┌──────────────────────────┐ │    │ Stand-up  │ │
│ Drafts   │               │ │ Thu 14 Jan, 10:00–11:00  │ │ 10 ├╌╌╌╌╌╌╌╌╌╌╌┤ │
│          │   Sookie      │ │ ⚠ Overlaps "Supplier"    │ │    ╎Menu tasting╎│
│          │   Rota        │ │ Accept  Maybe  Decline   │ │    │ Supplier  │ │
│          │               │ └──────────────────────────┘ │ 11 └───────────┘ │
└──────────┴───────────────┴──────────────────────────────┴──────────────────┘
```

- **The agenda panel follows the message.** An invitation, or a message that names a date,
  moves the panel to that day. The invitation is drawn dashed among the real events.
- **The Calendar button opens the full view** in the same window, on the day the panel shows.
  The same button goes back to the same message at the same scroll position.
- **Invitations know the calendar.** The card shows an answer given on any device, and what it
  collides with. This closes the gap ADR-0101 recorded (ADR-0215).
- **Mail becomes events.** "Create event from message", or dropping a message on the panel or
  the grid, prefills title, attendees, a date found in the text, and a link to the message.
- **Events become mail.** "Email attendees" opens our composer; an attendee is a WS-26 bubble
  with its contact card. The event lists the mail thread it came from.
- **The composer can see your day.** The panel stays available while writing, and "Insert free
  times" puts the open slots of a day into the text.
- **One search, one queue, one notification centre.** ⌘⇧F finds events, offline edits sit in
  the same waiting-actions footer, reminders appear beside new-mail banners.

These are the main ones. The full list, 26 integrations with the code each attaches to, is
[calendar-integrations.md](../product/calendar-integrations.md). Many do not exist on the web.

WS-34's own "meeting" sheet is gone: there is one event editor.

## Workstreams

| ID | Title | Depends on | Owns | Size |
| --- | --- | --- | --- | --- |
| [WS-45](briefs/WS-45-calendar-engine.md) | iCalendar engine: recurrence, time zones, edit scopes, alarms | — | `NCMailCore/Calendar/**` | XL |
| [WS-46](briefs/WS-46-caldav-surface.md) | CalDAV and Calendar app API surface | — | `NCMailNet/DAV/**`, `NCMailNet/Endpoints/Endpoints+Calendar.swift` | L |
| [WS-47](briefs/WS-47-calendar-store.md) | Calendar store | — | `NCMailStore/**` calendar files | L |
| [WS-48](briefs/WS-48-calendar-grid.md) | Calendar grid | — | `NextcloudMail/CalendarGrid/**` | XL |
| [WS-49](briefs/WS-49-calendar-mirror.md) | Calendar object mirror; the feature check at setup, at launch and on request | 45, 46, 47 | `NCMailSync/Calendar/**` | L |
| [WS-50](briefs/WS-50-calendar-writes.md) | Calendar writes: the login's queue and drainer, queue kinds, 412 merge, move | 45, 46, 47 | `NCMailSync/Operations/**` calendar files, `NCMailSync/Calendar/Writes/**` | L |
| [WS-51](briefs/WS-51-calendar-shell.md) | Shell: the Calendar button, agenda panel, full-view switch, calendar list, commands | 47, 48 | `NextcloudMail/App/**`, `Views/Agenda/**`, `Views/CalendarSidebar/**`, `Commands/**` | L |
| [WS-52](briefs/WS-52-calendar-views.md) | Calendar views: wiring, drag, tasks, search | 48, 49, 50, 51 | `Views/CalendarBrowser/**` | XL |
| [WS-53](briefs/WS-53-event-editor.md) | Event editor: quick popover and full editor | 45, 50, 51 | `Views/EventEditor/**` except `Attendees/**` | XL |
| [WS-54](briefs/WS-54-attendees.md) | Attendees, free/busy, rooms, resources, Talk | 46, 53 | `Views/EventEditor/Attendees/**`, `NCMailSync/Scheduling/**` | L |
| [WS-55](briefs/WS-55-calendar-management.md) | Calendar management: create, subscribe, share, publish, trash, import, export, delegate | 46, 50, 51 | `Views/CalendarManagement/**`, `NCMailSync/Calendar/Management/**` | L |
| [WS-56](briefs/WS-56-calendar-in-mail.md) | Calendar in mail: invitation card on the mirror, panel follows the message, events from messages, composer and contacts | 49, 50, 51; its create flow also needs 53 | `Views/Calendar/**`, one entry point each in `Views/Message/**`, `Views/Composer/**` and `Views/Contacts/**` | L |
| [WS-57](briefs/WS-57-appointments-proposals.md) | Appointments and meeting proposals | 46, 48, 53 | `Views/Appointments/**`, `Views/Proposals/**`, `NCMailSync/Booking/**` | L |
| [WS-58](briefs/WS-58-reminders-and-system.md) | Reminders, widget, Spotlight, `.ics` and `webcal:` handling | 49, 51 | `Notifications/**`, `System/**`, `NextcloudMailWidgets/**`, `NextcloudMailShared/**`, `NextcloudMailShare/**`, `NextcloudMail.xcodeproj/**` | L |
| [WS-59](briefs/WS-59-calendar-settings.md) | Calendar settings, "Check server features" button | 51 | `Views/Settings/Calendar/**` | M |
| [WS-61](briefs/WS-61-calendar-aware-mail.md) | Calendar-aware mail: list chips, snooze, send later, composer, teams, autoresponder | 52, 53, 56; two rows also need 54 and 57 | `Views/CalendarHints/**`, one entry point per hook in the catalogue | L |
| [WS-60](briefs/WS-60-parity-audit.md) | Calendar parity audit, also on an older server and one without the Calendar app | all | Status columns of the Calendar matrix and the integration catalogue | M |

The ownership table in [workstreams.md](workstreams.md) governs everything not listed here.

```mermaid
flowchart LR
    A1[WS-45 engine] --> B1[WS-49 mirror]
    A2[WS-46 API] --> B1
    A3[WS-47 store] --> B1
    A1 --> B2[WS-50 writes]
    A2 --> B2
    A3 --> B2
    A3 --> B3[WS-51 shell]
    A4[WS-48 grid] --> B3
    B1 --> C1[WS-52 views]
    B2 --> C1
    B3 --> C1
    B2 --> C2[WS-53 editor]
    B3 --> C2
    B2 --> C4[WS-55 manage]
    B3 --> C4
    B1 --> D3[WS-58 reminders]
    B3 --> D3
    B3 --> D4[WS-59 settings]
    C2 --> C3[WS-54 attendees]
    B1 --> D1[WS-56 in mail]
    B2 --> D1
    B3 --> D1
    C2 -.->|create flow| D1
    C2 --> D2[WS-57 booking]
    C1 --> E1[WS-61 aware mail]
    C2 --> E1
    D1 --> E1
```

## Milestones

| M | Milestone | Workstreams | Demonstrable |
| --- | --- | --- | --- |
| M17 | It understands time | 45, 46, 47, 48 | Our expansion of every recorded series equals the server's; the grid playground scrolls a synthetic busy year |
| M18 | It is in your mail | 49, 50, 51, 56 (read and answer) | Open an invitation: the panel shows that day and the clash. Accept offline, reconnect, the organiser gets the reply. Answer on the web and see it on the card |
| M19 | It opens in full | 52, 53, 56 (create), 61 (first half) | Press Calendar, drag an event, press Mail, and be back at the same message. Create an event from a message |
| M20 | It does what the web client does, and more | 54, 55, 57, 58, 59, 61 (rest) | A recurring meeting with a room and a Talk link; "this and future"; share a calendar; restore from the trash; a reminder after the app has quit |
| M21 | It is at calendar parity | 60 | Every Calendar row and every integration row is `Done` with evidence or `Excluded` with an ADR |

**State, 2026-12-28.** M17 to M19 are met: their tests and live runs are in the parity rows. M20 is met but
for the room and the Talk link, which are built and were never seen against a server that has them. M21 is met
but for those two rows (K23, K24) and K8, which lacks the assignees of a Deck card.

All five ship together, as a beta from `main`. Before a stable release a person has to look at what no test
can: reminders and the widget in a signed build, VoiceOver by ear, reordering calendars with a real mouse.

## Risks

| Risk | Why it is real | What we do |
| --- | --- | --- |
| Recurrence is wrong in rare cases | The wrong day is worse than no day | Compare with the server's `<expand>` in CI fixtures; a rule we cannot expand is shown once, flagged, and never rewritten |
| A write emails people | The server sends iTIP on every PUT that changes attendees | Live tests invite only the dev server's own users; edits queued offline collapse to one PUT; the editor says who will be notified |
| "This and future" is two objects | A failure between the two writes loses or duplicates events | One queue row holding both; the new series is sent first, so an interruption duplicates and never loses |
| Queue rows belong to a mail account | `pendingOperation.accountId` cascades: removing that mail account drops waiting calendar edits, and a login without one cannot queue | They move to the login ([ADR-0149](../decisions/0149-calendar-and-contact-writes-belong-to-the-login.md)): WS-47 migrated the table, WS-50 added the login's drainer |
| The panel squeezes the message | Four columns do not fit a 13-inch window | It slides over the message where that would get less than 420 points (ADR-0201) |
| A feature is missing on the user's server | Older versions, or no Calendar app | Hidden by version and app list; every row is tested both ways |
| Shortcuts collide | The web calendar uses J, K, C, D, M; here J is Junk and C is New Message | One menu item per key, whose action and title follow whether mail or the full calendar is showing |
| Open pull requests overlap | #22 touches `Views/Calendar`, and #24, #25 and #26 add migrations with clashing `v5`/`v6` names | Merge those first; name the calendar migration `calendarObjects`, not a number |

## Open question

**App name.** "Nextcloud Mail" stops describing an app with a calendar. Nothing in this plan
depends on the answer, but M18's release notes do.
