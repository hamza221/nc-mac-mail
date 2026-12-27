<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Calendar in mail: the integration catalogue

*Every place in this app where knowing the calendar makes mail better. Most of it does not
exist in the Nextcloud web apps. The web's own features are in
[parity.md](parity.md#calendar); the rules are [ADR-0148](../decisions/0148-calendar-integrations-suggest-and-never-act.md).*

Found by walking the app's surfaces one by one. The hook column names the code each one
attaches to, checked at `0d66998`. A workstream is done with a row when its status says so,
with evidence, as in the parity matrix.

## Reading mail

| # | Integration | What the user gets | Hook | Workstream | Milestone | Status |
| --- | --- | --- | --- | --- | --- | --- |
| I1 | Agenda panel follows the message | Opening an invitation, or a message that names a date, moves the panel to that day | `RootSplitView`, `MessageView` | WS-51, WS-56 | M18 | Done: `AgendaFocusTests`, `MessageCalendarModelTests.invitationMovesThePanel`, `textMovesThePanel` |
| I2 | Date chip under the header | "Thu 14 Jan at 10:00 · You are free", with Create event beside it. Click for that day. The message body is never altered | `MessageBanners`; `NSDataDetector` on the mirrored text | WS-56 | M18 | Done: `MessageDateFinderTests`, `CalendarBusyTests`; pictures by `CalendarInMailRenderingTests` ([ADR-0217](../decisions/0217-a-date-is-shown-only-when-there-is-one.md)) |
| I3 | Invitation state in the message list | A chip with the time and Needs answer, Accepted or Overlaps; answer from the hover menu | `MessageListRow`; `schedulingJSON` joined to `calendarObject` by UID | WS-61 | M19 | Done: `MessageListHintsHostedTests.invitation`, `refusedAnswer`, `CalendarHintQueryTests` ([ADR-0245](../decisions/0245-the-list-reads-its-invitations-at-once.md)) |
| I4 | Waiting for your answer | All open invitations of every account at the top of the agenda panel, including those that never arrived by mail | `calendarObject` where your answer is NEEDS-ACTION | WS-56 | M18 | Done: `WaitingInvitationTests`, `CalendarStoreTests`; live by `InvitationLiveTests` |
| I5 | Thread and event know each other | The thread header shows "Menu tasting, tomorrow at 10:00"; the event lists its mail thread | Same UID join, over `message.invitationUID` | WS-47, WS-56 | M18 | Done: `MessageCalendarModelTests.thread`. The event lists its messages in the editor's reading view and in its summary |
| I6 | What changed | A rescheduled meeting shows the old time struck through beside the new one | The earlier message with the same UID and a lower `SEQUENCE` | WS-56 | M19 | Done: `InvitationReadingTests` ([ADR-0215](../decisions/0215-the-card-shows-the-event-the-calendar-has.md)) |
| I7 | Who has answered | REPLY messages are summed up on the event: "4 accepted, 1 declined" | `InvitationReading.guests` | WS-56 | M19 | Done: `InvitationReadingTests`. On the card, and on the event when an answer only came by mail |

## Handling mail

| # | Integration | What the user gets | Hook | Workstream | Milestone | Status |
| --- | --- | --- | --- | --- | --- | --- |
| I8 | Snooze until an event | "After Board meeting, 15:00", and for an invitation "The morning of the event" | `SnoozePresets`, which already takes its clock and calendar as input | WS-61 | M19 | Done: `MessageListHintsHostedTests.snooze`, `CalendarHintsLogicTests.snooze` |
| I9 | Plan time for this message | Puts a block with a link to the message in your next free gap; the same as dropping the message on the agenda | `TriageContextMenu`, `MessageDragPayload` | WS-61 | M19 | Done: `MessageListHintsHostedTests.planTime`, `CalendarHintsLogicTests.gaps`, `next` ([ADR-0246](../decisions/0246-free-time-is-a-working-day-without-events.md)) |
| I10 | Reply with meeting, with real free times | The existing action, starting from times that suit everyone the server can check | WS-34's meeting sheet, replaced by the editor | WS-54, WS-56 | M20 | Entry done: opens the editor with people, date and the thread's title and description, `EventFromMessageTests` ([ADR-0218](../decisions/0218-an-event-from-a-message-starts-in-the-editor.md)). Free times done: who is busy and up to three times that suit everybody are in the quick editor, one click each, `MeetingTimesTests`, `AttendeeHostedTests` ([ADR-0227](../decisions/0227-suggested-times-stay-in-the-day.md)) |
| I11 | Keep files with the meeting | Attach a message's files to the event it is about | `MessageAttachmentsView`, WS-33's Files actions | WS-61 | M20 | Done: `EventAndMailHostedTests.files`, `madeFromMessage`. The upload itself is `EventEditorLiveTests` |

## Writing mail

| # | Integration | What the user gets | Hook | Workstream | Milestone | Status |
| --- | --- | --- | --- | --- | --- | --- |
| I12 | Agenda while writing | A day beside the composer, made of the panel's parts | `ComposerScene` | WS-61 | M19 | Done: `ComposerHintsHostedTests.insertFreeTimes`, `picking` ([ADR-0248](../decisions/0248-the-composer-has-a-day-of-its-own.md)) |
| I13 | Insert free times | Pick slots in the panel; they are written into the text, with the time zone | `ComposerEditor` | WS-61 | M19 | Done: `ComposerHintsHostedTests.picking`, `insertFreeTimes`, `plainText`, `CalendarHintsLogicTests.freeTimes` |
| I14 | Clash hint | You write "Thursday at 10": a quiet line says "You have Supplier then" | `ComposerHints`, a line under the subject; it never blocks sending | WS-61 | M19 | Done: `ComposerHintsHostedTests.clash`, `ownEvent` |
| I15 | Recipient is away | "Sookie is away until 12 January", with the replacement the server names | `outOfOffice/{userId}/now` as a `serverResult` row; same-server users only | WS-61 | M20 | Done: `ComposerHintsHostedTests.away`, `noAbsences`, `ServerResultFetcherTests.absence` ([ADR-0247](../decisions/0247-a-recipients-absence-is-asked-by-their-account.md)) |
| I16 | Offer a booking link or a proposal | Insert an appointment link, or start a meeting proposal with the recipients | WS-57's appointments and proposals: `BookingCenter.links(loginId:)` and `propose(to:title:loginId:)`, both tested (`BookingCenterTests`) | WS-57, WS-61 | M20 | Done: `ComposerHintsHostedTests.booking` |
| I17 | Send later, around meetings | "Before your meeting with Sookie, Thu 09:00" when a recipient is in an upcoming event | `SendLaterPreset` | WS-61 | M19 | Done: `ComposerHintsHostedTests.sendAroundMeeting`, `CalendarHintsLogicTests.sendAround` |

## People

| # | Integration | What the user gets | Hook | Workstream | Milestone | Status |
| --- | --- | --- | --- | --- | --- | --- |
| I18 | Next and last meeting on the contact card | With "Schedule meeting" under them | `ContactCardPopover`, `ContactDetailView`; `calendarAttendee` | WS-56 | M19 | Done: `EventFromMessageTests.contactMeetings` |
| I19 | Meet with a team | New event with every member invited | `TeamDetailView` | WS-61 | M20 | Done: `EventAndMailHostedTests.team`, `CalendarHintsLogicTests.team` |
| I20 | Birthdays | A birthday in the agenda opens the contact, with "Write" | Birthday calendar joined to `contact` | WS-61 | M20 | Done: `EventAndMailHostedTests.birthday` |

## The Mac

| # | Integration | What the user gets | Hook | Workstream | Milestone | Status |
| --- | --- | --- | --- | --- | --- | --- |
| I21 | Reminder actions | Join, Open thread, and "Running late", which opens a reply to all attendees | `MailNotificationCenter` | WS-58 | M20 | Done: `CalendarRemindersTests`, `CallLinkTests` |
| I22 | Quiet during meetings | Optional: new-mail banners wait until the current event ends, then arrive as one summary | `MailNotifier`, which already gates and summarises | WS-58 | M20 | Done: `MeetingQuietTests`; the switch in Settings: `CalendarSettingsHostedTests` |
| I23 | Today widget | Next event and unread mail together | `WidgetSnapshot` | WS-58 | M20 | Done: `EventFeedTests` |
| I24 | One search | ⌘⇧F and Spotlight find mail, people and events | `SearchModel`, `SpotlightIndexer` | WS-52, WS-58 | M19 | Done: `EventFeedTests`, `EventSearchTests` |
| I25 | New event from any app | Services menu and Share extension: selected text or a file becomes an event | `NSServices`, `SharedInbox` | WS-58 | M20 | Done, and opens once WS-53's editor is there: `EventRoutingTests` |
| I26 | Away means away | An all-day "away" event offers to set the autoresponder for the same days; setting the autoresponder offers the event | `OutOfOfficeDraft`; `followSystem` accounts already use the server's absence | WS-61 | M20 | Done: `EventAndMailHostedTests.vacation`, `form`, `awayEvent`, `CalendarHintsLogicTests.awayDays` ([ADR-0249](../decisions/0249-away-is-offered-both-ways-and-never-set.md)) |

## Looked at and left out

- **A "create event" step in quick actions.** The server owns the list of steps
  (`QuickActionStep`); a step it does not know cannot be saved. Worth proposing upstream.
- **Underlining dates inside the message.** The message web view shows the sender's document
  and runs no scripts. The chip under the header does the same job without touching it.
- **Adding events by itself** when a message looks like a booking. A wrong event is worse than
  one click. Itinerary cards keep their Import button.
- **Showing why a colleague is busy.** Free/busy tells busy or free, and that is all we show.
- **Setting the user's status during meetings.** The server already does it.
