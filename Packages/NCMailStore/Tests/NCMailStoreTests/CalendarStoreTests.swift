// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import GRDB
import Testing

@testable import NCMailStore

@Suite("Calendar store")
struct CalendarStoreTests {
    private static let day: Int64 = 86_400
    private static let personal = "/cal/personal/"
    private static let work = "/cal/work/"

    private struct Fixture {
        var store: MailStore
        var loginId: Int64
        var personalId: Int64
        var workId: Int64

        func titles(_ range: Range<Int64>) async throws -> [String?] {
            try await store.calendarObjects(overlapping: range).map(\.summary)
        }
    }

    private static func calendar(_ url: String, _ change: (inout CalendarRecord) -> Void = { _ in }) -> CalendarRecord {
        var row = CalendarRecord(loginId: 0, url: url, fetchedAt: 1)
        change(&row)
        return row
    }

    private func fixture() async throws -> Fixture {
        let store = try MailStore.inMemory()
        let loginId = try #require(try await store.ensureLogin(Seed.identity).id)
        let calendars = try await store.syncCalendars(
            [
                Self.calendar(Self.personal) { $0.isDefaultSchedule = true },
                Self.calendar(Self.work) { $0.position = 1 },
            ],
            loginId: loginId)
        return Fixture(
            store: store, loginId: loginId, personalId: try #require(calendars.first?.id),
            workId: try #require(calendars.last?.id))
    }

    private static func object(
        _ name: String, uid: String? = nil, start: Int64? = 0, end: Int64? = 3600, ics: String = "BEGIN:VCALENDAR",
        location: String? = nil, description: String? = nil, attendees: [CalendarAttendeeWrite] = []
    ) -> CalendarObjectWrite {
        CalendarObjectWrite(
            href: "\(name).ics", etag: "\"1\"", uid: uid ?? name, component: "VEVENT", ics: ics, summary: name,
            firstStart: start, lastEnd: end, location: location, description: description, attendees: attendees)
    }

    // MARK: Management

    @Test func sharingIsWrittenWithoutTheRestOfTheRow() async throws {
        let f = try await fixture()
        var edited = try #require(try await f.store.calendar(id: f.personalId))
        edited.displayName = "Renamed here"
        try await f.store.upsert(calendar: edited)
        try await f.store.setCalendarSharing(sharesJSON: "[1]", publishURL: "https://x/p", calendarId: f.personalId)
        let row = try #require(try await f.store.calendar(id: f.personalId))
        #expect(row.sharesJSON == "[1]" && row.publishURL == "https://x/p" && row.displayName == "Renamed here")
        try await f.store.setCalendarSharing(sharesJSON: "[]", publishURL: nil, calendarId: f.personalId)
        #expect(try await f.store.calendar(id: f.personalId)?.publishURL == nil)
        #expect(try await f.store.calendar(id: f.workId)?.sharesJSON == "[]")
    }

    @Test func anExportReadsAHiddenCalendarToo() async throws {
        let f = try await fixture()
        try await f.store.upsert(
            calendarObjects: [
                Self.object("late", start: 9), Self.object("early"), Self.object("undated", start: nil, end: nil),
            ],
            calendarId: f.workId)
        var hidden = try #require(try await f.store.calendar(id: f.workId))
        hidden.isEnabled = false
        try await f.store.upsert(calendar: hidden)
        #expect(try await f.store.calendarObjects(calendarId: f.workId).map(\.summary) == ["undated", "early", "late"])
        #expect(try await f.store.calendarObjectCount(calendarId: f.workId) == 3)
        #expect(try await f.store.calendarObjects(calendarId: f.personalId).isEmpty)
    }

    // MARK: The list

    /// The regression this workstream exists to prevent: a list pass used to delete and
    /// reinsert every calendar, which would now take every event with it.
    @Test func aListPassKeepsIdsObjectsAndTheSyncToken() async throws {
        let f = try await fixture()
        try await f.store.upsert(calendarObjects: [Self.object("tasting")], calendarId: f.personalId)
        try await f.store.setCalendarSyncToken("token-1", lastSyncAt: 50, calendarId: f.personalId)

        let after = try await f.store.syncCalendars(
            [
                Self.calendar(Self.personal) {
                    $0.displayName = "Renamed"; $0.isEnabled = false; $0.fetchedAt = 2; $0.isMuted = true
                    $0.defaultAlarmPartDay = -900; $0.sharesJSON = #"[{"href":"x"}]"#; $0.position = 5
                },
                Self.calendar("/cal/new/"),
            ],
            loginId: f.loginId)

        #expect(after.map(\.url) == ["/cal/new/", Self.personal])  // work is gone from the server
        let personal = try #require(after.last)
        #expect(personal.id == f.personalId)
        #expect(personal.syncToken == "token-1" && personal.lastSyncAt == 50)
        #expect(personal.displayName == "Renamed" && !personal.isEnabled && personal.isMuted)
        #expect(personal.defaultAlarmPartDay == -900 && personal.sharesJSON == #"[{"href":"x"}]"#)
        #expect(try await f.store.calendarObject(calendarId: f.personalId, href: "tasting.ics") != nil)
    }

    @Test func eachHomeIsMergedOnItsOwn() async throws {
        let f = try await fixture()
        let boss = "/principals/users/boss/"
        try await f.store.syncCalendars([Self.calendar("/cal/boss/")], loginId: f.loginId, delegatorURL: boss)
        try await f.store.syncCalendars([Self.calendar(Self.personal)], loginId: f.loginId)
        #expect(Set(try await f.store.calendars(loginId: f.loginId).map(\.url)) == [Self.personal, "/cal/boss/"])

        let after = try await f.store.syncCalendars([], loginId: f.loginId, delegatorURL: boss)
        #expect(after.map(\.url) == [Self.personal])
    }

    // MARK: Objects

    @Test func anObjectKeepsItsIdAndCountsItsVersions() async throws {
        let f = try await fixture()
        let ids = try await f.store.upsert(
            calendarObjects: [Self.object("a", attendees: [.init(email: "sookie@example.invalid")]), Self.object("b")],
            calendarId: f.personalId)
        #expect(Set(ids).count == 2)

        // The same text with a new ETag is what an upload's answer looks like: no new version,
        // so nothing is expanded again.
        var same = Self.object("a")
        same.etag = "\"2\""
        #expect(try await f.store.upsert(calendarObjects: [same], calendarId: f.personalId) == [ids[0]])
        var row = try #require(try await f.store.calendarObject(calendarId: f.personalId, href: "a.ics"))
        #expect(row.version == 1 && row.etag == "\"2\"")
        #expect(try await f.store.calendarAttendees(objectId: row.id).isEmpty)

        try await f.store.upsert(
            calendarObjects: [Self.object("a", ics: "BEGIN:VCALENDAR\nX:1")], calendarId: f.personalId)
        row = try #require(try await f.store.calendarObject(calendarId: f.personalId, href: "a.ics"))
        #expect(row.id == ids[0] && row.version == 2)

        // The same href in another calendar is another object.
        let other = try await f.store.upsert(calendarObjects: [Self.object("a")], calendarId: f.workId)
        #expect(!ids.contains(try #require(other.first)))
        #expect(
            try await f.store.calendarObjectETags(calendarId: f.personalId) == ["a.ics": "\"1\"", "b.ics": "\"1\""])
    }

