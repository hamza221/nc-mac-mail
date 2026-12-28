// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The cards of one message over a real mirror and queue, offline.
@Suite("Calendar in a message")
@MainActor
struct MessageCalendarModelTests {
    private typealias Fixture = MailCalendarFixture
    private static let weekly = "RRULE:FREQ=WEEKLY;COUNT=20"

    private func target(_ cards: Fixture.Cards) async -> CalendarRecord? {
        _ = await waitUntil { !cards.model.eventCalendars.isEmpty && cards.reading != nil }
        return cards.model.eventCalendars.first
    }

    // MARK: Answering

    @Test("an answer is one write, shows at once, and is there when the message is opened again")
    func answers() async throws {
        let f = try await Fixture()
        let message = try await f.message(1, ics: Fixture.ics())
        let cards = try await f.cards(for: message)
        let calendar = await target(cards)
        #expect(cards.reading?.state == .invited)
        // Its calendars know the user by another address than the mail account's.
        #expect(cards.model.addresses == [Fixture.me, "lorelai@mail.example.invalid"])

        let invitation = try #require(cards.model.invitations.first)
        await cards.model.answer(invitation, .tentative, comment: nil, in: calendar)
        #expect(cards.model.failure == nil)
        #expect(await waitUntil { cards.reading?.state == .answered(.tentative) })
        #expect(cards.reading?.calendarId == f.personal)
        // Changing it folds into the same write, and there is still one event.
        await cards.model.answer(invitation, .accepted, comment: "See you", in: calendar)
        #expect(await waitUntil { cards.reading?.state == .answered(.accepted) })
        let writes = try await f.queue.pendingDAVWrites(loginId: f.loginId)
        #expect(writes.count == 1)
        #expect(writes.first?.kind == .calendarAnswer)
        #expect(try await f.store.calendarObjects(uid: "tasting", loginId: f.loginId).count == 1)

        let reopened = try await f.cards(for: message)
        #expect(await waitUntil { reopened.reading?.state == .answered(.accepted) })
    }

    @Test("an answer goes onto the event the calendar has, and to the whole series or one date")
    func answersASeriesOrADate() async throws {
        let f = try await Fixture()
        try await f.hold(Fixture.ics(method: nil, extra: [Self.weekly]))
        let message = try await f.message(1, ics: Fixture.ics(extra: [Self.weekly]))
        let cards = try await f.cards(for: message)
        let calendar = await target(cards)
        let invitation = try #require(cards.model.invitations.first)
        let second = try #require(cards.reading?.dates[1])

        await cards.model.answer(invitation, .accepted, comment: nil, in: calendar)
        #expect(await waitUntil { cards.reading?.state == .answered(.accepted) })
        #expect(cards.reading?.answeredDates.isEmpty == true)

        await cards.model.answer(invitation, .declined, comment: nil, on: second.id, in: calendar)
        #expect(await waitUntil { cards.reading?.answeredDates.map(\.date) == [second] })
        #expect(cards.reading?.state == .answered(.accepted))
        let objects = try await f.store.calendarObjects(uid: "tasting", loginId: f.loginId)
        #expect(objects.map(\.href) == ["held.ics"])
        #expect(try await f.queue.pendingDAVWrites(loginId: f.loginId).count == 1)
    }

