// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import GRDB
import Testing

@testable import NCMailStore

/// What mail asks the calendar about its own rows (ADR-0245).
@Suite("Calendar hint queries", .serialized)
struct CalendarHintQueryTests {
    private static let hour: Int64 = 3_600

    private struct Fixture {
        var store: MailStore
        var loginId: Int64
        var calendars: [CalendarRecord]
        func id(_ index: Int) throws -> Int64 { try #require(calendars[index].id) }
    }

    private func fixture() async throws -> Fixture {
        let store = try MailStore.inMemory()
        try await Seed.base(store)
        let loginId = try #require(try await store.ensureLogin(Seed.identity).id)
        let calendars = try await store.syncCalendars(
            [
                CalendarRecord(loginId: loginId, url: "/personal/", isDefaultSchedule: true, fetchedAt: 1),
                CalendarRecord(loginId: loginId, url: "/kitchen/", position: 1, fetchedAt: 1),
            ], loginId: loginId)
        return Fixture(store: store, loginId: loginId, calendars: calendars)
    }

    private static func object(
        _ uid: String, start: Int64 = 0, end: Int64? = 3_600, ics: String = "BEGIN:VCALENDAR"
    ) -> CalendarObjectWrite {
        CalendarObjectWrite(
            href: "\(uid).ics", etag: nil, uid: uid, component: "VEVENT", ics: ics, summary: uid, firstStart: start,
            lastEnd: end)
    }

    @Test("a window has its invitations, every message about them, and the best copy first")
    func window() async throws {
        let f = try await fixture()
        try await f.store.upsert(envelopes: (1...4).map { Seed.envelope(remoteId: $0, sentAt: 100 + $0) })
        for id in [Int64(1), 3] {
            try await f.store.upsert(
                body: MessageBodyWrite(fetchedAt: 1, schedulingJSON: try RecordedInvitation.schedulingJSON()), for: id)
        }
        try await f.store.upsert(calendarObjects: [Self.object(RecordedInvitation.uid)], calendarId: try f.id(1))
        try await f.store.upsert(calendarObjects: [Self.object(RecordedInvitation.uid)], calendarId: try f.id(0))

        var windows = f.store.observeInvitations(messageIds: [2, 3, 4]).makeAsyncIterator()
        let window = try #require(try await windows.next())
        let key = InvitationKey(loginId: f.loginId, uid: RecordedInvitation.uid)
        #expect(window.rows == [3: key])
        #expect(window.accountIds == [3: Seed.envelope(remoteId: 3, sentAt: 103).accountId])
        // The first message is not on screen and still says something about the event.
        #expect(window.facts[key]?.messages.map(\.id) == [1, 3])
        #expect(window.facts[key]?.objects.map(\.calendarId) == [try f.id(0), try f.id(1)])

        try await f.store.deleteCalendarObjects(hrefs: ["\(RecordedInvitation.uid).ics"], calendarId: try f.id(0))
        #expect(try await windows.next()?.facts[key]?.objects.count == 1)
        #expect(
            try await f.store.read { try MailStore.fetchInvitations($0, messageIds: [2, 4]) } == InvitationWindow())
        #expect(try await f.store.read { try MailStore.fetchInvitations($0, messageIds: []) } == InvitationWindow())
    }

    @Test("several times are read without what lies between them")
    func ranges() async throws {
        let f = try await fixture()
        let day: Int64 = 86_400
        try await f.store.upsert(
            calendarObjects: [
                Self.object("first", start: 100 * day, end: 100 * day + Self.hour),
                Self.object("between", start: 150 * day, end: 150 * day + Self.hour),
                Self.object("second", start: 200 * day, end: 200 * day + Self.hour),
                Self.object("series", start: 50 * day, end: nil),
                Self.object("later series", start: 300 * day, end: nil),
            ], calendarId: try f.id(0))
        let times = [100 * day..<100 * day + 60, 200 * day..<200 * day + 60]
        var values = f.store.observeCalendarObjects(overlappingAnyOf: times).makeAsyncIterator()
        #expect(try await values.next()?.map(\.uid) == ["series", "first", "second"])
        var none = f.store.observeCalendarObjects(overlappingAnyOf: []).makeAsyncIterator()
        #expect(try await none.next()?.isEmpty == true)

        let plan = try await f.store.read { db in
            try Row.fetchAll(
                db, sql: "EXPLAIN QUERY PLAN " + MailStore.rangesSQL,
                arguments: ["ranges": "[[0,1]]", "loginId": nil]
            ).map { $0["detail"] as String }
        }
        #expect(plan.filter { $0.contains("SEARCH o USING") && $0.contains("idxCalendarObjectRange") }.count == 2)
    }