    @Test func deletingByHrefTakesTheAttendeesAndTheSearchRow() async throws {
        let f = try await fixture()
        try await f.store.upsert(
            calendarObjects: [
                Self.object("tasting", attendees: [.init(email: "a@example.invalid")]), Self.object("rota"),
            ],
            calendarId: f.personalId)
        try await f.store.upsert(calendarObjects: [Self.object("tasting")], calendarId: f.workId)

        try await f.store.deleteCalendarObjects(hrefs: ["tasting.ics", "never-seen.ics"], calendarId: f.personalId)

        #expect(try await f.store.calendarObjectETags(calendarId: f.personalId).keys.sorted() == ["rota.ics"])
        let left = try await f.store.read { db in
            try [
                Int.fetchOne(db, sql: "SELECT count(*) FROM calendarAttendee"),
                Int.fetchOne(db, sql: "SELECT count(*) FROM calendarSearch"),
            ]
        }
        #expect(left == [0, 2])
        #expect(try await f.store.searchCalendarObjects("tasting").map(\.calendarId) == [f.workId])
    }

    // MARK: Ranges

    @Test func aRangeHoldsWhatOverlapsItWidenedByADay() async throws {
        let f = try await fixture()
        let day = Self.day
        try await f.store.upsert(
            calendarObjects: [
                Self.object("two days before", start: 7 * day, end: 9 * day - 1),
                Self.object("ends the day before", start: 7 * day, end: 9 * day + 1),
                Self.object("spans", start: 1, end: 90 * day),
                Self.object("endless", start: 2, end: nil),
                Self.object("instant", start: 10 * day, end: 10 * day),
                Self.object("starts the day after", start: 12 * day - 1, end: 13 * day),
                Self.object("two days after", start: 12 * day, end: 13 * day),
                Self.object("endless later", start: 40 * day, end: nil),
                Self.object("no date", start: nil, end: nil),
            ],
            calendarId: f.personalId)

        #expect(
            try await f.titles(10 * day..<11 * day)
                == ["spans", "endless", "ends the day before", "instant", "starts the day after"])
        #expect(try await f.titles(5000 * day..<5001 * day) == ["endless", "endless later"])
    }

    @Test func hiddenCalendarsAndOtherLoginsStayOut() async throws {
        let f = try await fixture()
        let other = try #require(
            try await f.store.ensureLogin(
                ServerIdentity(serverURL: "https://two.example.invalid/", loginName: "grace")
            ).id)
        let theirs = try #require(
            try await f.store.syncCalendars([Self.calendar(Self.personal)], loginId: other).first?.id)
        try await f.store.upsert(calendarObjects: [Self.object("mine")], calendarId: f.personalId)
        try await f.store.upsert(calendarObjects: [Self.object("hidden")], calendarId: f.workId)
        try await f.store.upsert(calendarObjects: [Self.object("theirs")], calendarId: theirs)
        try await f.store.upsert(
            calendar: Self.calendar(Self.work) {
                $0.loginId = f.loginId; $0.isEnabled = false
            })

        #expect(try await f.titles(0..<10) == ["mine", "theirs"])
        let one = try await f.store.calendarObjects(overlapping: 0..<10, loginId: f.loginId)
        #expect(one.map(\.summary) == ["mine"])
        #expect(try await f.store.searchCalendarObjects("hidden").isEmpty)
    }

    /// Showing a calendar has to redraw the grid, and so does an event that arrives.
    @Test func aRangeObservationFiresForObjectsAndForVisibility() async throws {
        let f = try await fixture()
        var values = f.store.observeCalendarObjects(overlapping: 0..<10).makeAsyncIterator()
        #expect(try await values.next()?.isEmpty == true)

        try await f.store.upsert(calendarObjects: [Self.object("new")], calendarId: f.workId)
        #expect(try await values.next()?.map(\.summary) == ["new"])

        try await f.store.upsert(
            calendar: Self.calendar(Self.work) {
                $0.loginId = f.loginId; $0.isEnabled = false
            })
        #expect(try await values.next()?.isEmpty == true)
    }

    // MARK: UID and people

    @Test func theUsersOwnCopyComesFirst() async throws {
        let f = try await fixture()
        let calendars = try await f.store.syncCalendars(
            [
                Self.calendar("/cal/shared/") {
                    $0.sharedBy = "principals/users/alice"; $0.position = -1
                },
                Self.calendar(Self.work) { $0.isEnabled = false },
                Self.calendar(Self.personal) {
                    $0.isDefaultSchedule = true; $0.position = 9
                },
            ], loginId: f.loginId)
        for calendar in calendars {
            try await f.store.upsert(
                calendarObjects: [Self.object("copy", uid: "uid-1")], calendarId: try #require(calendar.id))
        }

        let copies = try await f.store.calendarObjects(uid: "uid-1", loginId: f.loginId)
        #expect(copies.prefix(2).map(\.calendarId) == [f.personalId, f.workId])
        #expect(copies.count == 3)

        var values = f.store.observeCalendarObject(uid: "uid-1", loginId: f.loginId).makeAsyncIterator()
        #expect(try await values.next() == copies.first)
        try await f.store.deleteCalendarObjects(hrefs: ["copy.ics"], calendarId: f.personalId)
        #expect(try await values.next()??.calendarId == f.workId)
    }

    @Test func aContactFindsTheirEventsByAnyAddressInAnyCase() async throws {
        let f = try await fixture()
        try await f.store.upsert(
            calendarObjects: [
                Self.object("past", start: 0, end: 10, attendees: [.init(email: "Sookie@Example.invalid")]),
                Self.object(
                    "both addresses", start: 100, end: 200,
                    attendees: [
                        .init(email: "sookie@example.invalid"), .init(email: "chef@example.invalid", isOrganizer: true),
                    ]),
                Self.object("series", start: 5, end: nil, attendees: [.init(email: "chef@example.invalid")]),
                Self.object("somebody else", start: 100, end: 200, attendees: [.init(email: "luke@example.invalid")]),
            ],
            calendarId: f.personalId)

        let addresses = ["sookie@example.invalid", "chef@example.invalid"]
        var all = f.store.observeCalendarObjects(withAnyOf: addresses).makeAsyncIterator()
        #expect(try await all.next()?.map(\.summary) == ["past", "series", "both addresses"])
        var ahead = f.store.observeCalendarObjects(withAnyOf: addresses, endingAfter: 50).makeAsyncIterator()
        #expect(try await ahead.next()?.map(\.summary) == ["series", "both addresses"])
    }

    // MARK: Search

    @Test func searchReadsTitlePlaceTextAndPeople() async throws {
        let f = try await fixture()
        try await f.store.upsert(
            calendarObjects: [
                Self.object("Menü tasting", location: "Dragonfly Inn"),
                Self.object("Rota", description: "Before the tasting"),
                Self.object("Supplier", attendees: [.init(email: "jackson@example.invalid", name: "Jackson B")]),
            ],
            calendarId: f.personalId)

        // A title match outranks one in the description.
        #expect(try await f.store.searchCalendarObjects("tasting").map(\.summary) == ["Menü tasting", "Rota"])
        #expect(try await f.store.searchCalendarObjects("menu drag").map(\.summary) == ["Menü tasting"])
        #expect(try await f.store.searchCalendarObjects("jackson").map(\.summary) == ["Supplier"])
        #expect(try await f.store.searchCalendarObjects("tasting", limit: 1).count == 1)
        #expect(try await f.store.searchCalendarObjects(" - ").isEmpty)

        // Rewriting the object rewrites its row: the old words no longer find it.
        var renamed = Self.object("Menü tasting")
        renamed.summary = "Wine evening"
        try await f.store.upsert(calendarObjects: [renamed], calendarId: f.personalId)
        #expect(try await f.store.searchCalendarObjects("dragonfly").isEmpty)
        #expect(try await f.store.searchCalendarObjects("wine").count == 1)
    }

    /// The calendar's own search: any word, any part of one, any of the five fields, live.
    @Test func anyTermInAnyFieldFindsAnEvent() async throws {
        let f = try await fixture()
        let luke = CalendarAttendeeWrite(email: "luke@diner.example", name: "Luke Danes")
        let organizer = CalendarAttendeeWrite(email: "sookie@inn.example", name: "Sookie", isOrganizer: true)
        try await f.store.upsert(
            calendarObjects: [
                Self.object("Board meeting"), Self.object("Rota", location: "Café"),
                Self.object("Supplier", description: "Bring the price list"),
                Self.object("Tasting", attendees: [organizer, luke]), Self.object("Other"),
            ], calendarId: f.personalId)
        func found(_ text: String) async throws -> [String?] {
            let terms = try #require(CalendarSearchTerms(text))
            var values = f.store.observeCalendarObjects(matching: terms).makeAsyncIterator()
            return try await values.next()?.map(\.summary) ?? []
        }
        #expect(try await found("OARD") == ["Board meeting"])
        #expect(try await found("cafe") == ["Rota"])
        #expect(try await found("price nowhere board") == ["Board meeting", "Supplier"])
        #expect(try await found("sookie") == ["Tasting"])
        #expect(try await found("inn.example") == ["Tasting"])
        #expect(try await found("danes") == ["Tasting"])
        #expect(try await found("%").isEmpty)
        #expect(CalendarSearchTerms(" \n ") == nil)

        var values = f.store.observeCalendarObjects(matching: try #require(CalendarSearchTerms("new")))
            .makeAsyncIterator()
        #expect(try await values.next()?.isEmpty == true)
        try await f.store.upsert(calendarObjects: [Self.object("new")], calendarId: f.workId)
        #expect(try await values.next()?.map(\.summary) == ["new"])
        try await f.store.upsert(
            calendar: Self.calendar(Self.work) {
                $0.loginId = f.loginId; $0.isEnabled = false
            })
        #expect(try await values.next()?.isEmpty == true)
    }

    @Test func unscheduledTasksAreTheOpenOnesWithoutADate() async throws {
        let f = try await fixture()
        func task(_ name: String, start: Int64? = nil, status: String? = nil) -> CalendarObjectWrite {
            var row = Self.object(name, start: start, end: start)
            row.component = "VTODO"
            row.status = status
            return row
        }
        try await f.store.upsert(
            calendarObjects: [
                task("order flour"), task("Call Luke", status: "NEEDS-ACTION"), task("done", status: "COMPLETED"),
                task("dated", start: 5), Self.object("endless", start: 1, end: nil),
            ], calendarId: f.personalId)
        try await f.store.upsert(calendarObjects: [task("At work")], calendarId: f.workId)
        var values = f.store.observeUnscheduledTasks().makeAsyncIterator()
        #expect(try await values.next()?.map(\.summary) == ["At work", "Call Luke", "order flour"])
        try await f.store.upsert(
            calendar: Self.calendar(Self.work) {
                $0.loginId = f.loginId; $0.isEnabled = false
            })
        #expect(try await values.next()?.map(\.summary) == ["Call Luke", "order flour"])
    }

    // MARK: Mail and events

    @Test func aBodyJoinsItsMessageToTheEvent() async throws {
        let f = try await fixture()
        try await Seed.base(f.store)
        try await f.store.upsert(envelopes: (1...2).map { Seed.envelope(remoteId: $0, sentAt: 100 + $0) })
        var values = f.store.observeMessages(invitationUID: RecordedInvitation.uid, loginId: f.loginId)
            .makeAsyncIterator()
        #expect(try await values.next()?.isEmpty == true)

        let body = MessageBodyWrite(fetchedAt: 1, schedulingJSON: try RecordedInvitation.schedulingJSON())
        try await f.store.upsert(body: body, for: 1)
        #expect(try await values.next()?.map(\.id) == [1])

        // A flag change rewrites the envelope and clearing space drops the body: neither may
        // cost the join.
        try await f.store.upsert(envelopes: [Seed.envelope(remoteId: 1, sentAt: 101, isSeen: true)])
        try await f.store.removeLocalCopies(accountId: 1, resetBodyState: true)
        #expect(try await f.store.message(id: 1)?.invitationUID == RecordedInvitation.uid)
    }

    @Test func aConversationFindsItsEventAndTheEventItsMessages() async throws {
        let f = try await fixture()
        try await Seed.base(f.store)
        try await f.store.upsert(envelopes: (1...3).map { Seed.envelope(remoteId: $0, sentAt: 100 - $0) })
        for id in [Int64(1), 2] {
            try await f.store.upsert(
                body: MessageBodyWrite(fetchedAt: 1, schedulingJSON: try RecordedInvitation.schedulingJSON()), for: id)
        }
        var events = f.store.observeCalendarObjects(invitedBy: [1, 3], loginId: f.loginId).makeAsyncIterator()
        #expect(try await events.next()?.isEmpty == true)
        // Two copies: the one in the calendar invitations land in.
        for calendar in [f.workId, f.personalId] {
            try await f.store.upsert(
                calendarObjects: [Self.object("event", uid: RecordedInvitation.uid)], calendarId: calendar)
        }
        var found = try await events.next()
        while found?.first?.calendarId != f.personalId { found = try await events.next() }
        #expect(found?.count == 1)

        var messages = f.store.observeInvitationMessages(uid: RecordedInvitation.uid, loginId: f.loginId)
            .makeAsyncIterator()
        let rows = try #require(try await messages.next())
        #expect(rows.map(\.id) == [2, 1])
        #expect(rows.allSatisfy { $0.schedulingJSON != nil })
        try await f.store.removeLocalCopies(accountId: 1, resetBodyState: true)
        #expect(try await messages.next()?.map(\.schedulingJSON) == [nil, nil])
    }

    @Test func whatWaitsForAnAnswerIsInTheUsersOwnCalendars() async throws {
        let f = try await fixture()
        let others = try await f.store.syncCalendars(
            [
                Self.calendar(Self.personal) { $0.isDefaultSchedule = true },
                Self.calendar(Self.work) { $0.isEnabled = false },
                Self.calendar("/cal/shared/") { $0.sharedBy = "/principals/users/sookie/" },
                Self.calendar("/cal/feed/") { $0.isWritable = false },
            ], loginId: f.loginId)
        func invited(
            _ name: String, _ answer: String?, end: Int64? = 200, status: String? = nil, ics: String = "x"
        ) -> CalendarObjectWrite {
            var object = Self.object(name, start: 100, end: end, ics: ics)
            object.ownPartstat = answer
            object.status = status
            return object
        }
        try await f.store.upsert(
            calendarObjects: [
                invited("open", "NEEDS-ACTION"), invited("over", "NEEDS-ACTION", end: 40),
                invited("series", "NEEDS-ACTION", end: nil), invited("accepted", "ACCEPTED"),
                invited("cancelled", "NEEDS-ACTION", status: "CANCELLED"), invited("own", nil),
                // One date was moved, and only that waits.
                invited("moved date", "ACCEPTED", ics: "RECURRENCE-ID:1"),
                invited("own with a moved date", nil, ics: "RECURRENCE-ID:1"),
            ], calendarId: f.personalId)
        for calendar in others where calendar.url != Self.personal {
            try await f.store.upsert(
                calendarObjects: [invited("in \(calendar.url)", "NEEDS-ACTION")],
                calendarId: try #require(calendar.id))
        }
        var waiting = f.store.observeUnansweredCalendarObjects(endingAfter: 50).makeAsyncIterator()
        #expect(
            try await waiting.next()?.map(\.summary) == ["open", "series", "moved date", "in \(Self.work)"])
    }

    // MARK: The server snapshot

    @Test func aCheckReplacesTheSnapshotAndItsRefusals() async throws {
        let f = try await fixture()
        // Nothing to note a refusal on before the first check.
        try await f.store.markFeatureRefused("proposals", loginId: f.loginId)
        #expect(try await f.store.serverSnapshot(loginId: f.loginId) == nil)

        let first = ServerSnapshotRecord(
            loginId: f.loginId, serverVersion: "35.0.4", apps: ["mail", "calendar"],
            capabilitiesJSON: #"{"dav":{}}"#, checkedAt: 1)
        try await f.store.save(serverSnapshot: first)
        var values = f.store.observeServerSnapshot(loginId: f.loginId).makeAsyncIterator()
        #expect(try await values.next() == first)

        try await f.store.markFeatureRefused("proposals", loginId: f.loginId)
        #expect(try await values.next()??.refusedFeatures == ["proposals"])
        try await f.store.markFeatureRefused("proposals", loginId: f.loginId)
        #expect(try await f.store.serverSnapshot(loginId: f.loginId)?.refusedFeatures == ["proposals"])

        let second = ServerSnapshotRecord(
            loginId: f.loginId, serverVersion: "36.0.0", apps: ["mail"], checkedAt: 2)
        try await f.store.save(serverSnapshot: second)
        var every = f.store.observeServerSnapshots().makeAsyncIterator()
        #expect(try await every.next() == [second])
    }

    // MARK: The queue's owners

    @Test func aQueueRowIsReadByItsOwnerOnly() async throws {
        let f = try await fixture()
        let accounts = try await f.store.upsert(accounts: [Seed.account(remoteId: 1)])
        let account = try #require(accounts.first).id
        try await f.store.enqueue(
            [
                PendingOperationRecord(
                    kind: "move", accountId: account, payloadJSON: "{}", createdAt: 1, baseSyncedAt: 1),
                PendingOperationRecord(
                    kind: "calendarPut", loginId: f.loginId, payloadJSON: "{}", createdAt: 1, baseSyncedAt: 1),
            ], applying: [])

        #expect(try await f.store.pendingOperations(accountId: account).map(\.kind) == ["move"])
        #expect(try await f.store.pendingOperations(loginId: f.loginId).map(\.kind) == ["calendarPut"])
    }

    // MARK: What a queued calendar write does

    private func apply(_ effects: [CalendarEffect], to store: MailStore) async throws {
        try await store.finish(
            ids: [], applying: [LocalEffect(messageIds: [], rows: effects.map(RowEffect.calendar))])
    }

    /// Discard has to bring back the events too, and a list pass in between still lists the
    /// calendar, because the server has not been told.
    @Test func aRemovedCalendarIsHiddenAndComesBackWhole() async throws {
        let f = try await fixture()
        let object = Self.object("a", start: 1000)
        let ids = try await f.store.upsert(calendarObjects: [object], calendarId: f.personalId)
        try await apply([.setCalendarRemoved(calendarId: f.personalId, true)], to: f.store)

        #expect(try await !f.store.calendars(loginId: f.loginId).contains { $0.id == f.personalId })
        #expect(try await f.store.calendarObjects(overlapping: 0..<5000).isEmpty)
        #expect(try await f.store.calendarObjects(uid: "a", loginId: f.loginId).isEmpty)
        let listed = try await f.store.syncCalendars(
            [CalendarRecord(loginId: f.loginId, url: Self.personal, displayName: "Listed", fetchedAt: 2)],
            loginId: f.loginId)
        #expect(listed.isEmpty)

        try await apply([.setCalendarRemoved(calendarId: f.personalId, false)], to: f.store)
        #expect(try await f.store.calendars(loginId: f.loginId).map(\.displayName) == ["Listed"])
        #expect(try await f.store.calendarObjects(overlapping: 0..<5000).map(\.id) == ids)
    }

    @Test func aMovedObjectKeepsItsRow() async throws {
        let f = try await fixture()
        let ids = try await f.store.upsert(calendarObjects: [Self.object("a", start: 1000)], calendarId: f.personalId)
        let before = try #require(try await f.store.calendarObjects(uid: "a", loginId: f.loginId).first)
        try await apply(
            [
                .moveObject(
                    fromCalendarId: f.personalId, fromHref: before.href, toCalendarId: f.workId, toHref: "/new.ics")
            ],
            to: f.store)

        let after = try #require(try await f.store.calendarObject(calendarId: f.workId, href: "/new.ics"))
        #expect(after.id == ids.first)
        #expect(after.version == before.version)
        #expect(try await f.store.calendarObject(calendarId: f.personalId, href: before.href) == nil)
    }

    /// The server's answer to one edit must not draw over the next one.
    @Test func anAnswerDoesNotOverwriteALaterEdit() async throws {
        let f = try await fixture()
        var edited = Self.object("a", start: 1000)
        edited.ics = "second edit"
        try await f.store.upsert(calendarObjects: [edited], calendarId: f.personalId)
        var answer = edited
        answer.ics = "server"
        answer.etag = "new"
        try await apply([.settleObject(answer, calendarId: f.personalId, sent: "first edit")], to: f.store)
        #expect(try await f.store.calendarObject(calendarId: f.personalId, href: edited.href)?.ics == "second edit")
        try await apply([.settleObject(answer, calendarId: f.personalId, sent: "second edit")], to: f.store)
        #expect(try await f.store.calendarObject(calendarId: f.personalId, href: edited.href)?.etag == "new")
    }

    /// A calendar that vanished takes its objects along; the queue's transaction still commits.
    @Test func anEffectOnAMissingCalendarDoesNothing() async throws {
        let f = try await fixture()
        try await apply(
            [.upsertObject(Self.object("a", start: 1), calendarId: 999), .deleteCalendar(calendarId: 999)],
            to: f.store)
        #expect(try await f.store.calendarObjects(uid: "a", loginId: f.loginId).isEmpty)
    }
}
