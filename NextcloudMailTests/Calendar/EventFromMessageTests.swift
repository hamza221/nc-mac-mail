// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// What the editor is opened with (ADR-0218).
@Suite("Events from messages and contacts")
@MainActor
struct EventFromMessageTests {
    private typealias Fixture = MailCalendarFixture

    private func seed(
        _ f: Fixture, _ message: Int64, isMeeting: Bool = false, at range: CalendarGridRange? = nil
    ) async throws -> EventSeed {
        try #require(
            await MessageEventSeed.seed(
                messageId: message, in: f.store, isMeeting: isMeeting, at: range, now: try f.date("2027-01-05 09:00"),
                timeZone: f.mirror.clock.timeZone))
    }

    @Test("title, people, the date found, and the message")
    func fromAMessage() async throws {
        let f = try await Fixture()
        let message = try await f.message(
            1, subject: "Re: AW: Menu tasting", text: "Shall we meet on 14 January from 10:00 to 11:30?",
            to: [
                EnvelopeAddress(kind: .to, email: "Lorelai@mail.example.invalid", label: "Me"),
                EnvelopeAddress(kind: .to, email: "luke@example.invalid", label: nil),
                EnvelopeAddress(kind: .to, email: "SOOKIE@example.invalid", label: "Again"),
                EnvelopeAddress(kind: .cc, email: "kirk@example.invalid", label: "Kirk"),
            ])
        let made = try await seed(f, message)
        #expect(made.title == "Menu tasting")
        #expect(
            made.attendees == [
                EventSeed.Person(email: Fixture.sookie, name: "Sookie St. James"),
                EventSeed.Person(email: "luke@example.invalid", name: nil),
            ])
        #expect(made.start == (try f.date("2027-01-14 10:00")))
        #expect(made.end == (try f.date("2027-01-14 11:30")))
        #expect(!made.isAllDay)
        #expect(made.messageId == message)
        #expect(made.loginId == f.loginId)
        #expect(made.notes.isEmpty)
    }

    @Test("a day without a time is all day, and a date that is over is none")
    func dates() async throws {
        let f = try await Fixture()
        let day = try await seed(f, try await f.message(1, text: "The fair is on 14 January."))
        #expect(day.isAllDay)
        #expect(day.start == (try f.date("2027-01-14")))
        #expect(day.end == (try f.date("2027-01-15")))
        let over = try await seed(f, try await f.message(2, text: "The fair was on 3 January."))
        #expect(over.start == nil && !over.isAllDay)
    }

    @Test("nobody is invited from a list or a no-reply address")
    func nobodyInvited() async throws {
        let f = try await Fixture()
        let list = try await f.message(1, unsubscribe: "https://example.invalid/leave")
        #expect(try await seed(f, list).attendees.isEmpty)
        for address in ["no-reply@shop.example", "NoReply+7@shop.example", "do_not_reply@shop.example"] {
            #expect(MessageEventSeed.isNoReply(address))
        }
        #expect(!MessageEventSeed.isNoReply("norbert@example.invalid"))
        let robot = try await f.message(2, from: "noreply@shop.example")
        #expect(try await seed(f, robot).attendees.isEmpty)
    }

    @Test("reply with meeting starts with the opening of the message, and asks for the thread's title and description")
    func meeting() async throws {
        let f = try await Fixture()
        // Another number than the row's, as on any real server: the answer is kept under the row's.
        let message = try await f.message(9_001, text: "Line one\n\nLine two\n> quoted")
        let made = try await seed(f, message, isMeeting: true)
        #expect(made.notes == "Line one Line two" && made.usesThreadSummary)
        #expect(try await !seed(f, message).usesThreadSummary)

        let shell = try await f.shell()
        let identity = f.mirror.logins[0].identity
        let client = MailClient(
            server: try #require(URL(string: identity.serverURL)),
            credentials: BasicCredentials(loginName: "x", appPassword: "x"),
            transport: ReplayTransport.replaying(try FixtureBytes.data("thread-eventdata-populated.json")),
            clientVersion: "test")
        let results = ServerResultFetcher(store: f.store, client: client, identity: identity)
        var services = EventEditorServices(
            store: f.store, clock: shell.clock, logins: { shell.catalog.logins }, writer: { _ in nil })
        services.results = { _ in results }
        let model = try #require(try await EventEditorModel.new(made, day: shell.clock.today, services: services))
        defer { model.stop() }
        #expect(await waitUntil { model.draft.title == "Saturday Afternoon Bookshop Visit" })
        #expect(model.draft.notes.hasPrefix("* Meet at the bookshop"))
        #expect(model.draft.notes.hasSuffix("This description was generated by AI."))
        #expect(!model.isWaitingForSummary && !model.hasChanges)
    }

    // MARK: The drop

    @Test("a dropped message opens the editor where it was dropped, whatever date its text names")
    func drop() async throws {
        let f = try await Fixture()
        let message = try await f.message(1, text: "On 20 January?")
        let shell = try await f.shell()
        let editor = CalendarTasksTests.RecordingEditor()
        shell.editor = editor

        // As the message list puts it on the pasteboard.
        let provider = NSItemProvider()
        provider.register(MessageDragPayload(messageIds: [message, 99], sourceMailboxId: 1, accountId: 1))
        let slot = try GridFixture().range("2027-01-14 15:00", "2027-01-14 16:00")
        await CalendarChanges(shell: shell, isBesideMail: true).drop([provider], at: slot)
        #expect(editor.requests.count == 1)
        #expect(editor.seed?.start == slot.start)
        #expect(editor.seed?.end == slot.end)
        #expect(editor.seed?.messageId == message)
    }

    @Test("without an editor nothing is opened")
    func noEditor() async throws {
        let f = try await Fixture()
        let message = try await f.message(1)
        let shell = try await f.shell()
        #expect(!shell.canCreateEvents)
        await shell.openEditor(from: message)
        let editor = CalendarTasksTests.RecordingEditor()
        shell.editor = editor
        shell.scheduleMeeting(with: [.init(email: "luke@example.invalid", name: "Luke")], accountId: f.accounts[0].id)
        #expect(await waitUntil { editor.seed != nil })
        #expect(editor.seed?.attendees.map(\.email) == ["luke@example.invalid"])
        #expect(editor.seed?.loginId == f.loginId)
    }

    // MARK: Contacts

    @Test("the next and the last meeting with somebody")
    func contactMeetings() async throws {
        let mirror = try await CalendarMirrorFixture()
        let own = try await mirror.calendar("Personal")
        let shared = try await mirror.calendar("Kitchen") { $0.sharedBy = "/principals/users/sookie/" }
        let me = "ATTENDEE;PARTSTAT=ACCEPTED:mailto:\(CalendarMirrorFixture.ownAddress)"
        let sookie = "ORGANIZER:mailto:Sookie@example.invalid"
        func event(_ title: String, _ start: String, _ lines: [String], to calendar: Int64? = nil) async throws {
            try await mirror.add(
                title, ["SUMMARY:\(title)", "DTSTART;TZID=Europe/Berlin:\(start)", "DURATION:PT1H"] + lines,
                to: calendar ?? own)
        }
        try await event("Weekly", "20270107T100000", [sookie, me, "RRULE:FREQ=WEEKLY"])
        try await event("Yesterday", "20270113T100000", [sookie, me])
        try await event("Cancelled", "20270114T120000", [sookie, me, "STATUS:CANCELLED"])
        try await event("Not mine", "20270114T130000", [sookie], to: shared)
        try await event(
            "Refused", "20270114T140000",
            [sookie, "ATTENDEE;PARTSTAT=DECLINED:mailto:\(CalendarMirrorFixture.ownAddress)"])
        try await event(
            "They cannot", "20270114T150000",
            [
                "ORGANIZER:mailto:\(CalendarMirrorFixture.ownAddress)",
                "ATTENDEE;PARTSTAT=DECLINED:mailto:sookie@example.invalid",
            ])
        try await event("With Luke", "20270114T160000", ["ORGANIZER:mailto:luke@example.invalid", me])

        let entries = try await mirror.snapshot("2026-06-01", "2027-06-01").entries.values
        // During today's weekly meeting.
        let now = try GridFixture().date("2027-01-14 10:40")
        let pair = ContactMeetingPair(in: entries, with: ["chef@example.invalid", "SOOKIE@example.invalid"], now: now)
        #expect(pair.next?.details.title == "Weekly")
        #expect(pair.next?.start == (try GridFixture().date("2027-01-14 10:00")))
        #expect(pair.last?.details.title == "Yesterday")
        #expect(ContactMeetingPair(in: entries, with: ["kirk@example.invalid"], now: now) == ContactMeetingPair())
    }
}