    @Test("an event is found by the invitation, and by the link of the message it was made from")
    func aboutMessages() async throws {
        let f = try await fixture()
        try await f.store.upsert(envelopes: (1...2).map { Seed.envelope(remoteId: $0, sentAt: 100 + $0) })
        try await f.store.upsert(
            body: MessageBodyWrite(fetchedAt: 1, schedulingJSON: try RecordedInvitation.schedulingJSON()), for: 1)
        let link = "%3C0123456789-0123456789-0123456789-0123456789%40mail.example.invalid%3E"
        // As it is on the server, broken after 75 bytes.
        let folded = "URL:ncmail://open/" + link.prefix(57) + "\r\n " + link.dropFirst(57)
        try await f.store.upsert(
            calendarObjects: [
                Self.object(RecordedInvitation.uid), Self.object("made", ics: "BEGIN:VEVENT\r\n\(folded)\r\n"),
                Self.object("other", ics: "URL:ncmail://open/%3Canother%3E"),
            ], calendarId: try f.id(0))
        func found(_ ids: [Int64], _ link: String?) async throws -> [String?] {
            var values = f.store.observeCalendarObjects(aboutMessages: ids, link: link, loginId: f.loginId)
                .makeAsyncIterator()
            return try #require(try await values.next()).map(\.uid)
        }
        #expect(try await found([1, 2], link) == [RecordedInvitation.uid, "made"])
        #expect(try await found([2], link) == ["made"])
        #expect(try await found([2], nil).isEmpty)
        #expect(try await found([2], "%3Cunknown%3E").isEmpty)
    }

    @Test("only the server's own list of users says who somebody is there")
    func serverUsers() async throws {
        let f = try await fixture()
        let books = try await f.store.syncAddressBooks(
            [
                AddressBookRecord(loginId: f.loginId, url: "/books/ada/contacts/"),
                AddressBookRecord(loginId: f.loginId, url: "/books/ada/z-server-generated--system/", position: 1),
            ], loginId: f.loginId)
        func add(_ uid: String, _ emails: [String], to book: Int) async throws {
            try await f.store.upsert(
                contact: ContactRecord(
                    addressBookId: try #require(books[book].id), href: "\(uid).vcf", uid: uid, vcard: "", syncedAt: 1),
                emails: emails.enumerated().map { ContactEmailRecord(contactId: 0, position: $0, email: $1) })
        }
        try await add("card-of-sookie", ["sookie@example.invalid"], to: 0)
        try await add("sookie", ["Sookie@example.invalid", "chef@example.invalid"], to: 1)
        try await add("luke", [], to: 1)
        let users = try await f.store.serverUsers(
            withEmails: ["SOOKIE@example.invalid", "kirk@example.invalid"], loginId: f.loginId)
        #expect(users == ["sookie@example.invalid": "sookie"])
        #expect(
            try await f.store.emails(ofServerUsers: ["sookie", "luke", "card-of-sookie"], loginId: f.loginId)
                == ["sookie": "Sookie@example.invalid"])
        #expect(try await f.store.serverUsers(withEmails: ["sookie@example.invalid"], loginId: 99).isEmpty)
        #expect(try await f.store.contact(uid: "card-of-sookie", loginId: f.loginId)?.href == "card-of-sookie.vcf")
        #expect(try await f.store.contact(uid: "card-of-sookie", loginId: 99) == nil)
    }

    /// The list at fifty thousand messages with the question about invitations beside it.
    @Test func theListDoesNotWaitForItsInvitations() async throws {
        let store = try MailStore.inMemory()
        _ = try await PerformanceTests.seed(store)
        let loginId = try #require(try await store.ensureLogin(Seed.identity).id)
        let calendars = try await store.syncCalendars(
            [CalendarRecord(loginId: loginId, url: "/personal/", fetchedAt: 1)], loginId: loginId)
        let calendarId = try #require(calendars.first?.id)
        func measure(_ name: String) async throws {
            for size in [60, 180] {
                let ids = try await store.messages(mailboxId: 10, view: .flat, range: 0..<size).map(\.id)
                let list = try await PerformanceTests.best(of: 5) {
                    _ = try await store.messages(mailboxId: 10, view: .threaded, range: 0..<size)
                }
                let hints = try await PerformanceTests.best(of: 5) {
                    _ = try await store.read { try MailStore.fetchInvitations($0, messageIds: ids) }
                }
                reportMeasurement(
                    "\(name), \(size) rows: list \(String(format: "%.3f", list)) ms, "
                        + "invitations \(String(format: "%.3f", hints)) ms")
                #expect(hints < 50)
            }
        }
        try await measure("no invitations")
        // Every tenth message invites, and every event is in the calendar.
        let template = try RecordedInvitation.schedulingJSON()
        for id in stride(from: PerformanceTests.messageCount - 2_000, through: PerformanceTests.messageCount, by: 10) {
            let uid = "invitation-\(id)"
            try await store.upsert(
                body: MessageBodyWrite(
                    fetchedAt: 1, schedulingJSON: template.replacingOccurrences(of: RecordedInvitation.uid, with: uid)),
                for: id)
            try await store.upsert(
                calendarObjects: [Self.object(uid, ics: String(repeating: "x", count: 1_100))], calendarId: calendarId)
        }
        try await measure("one in ten")
    }
}
