// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The calendar writes with no drainer — offline: each one waits in the queue as one row.
@Suite("Calendar writes, offline")
@MainActor
struct CalendarActionsTests {
    private struct Fixture {
        let store: MailStore
        let queue: MutationQueue
        let actions: CalendarActions
        let personal: CalendarRecord
        let readOnly: CalendarRecord
        let tasks: CalendarRecord
        let loginId: Int64
        let accountId: Int64
    }

    private static let identity = ServerIdentity(serverURL: "https://cal.example.invalid/", loginName: "me")
    private static let base = "https://cal.example.invalid/remote.php/dav/calendars/me/"

    private func fixture() async throws -> Fixture {
        let store = try MailStore.inMemory()
        let loginId = try #require(try await store.ensureLogin(Self.identity).id)
        let accounts = try await store.upsert(accounts: [
            AccountWrite(
                identity: Self.identity, remoteId: 1, name: "Me", emailAddress: "user@example.com", rawJSON: "{}")
        ])
        try await store.syncCalendars(
            [
                CalendarRecord(
                    loginId: loginId, url: Self.base + "personal/", displayName: "Personal", isDefaultSchedule: true,
                    fetchedAt: 0),
                CalendarRecord(
                    loginId: loginId, url: Self.base + "contact_birthdays/", displayName: "Birthdays",
                    isWritable: false, position: 1, fetchedAt: 0),
                CalendarRecord(
                    loginId: loginId, url: Self.base + "tasks/", displayName: "Tasks", supportsEvents: false,
                    supportsTasks: true, position: 2, fetchedAt: 0),
            ],
            loginId: loginId)
        let calendars = try await store.calendars(loginId: loginId)
        let queue = MutationQueue(store: store)
        return Fixture(
            store: store, queue: queue, actions: CalendarActions(loginId: loginId, queue: queue),
            personal: try #require(calendars.first { $0.displayName == "Personal" }),
            readOnly: try #require(calendars.first { !$0.isWritable }),
            tasks: try #require(calendars.first { $0.supportsTasks }),
            loginId: loginId, accountId: try #require(accounts.first).id)
    }

    @Test func calendarChoicesFollowTheMirror() async throws {
        let f = try await fixture()
        let all = try await f.store.calendars(loginId: f.loginId)
        #expect(CalendarObjects.eventCalendars(all).map(\.displayName) == ["Personal"])
        #expect(CalendarObjects.taskCalendars(all).map(\.displayName) == ["Tasks"])
        #expect(CalendarObjects.preferred(CalendarObjects.eventCalendars(all))?.isDefaultSchedule == true)
    }

    @Test func aMissingEventCalendarHasItsReason() async throws {
        let f = try await fixture()
        #expect(CalendarObjects.missingEventCalendar(in: []) == .noCalendars)
        #expect(CalendarObjects.missingEventCalendar(in: [f.readOnly, f.tasks]) == .noneWritable)
        #expect(CalendarObjects.missingEventCalendar(in: [f.readOnly, f.tasks, f.personal]) == nil)
    }

    @Test func anAnswerIsOneQueuedPutInTheChosenCalendar() async throws {
        let f = try await fixture()
        let invitation = try #require(
            CalendarInvitation.invitations(schedulingJSON: try CalendarInvitationTests.recordedSchedulingJSON()).first)
        try await f.actions.answer(
            invitation, .accepted, comment: "  See you there ", addresses: CalendarInvitationTests.me, in: f.personal)

        let writes = try await f.queue.pendingDAVWrites(loginId: f.loginId)
        let write = try #require(writes.first)
        #expect(writes.count == 1)
        #expect(write.kind == .calendarAnswer)
        #expect(write.payload.calendarId == f.personal.id)
        #expect(write.payload.collectionHref == "/remote.php/dav/calendars/me/personal/")
        #expect(write.payload.href?.hasPrefix("/remote.php/dav/calendars/me/personal/") == true)
        #expect(write.payload.href?.hasSuffix(".ics") == true)
        #expect(write.payload.etag == nil)
        let body = try #require(write.payload.body)
        #expect(!body.contains("METHOD"))
        let event = try #require(try ICalendar.parse(body).events.first)
        #expect(event.uid == invitation.uid)
        // The user's line only, with the comment in both places the web writes it.
        let mine = try #require(event.attendee(matching: "user@example.com"))
        #expect(mine.partstat == .accepted)
        #expect(!mine.rsvp)
        #expect(mine.responseComment == "See you there")
        #expect(event.comment == "See you there")
        #expect(event.attendee(matching: "alice@example.net")?.role == "CHAIR")
        #expect(try await f.store.calendarObjects(uid: try #require(event.uid), loginId: f.loginId).count == 1)
    }