    @Test("answering an old mail keeps the event as it is now")
    func answersAnOldMail() async throws {
        let f = try await Fixture()
        try await f.hold(
            Fixture.ics(
                method: nil, start: "20270115T150000", end: "20270115T160000", sequence: 2, title: "Tasting, moved"))
        let cards = try await f.cards(for: try await f.message(1, ics: Fixture.ics()))
        let calendar = await target(cards)
        #expect(cards.reading?.isOutdated == true)
        await cards.model.answer(try #require(cards.model.invitations.first), .accepted, comment: nil, in: calendar)
        #expect(await waitUntil { cards.reading?.state == .answered(.accepted) })
        let ics = try #require(try await f.store.calendarObjects(uid: "tasting", loginId: f.loginId).first?.ics)
        let event = try #require(try ICalendar.parse(ics).events.first)
        #expect(event.summary == "Tasting, moved")
        #expect(event.start?.raw == "20270115T150000")
    }

    @Test("answering a message about one date does not answer the newer series")
    func answersOnlyTheOfferedDate() async throws {
        let f = try await Fixture()
        try await f.hold(Fixture.ics(method: nil, sequence: 2, extra: [Self.weekly]))
        let offered = Fixture.ics(
            start: "20270121T100000", end: "20270121T110000",
            extra: ["RECURRENCE-ID;TZID=Europe/Berlin:20270121T100000"])
        let cards = try await f.cards(for: try await f.message(1, ics: offered))
        let calendar = await target(cards)
        let invitation = try #require(cards.model.invitations.first)
        await cards.model.answer(invitation, .accepted, comment: nil, in: calendar)
        #expect(await waitUntil { cards.reading?.state == .answered(.accepted) })
        let rows = try await f.store.calendarObjects(uid: "tasting", loginId: f.loginId)
        let events = try ICalendar.parse(try #require(rows.first).ics).events
        let series = try #require(events.first { $0.component.property("RRULE") != nil })
        #expect(series.attendee(matching: Fixture.me)?.partstat == .needsAction)
    }

    @Test("an answer given elsewhere appears on the open card")
    func answeredElsewhere() async throws {
        let f = try await Fixture()
        try await f.hold(Fixture.ics(method: nil))
        let cards = try await f.cards(for: try await f.message(1, ics: Fixture.ics()))
        _ = await target(cards)
        #expect(cards.reading?.state == .invited)
        try await f.hold(Fixture.ics(method: nil, answer: "DECLINED"))
        #expect(await waitUntil { cards.reading?.state == .answered(.declined) })
    }

    @Test("without a calendar nothing is written")
    func noCalendar() async throws {
        let f = try await Fixture()
        let cards = try await f.cards(for: try await f.message(1, ics: Fixture.ics()))
        _ = await target(cards)
        await cards.model.answer(try #require(cards.model.invitations.first), .accepted, comment: nil, in: nil)
        #expect(cards.model.failure != nil)
        #expect(try await f.queue.pendingDAVWrites(loginId: f.loginId).isEmpty)
    }

    // MARK: The panel

    @Test("the panel goes to the invitation, drawn while it is in no calendar, until a day is picked")
    func invitationMovesThePanel() async throws {
        let f = try await Fixture()
        let message = try await f.message(1, ics: Fixture.ics())
        let cards = try await f.cards(for: message)
        let calendar = await target(cards)
        let focus = AgendaFocus(clock: f.mirror.clock)
        focus.messageOpened(message)
        cards.model.publish(to: focus, openMessage: message)
        #expect(focus.day == CivilDay(year: 2027, month: 1, day: 14))
        #expect(focus.time == DateInterval(start: try f.date("2027-01-14 10:00"), duration: 3_600))
        #expect(focus.proposal?.title == "Menu tasting")

        let picked = CivilDay(year: 2027, month: 2, day: 1)
        focus.pick(picked)
        await cards.model.answer(try #require(cards.model.invitations.first), .accepted, comment: nil, in: calendar)
        #expect(await waitUntil { cards.model.proposal == nil })
        cards.model.publish(to: focus, openMessage: message)
        #expect(focus.proposal == nil)
        #expect(focus.day == picked)

        let other = try await f.message(2, text: "Nothing to see.")
        focus.messageOpened(other)
        // The old message's cards are slow to go.
        cards.model.publish(to: focus, openMessage: message)
        #expect(focus.day == f.mirror.clock.today)
    }

    @Test("a date in the text moves it too, and one that is quoted does not")
    func textMovesThePanel() async throws {
        let f = try await Fixture()
        let named = try await f.message(1, text: "Shall we meet on 14 January at 10:00?")
        let cards = try await f.cards(for: named)
        #expect(await waitUntil { cards.model.foundDate != nil })
        let focus = AgendaFocus(clock: f.mirror.clock)
        focus.messageOpened(named)
        cards.model.publish(to: focus, openMessage: named)
        #expect(focus.day == CivilDay(year: 2027, month: 1, day: 14))
        #expect(focus.proposal == nil)
        #expect(cards.model.busyTimes == [DateInterval(start: try f.date("2027-01-14 10:00"), duration: 3_600)])

        // Read half a year later: the day is still where the letter is about, and nobody asks who is free.
        let later = try await f.cards(for: named, now: "2027-07-01 09:00")
        #expect(await waitUntil { later.model.foundDate != nil })
        #expect(later.model.busyTimes.isEmpty)
    }

    @Test("an invitation is what the message is about, whatever its text says")
    func invitationBeforeText() async throws {
        let f = try await Fixture()
        let message = try await f.message(1, text: "Lunch is on 20 January.", ics: Fixture.ics())
        let cards = try await f.cards(for: message)
        _ = await target(cards)
        #expect(cards.model.foundDate == nil)
        #expect(cards.model.day == (try f.date("2027-01-14 10:00")))
    }

    // MARK: Thread and event

    @Test("a thread names its event, and the event lists the thread")
    func thread() async throws {
        let f = try await Fixture()
        let object = try await f.hold(Fixture.ics(method: nil))
        let thread = "<thread@example.invalid>"
        let first = try await f.message(1, ics: Fixture.ics(), thread: thread)
        let second = try await f.message(2, subject: "Re: Menu tasting", sentAt: "2027-01-05 08:30", thread: thread)
        var events = f.store.observeCalendarObjects(invitedBy: [first, second], loginId: f.loginId).makeAsyncIterator()
        let found = try #require(try await events.next())
        let line = try #require(
            ThreadEventLine.event(in: found, now: try f.date("2027-01-13 09:00"), timeZone: f.mirror.clock.timeZone))
        #expect(line.title == "Menu tasting")
        let when = EventWhen(calendar: f.mirror.clock.calendar, locale: Locale(identifier: "en_GB"))
        #expect(
            when.relative(line.date.start, hasTime: true, now: try f.date("2027-01-13 23:00")) == "tomorrow at 10:00")
        // The system joins day and time with a comma or with "at", depending on its version.
        let far = when.relative(line.date.start, hasTime: true, now: try f.date("2027-01-05"))
        #expect(far.hasPrefix("Thu 14 Jan") && far.hasSuffix(" 10:00"))

        var rows = f.store.observeInvitationMessages(uid: "tasting", loginId: f.loginId).makeAsyncIterator()
        let record = try #require(try await f.store.calendarObject(id: object))
        let mail = EventMail(
            record, try #require(try await rows.next()), addresses: [Fixture.me], timeZone: f.mirror.clock.timeZone)
        #expect(mail.messages.map(\.id) == [first])
        #expect(mail.guests == nil)
    }

    // MARK: Off

    @Test("one switch, remembered, and nothing shows without a calendar")
    func theSwitch() async throws {
        let f = try await Fixture()
        let shell = try await f.shell()
        #expect(shell.isInMail)
        shell.setShowsCalendarInMail(false)
        #expect(!shell.isInMail)
        #expect(shell.catalog.hasCalendars)
        let store = f.store
        for _ in 0..<500 where (try await store.metaValue(forKey: "calendar.inMail")) == nil { await Task.yield() }
        let next = CalendarShell(store: store, clock: f.mirror.clock)
        #expect(next.showsCalendarInMail)
        await next.load()
        #expect(!next.showsCalendarInMail)

        let empty = CalendarShell(store: try MailStore.inMemory(), clock: f.mirror.clock)
        empty.editor = CalendarTasksTests.RecordingEditor()
        #expect(!empty.isInMail && !empty.canCreateEvents)
    }
}
