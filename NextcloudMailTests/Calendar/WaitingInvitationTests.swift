// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import Testing

@testable import NextcloudMail

@Suite("Waiting invitations")
@MainActor
struct WaitingInvitationTests {
    private typealias Fixture = MailCalendarFixture

    private func model(_ f: Fixture, _ shell: CalendarShell) throws -> (WaitingInvitationsModel, Task<Void, Never>) {
        let model = WaitingInvitationsModel()
        let now = try f.date("2027-01-05 09:00")
        return (
            model,
            Task {
                await model.run(
                    store: f.store, logins: shell.catalog.logins, now: now, timeZone: f.mirror.clock.timeZone)
            }
        )
    }

    @Test("every login's open invitations, by date, without any mail")
    func all() async throws {
        let f = try await Fixture(logins: ["lorelai", "rory"])
        let yale = try await f.mirror.calendar("Yale", login: 1)
        try await f.hold(Fixture.ics(method: nil), name: "a")
        try await f.hold(
            Fixture.ics(
                method: nil, uid: "seminar", start: "20270107T100000", end: "20270107T110000", title: "Seminar"),
            in: yale, name: "b")
        try await f.hold(Fixture.ics(method: nil, uid: "done", answer: "ACCEPTED"), name: "c")
        try await f.hold(
            Fixture.ics(method: nil, uid: "over", start: "20270104T100000", end: "20270104T110000"), name: "d")
        // Lorelai asks herself nothing.
        try await f.hold(
            Fixture.ics(method: nil, uid: "own").replacingOccurrences(
                of: "mailto:\(Fixture.sookie)", with: "mailto:\(Fixture.me)"),
            name: "e")
        // Accepted, and one date was moved since: only that is asked again.
        try await f.hold(
            Fixture.ics(
                method: nil, uid: "weekly", answer: "ACCEPTED", title: "Weekly", extra: ["RRULE:FREQ=WEEKLY"],
                parts: [
                    [
                        "SUMMARY:Weekly", "RECURRENCE-ID;TZID=Europe/Berlin:20270121T100000",
                        "DTSTART;TZID=Europe/Berlin:20270122T100000", "DTEND;TZID=Europe/Berlin:20270122T110000",
                        "ORGANIZER:mailto:\(Fixture.sookie)", "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:\(Fixture.me)",
                    ]
                ]), name: "f")
        let shell = try await f.shell()
        let (model, task) = try model(f, shell)
        defer { task.cancel() }
        #expect(await waitUntil { model.invitations.count == 3 })
        #expect(model.invitations.map(\.title) == ["Seminar", "Menu tasting", "Weekly"])
        #expect(
            model.invitations.map(\.sessionId)
                == [f.mirror.logins[1], f.mirror.logins[0], f.mirror.logins[0]].map(\.sessionId))
        #expect(model.invitations.first?.organizer == "Sookie St. James")
        #expect(model.invitations.last?.onlyDate == ICalRecurrenceID(rawValue: "20270121T090000Z"))
        #expect(model.invitations.last?.date.start == (try f.date("2027-01-22 10:00")))

        // Answering takes the row away, and only answers that date.
        await model.answer(try #require(model.invitations.last), .declined, shell: shell)
        #expect(await waitUntil { model.invitations.count == 2 })
        #expect(model.failure == nil)
        let weekly = try #require(try await f.store.calendarObjects(uid: "weekly", loginId: f.loginId).first)
        #expect(
            try ICalendar.parse(weekly.ics).events.map { $0.attendee(matching: Fixture.me)?.partstat }
                == [.accepted, .declined])

        // Answered on a phone.
        try await f.hold(Fixture.ics(method: nil, answer: "ACCEPTED"), name: "a")
        #expect(await waitUntil { model.invitations.map(\.title) == ["Seminar"] })
    }

    @Test("an organiser without an email address asks as well")
    func organizerWithoutEmail() async throws {
        let f = try await Fixture()
        // As the server delivers it from a user who has none.
        try await f.hold(
            Fixture.ics(method: nil).replacingOccurrences(
                of: "mailto:\(Fixture.sookie)", with: "/remote.php/dav/principals/users/sookie/"))
        let (model, task) = try model(f, try await f.shell())
        defer { task.cancel() }
        #expect(await waitUntil { model.invitations.map(\.organizer) == ["Sookie St. James"] })
    }

    @Test("a login that is not running keeps its row and says why")
    func notRunning() async throws {
        let f = try await Fixture()
        try await f.hold(Fixture.ics(method: nil))
        let shell = try await f.shell()
        shell.writer = { _ in nil }
        let (model, task) = try model(f, shell)
        defer { task.cancel() }
        #expect(await waitUntil { model.invitations.count == 1 })
        await model.answer(try #require(model.invitations.first), .accepted, shell: shell)
        #expect(model.failure != nil)
        #expect(model.invitations.count == 1)
        #expect(model.busy.isEmpty)
    }
}