    /// "Send a reply to the organizer" off (nextcloud/mail#14578): the answer is still one
    /// queued put, marked to go out with `Schedule-Reply: F`, and carries no comment.
    @Test func withoutAReplyTheAnswerIsStillQueuedButNotScheduled() async throws {
        let f = try await fixture()
        let invitation = try #require(
            CalendarInvitation.invitations(schedulingJSON: try CalendarInvitationTests.recordedSchedulingJSON()).first)
        try await f.actions.answer(
            invitation, .declined, comment: "Not me", addresses: CalendarInvitationTests.me, sendReply: false,
            in: f.personal)

        let writes = try await f.queue.pendingDAVWrites(loginId: f.loginId)
        let write = try #require(writes.first)
        #expect(writes.count == 1)
        #expect(write.kind == .calendarAnswer)
        #expect(write.payload.scheduleReply == false)
        let body = try #require(write.payload.body)
        let event = try #require(try ICalendar.parse(body).events.first)
        #expect(event.attendee(matching: "user@example.com")?.partstat == .declined)
        #expect(event.attendee(matching: "user@example.com")?.responseComment == nil)
        #expect(event.comment == nil)

        // The default leaves scheduling to the server: no field on the row.
        try await f.actions.answer(
            invitation, .accepted, comment: nil, addresses: CalendarInvitationTests.me, in: f.personal)
        let second = try #require(try await f.queue.pendingDAVWrites(loginId: f.loginId).last)
        #expect(second.payload.scheduleReply == nil)
    }

    @Test func importSplitsTheFileByUIDWithItsTimezones() async throws {
        let f = try await fixture()
        let ics =
            "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Test//EN\r\nMETHOD:PUBLISH\r\n"
            + "BEGIN:VTIMEZONE\r\nTZID:Europe/Berlin\r\nEND:VTIMEZONE\r\n"
            + "BEGIN:VEVENT\r\nUID:a\r\nDTSTART;TZID=Europe/Berlin:20261112T090000\r\nSUMMARY:A\r\nEND:VEVENT\r\n"
            + "BEGIN:VEVENT\r\nUID:a\r\nRECURRENCE-ID;TZID=Europe/Berlin:20261113T090000\r\n"
            + "DTSTART;TZID=Europe/Berlin:20261113T100000\r\nSUMMARY:A moved\r\nEND:VEVENT\r\n"
            + "BEGIN:VEVENT\r\nUID:b\r\nDTSTART:20261114T090000Z\r\nSUMMARY:B\r\nEND:VEVENT\r\n"
            + "BEGIN:VEVENT\r\nDTSTART:20261115T090000Z\r\nSUMMARY:No UID\r\nEND:VEVENT\r\n"
            + "END:VCALENDAR\r\n"
        let count = try await f.actions.importFile(Data(ics.utf8), into: f.personal)
        #expect(count == 3)

        let bodies = try await f.queue.pendingDAVWrites(loginId: f.loginId).compactMap(\.payload.body)
        let objects = try bodies.map { try ICalendar.parse($0) }
        #expect(objects.count == 3)
        #expect(objects.allSatisfy { $0.method == nil })
        #expect(objects.map { $0.events.count } == [2, 1, 1])
        #expect(objects.allSatisfy { $0.timezones.count == 1 })
        #expect(objects[2].events.first?.uid?.isEmpty == false)
        #expect(Set(try await f.queue.pendingDAVWrites(loginId: f.loginId).compactMap(\.payload.href)).count == 3)
    }

    @Test func refusalsAreTyped() async throws {
        let f = try await fixture()
        var empty = ICalendar()
        empty.root.components = []
        await #expect(throws: CalendarWriteError.readOnly) {
            try await f.actions.put(empty, into: f.readOnly)
        }
        await #expect(throws: CalendarActions.Failure.nothingToImport) {
            try await f.actions.importFile(empty.serialize(), into: f.personal)
        }
        await #expect(throws: CalendarActions.Failure.noQueue) {
            try await CalendarActions(loginId: f.loginId, queue: nil).put(empty, into: f.personal)
        }
        #expect(try await f.queue.pendingDAVWrites(loginId: f.loginId).isEmpty)
    }

    @Test func aTaskLandsInTheTaskList() async throws {
        let f = try await fixture()
        try await f.actions.put(TaskDraft(title: "Follow up", note: "").calendar(uid: "t-9"), into: f.tasks)
        let write = try #require(try await f.queue.pendingDAVWrites(loginId: f.loginId).first)
        #expect(write.payload.collectionHref == "/remote.php/dav/calendars/me/tasks/")
        let body = try #require(write.payload.body)
        #expect(try ICalendar.parse(body).todos.first?.uid == "t-9")
    }

    /// A running cards model over the seeded iMIP message (the recorded one unless
    /// `schedulingJSON` says otherwise), once its invitation and calendars are in.
    private func runningModel(
        _ f: Fixture, schedulingJSON: String? = nil
    ) async throws -> (MessageCalendarModel, Task<Void, Never>) {
        let model = MessageCalendarModel(
            services: MessageViewServices(
                store: f.store,
                client: MailClient(
                    server: try #require(URL(string: "https://cal.example.invalid/")),
                    credentials: BasicCredentials(loginName: "me", appPassword: "x"), clientVersion: "test"),
                server: try #require(URL(string: "https://cal.example.invalid/")),
                queue: f.queue),
            now: { CalendarInvitationTests.before })
        let mailboxes = try await f.store.upsert(
            mailboxes: [MailboxWrite(accountId: f.accountId, remoteId: 1, name: "INBOX", displayName: "Inbox")],
            accountId: f.accountId)
        let mailboxId = try #require(mailboxes.first).id
        let messageId = try await CalendarTestSupport.seedImipMessage(
            store: f.store, accountId: f.accountId, mailboxId: mailboxId, schedulingJSON: schedulingJSON)

        let task = Task {
            await model.run(
                .init(messageId: messageId, remoteId: 263, accountId: f.accountId, loginId: f.loginId))
        }
        try await CalendarTestSupport.until {
            !model.readings.isEmpty && !model.calendars.isEmpty && model.guest != nil
        }
        return (model, task)
    }

    /// The cards' model over a mirrored body: the invitation appears, the `.ics` attachment
    /// is not offered beside it, and an answer flips the card to "answered".
    @Test func modelShowsTheInvitationAndRecordsTheAnswer() async throws {
        let f = try await fixture()
        let (model, task) = try await runningModel(f)
        defer { task.cancel() }

        let invitation = try #require(model.invitations.first)
        #expect(model.calendarAttachments.isEmpty)
        #expect(model.addresses.contains("user@example.com"))
        #expect(model.readings[invitation.id]?.state == .invited)

        await model.answer(invitation, .tentative, comment: nil, in: model.eventCalendars.first)
        #expect(model.failure == nil)
        try await CalendarTestSupport.until { model.readings[invitation.id]?.state == .answered(.tentative) }
        #expect(try await f.queue.pendingDAVWrites(loginId: f.loginId).count == 1)
    }

    /// nextcloud/mail#14577: with one calendar that takes events, "More options" still
    /// names it, and the answer goes there.
    @Test func aSingleWritableCalendarIsStillNamed() async throws {
        let f = try await fixture()
        let (model, task) = try await runningModel(f)
        defer { task.cancel() }

        #expect(model.answerTarget == .only(f.personal))
        #expect(model.answerCalendar(selected: nil) == f.personal)
        #expect(model.answerCalendar(selected: f.readOnly.id) == f.personal)
    }

    /// nextcloud/mail#14578 end to end over the mirror: a forwarded invitation that lists
    /// someone else offers the buttons, the answer is queued with the account added as
    /// ATTENDEE, and the reopened card reads it back from the mirror.
    @Test func modelLetsAnUninvitedRecipientAnswer() async throws {
        let f = try await fixture()
        let scheduling = try CalendarInvitationTests.scheduling(
            method: "REQUEST",
            CalendarInvitationTests.event(attendees: ["ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:bob@example.net"]))
        let (model, task) = try await runningModel(f, schedulingJSON: scheduling)
        defer { task.cancel() }

        let invitation = try #require(model.invitations.first)
        #expect(model.guest == MeetingAttendee(name: "Me", email: "user@example.com"))
        #expect(model.readings[invitation.id]?.state == .uninvited)

        await model.answer(invitation, .accepted, comment: "Can I join?", in: model.answerCalendar(selected: nil))
        #expect(model.failure == nil)
        try await CalendarTestSupport.until { model.readings[invitation.id]?.state == .answered(.accepted) }
        let write = try #require(try await f.queue.pendingDAVWrites(loginId: f.loginId).first)
        let body = try #require(write.payload.body)
        let event = try #require(try ICalendar.parse(body).events.first)
        let mine = try #require(event.attendee(matching: "user@example.com"))
        #expect(mine.commonName == "Me")
        #expect(mine.responseComment == "Can I join?")
        #expect(mine.role == nil)
        #expect(!body.contains("METHOD"))
        #expect(mine.partstat == .accepted)
        #expect(!mine.rsvp)
        #expect(event.attendee(matching: "bob@example.net")?.partstat == .needsAction)
        #expect(write.payload.scheduleReply == nil)
        let context = try #require(model.context)
        task.cancel()
        let reopened = MessageCalendarModel(services: model.services, now: { CalendarInvitationTests.before })
        let again = Task { await reopened.run(context) }
        defer { again.cancel() }
        try await CalendarTestSupport.until { reopened.readings[invitation.id]?.state == .answered(.accepted) }
    }
}
