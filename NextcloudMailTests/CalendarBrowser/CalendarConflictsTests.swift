// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The choice for a write that was parked. The row is one the queue made, stopped here the way the
/// drainer stops it on a 412; that it does is the queue's own test.
@Suite("Settling calendar conflicts")
@MainActor
struct CalendarConflictsTests {
    private static let hour = [
        "DTSTART;TZID=Europe/Berlin:20270114T100000", "DTEND;TZID=Europe/Berlin:20270114T110000",
    ]

    static func object(_ parts: [String]...) -> String {
        (["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//tests//EN"]
            + parts.flatMap { ["BEGIN:VEVENT", "UID:a", "DTSTAMP:20270101T000000Z"] + $0 + ["END:VEVENT"] }
            + ["END:VCALENDAR", ""]).joined(separator: "\r\n")
    }

    /// Parks the only waiting row, with what the server has.
    static func park(
        _ store: MailStore, login: Int64, reason: CalendarConflict.Reason, server: String?
    ) async throws {
        let row = try #require(try await store.pendingOperations(loginId: login).first)
        let id = try #require(row.id)
        var json = try #require(
            try JSONSerialization.jsonObject(with: Data(row.payloadJSON.utf8)) as? [String: Any])
        var dav = try #require(json["dav"] as? [String: Any])
        var stop: [String: Any] = ["reason": reason.rawValue]
        if let server {
            stop["serverBody"] = server
            stop["serverETag"] = "\"server\""
        }
        dav["conflict"] = stop
        json["dav"] = dav
        let text = String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
        try await store.finish(
            ids: [],
            applying: [
                LocalEffect(
                    messageIds: [],
                    rows: [
                        .calendar(.rewriteOperation(id: id, kind: row.kind, payloadJSON: text, unpark: false))
                    ])
            ])
        try await store.reschedule(
            ids: [id], attempts: 5, nextAttemptAt: nil, lastError: reason == .refused ? "refused" : "conflict")
    }

    private func conflicted(
        _ reason: CalendarConflict.Reason = .time, server: String?
    ) async throws -> (CalendarEditingFixture, CalendarConflicts.Item) {
        let fixture = try await CalendarEditingFixture()
        try await fixture.mirror.add("a", Self.hour + ["SUMMARY:Tasting"], to: fixture.calendar)
        try await fixture.drag(
            "Tasting", to: try fixture.grid.range("2027-01-14 12:00", "2027-01-14 13:00"), in: fixture.changes())
        let conflicts = fixture.shell.conflicts
        #expect(conflicts.items.isEmpty)
        try await Self.park(fixture.mirror.store, login: fixture.login, reason: reason, server: server)
        #expect(await waitUntil { conflicts.items.count == 1 })
        return (fixture, try #require(conflicts.items.first))
    }

    private static let theirs = object([
        "DTSTART:20270115T080000Z", "DTEND:20270115T090000Z", "SUMMARY:Tasting", "LOCATION:Kitchen", "SEQUENCE:1",
    ])

    @Test("both times are shown, and keeping mine sends mine with their details")
    func mine() async throws {
        let (fixture, item) = try await conflicted(server: Self.theirs)
        let (entry, _) = try await fixture.event("Tasting")
        #expect(item.objectId == entry.event.objectId)
        #expect(fixture.shell.conflicts.item(objectId: entry.event.objectId) == item)
        let versions = CalendarConflictVersions(item.conflict, zone: fixture.shell.clock.timeZone)
        #expect(versions.title == "Tasting")
        #expect(versions.mine == .init(range: try fixture.grid.range("2027-01-14 12:00", "2027-01-14 13:00")))
        #expect(versions.theirs == .init(range: try fixture.grid.range("2027-01-15 09:00", "2027-01-15 10:00")))

        try await fixture.shell.conflicts.resolve(item, keeping: .mine)
        let conflicts = fixture.shell.conflicts
        #expect(await waitUntil { conflicts.items.isEmpty })
        #expect(try await fixture.starts("Tasting") == ["2027-01-14 12:00"])
        let row = try #require(try await fixture.queued().first)
        #expect(row.body?.lines("DTSTART", "LOCATION").contains("LOCATION:Kitchen") == true)
        #expect(try await fixture.rows().first?.lastError == nil)
        // Twice is not an error: another window may have been faster.
        try await conflicts.resolve(item, keeping: .theirs)
    }

    @Test("using the server's takes its time and leaves nothing to send")
    func theirs() async throws {
        let (fixture, item) = try await conflicted(server: Self.theirs)
        try await fixture.shell.conflicts.resolve(item, keeping: .theirs)
        let conflicts = fixture.shell.conflicts
        #expect(await waitUntil { conflicts.items.isEmpty })
        #expect(try await fixture.starts("Tasting") == ["2027-01-15 09:00"])
    }

    @Test("deleted there: create it again, or let it go")
    func deleted() async throws {
        for choice in [CalendarConflict.Choice.mine, .theirs] {
            let (fixture, item) = try await conflicted(.deleted, server: nil)
            let versions = CalendarConflictVersions(item.conflict, zone: fixture.shell.clock.timeZone)
            #expect(versions.mine?.range != nil && versions.theirs == nil)
            #expect(CalendarConflictText(item.conflict).mine == "Create Again")
            try await fixture.shell.conflicts.resolve(item, keeping: choice)
            let conflicts = fixture.shell.conflicts
            #expect(await waitUntil { conflicts.items.isEmpty })
            #expect(try await fixture.starts("Tasting").count == (choice == .mine ? 1 : 0))
        }
    }

    @Test("one date of a series is compared with that date")
    func oneDate() async throws {
        let parked = try await conflicted(server: Self.theirs).1.conflict
        let series = Self.hour + ["SUMMARY:Stand-up", "RRULE:FREQ=WEEKLY"]
        func moved(_ id: String, to hour: String) -> [String] {
            ["RECURRENCE-ID\(id)", "DTSTART:20270121T\(hour)0000Z", "DTEND:20270121T\(hour)3000Z", "SUMMARY:Stand-up"]
        }
        let grid = try GridFixture()
        func versions(_ mine: String, _ theirs: String) throws -> CalendarConflictVersions {
            var conflict = parked
            conflict.mine = try ICalendar.parse(mine)
            conflict.theirs = try ICalendar.parse(theirs)
            return CalendarConflictVersions(conflict, zone: grid.calendar.timeZone)
        }
        // The same date, written by two clients.
        let both = try versions(
            Self.object(series, moved(";TZID=Europe/Berlin:20270121T100000", to: "11")),
            Self.object(series, moved(":20270121T090000Z", to: "13")))
        #expect(both.mine?.range == (try grid.range("2027-01-21 12:00", "2027-01-21 12:30")))
        #expect(both.theirs?.range == (try grid.range("2027-01-21 14:00", "2027-01-21 14:30")))
        #expect(both.mine?.note == nil)

        let gone = try versions(
            Self.object(series, moved(":20270121T090000Z", to: "11")),
            Self.object(series + ["EXDATE;TZID=Europe/Berlin:20270121T100000"]))
        // The series differs as well, by the date that was taken out of it.
        #expect(gone.mine?.range == gone.theirs?.range)
        #expect(gone.theirs?.note?.contains("other dates") == true)
        #expect(gone.mine?.note?.contains("1 more") == true)
    }
}
