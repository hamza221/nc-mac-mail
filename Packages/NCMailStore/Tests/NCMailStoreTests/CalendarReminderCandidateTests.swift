// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing

@testable import NCMailStore

@Suite("Calendar reminder candidates")
struct CalendarReminderCandidateTests {
    private static let alarm = "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nBEGIN:VALARM\r\nEND:VALARM\r\nEND:VEVENT"

    private func write(
        _ name: String, start: Int64 = 1_000, end: Int64? = 2_000, ics: String = alarm
    )
        -> CalendarObjectWrite
    {
        CalendarObjectWrite(
            href: "\(name).ics", uid: name, component: "VEVENT", ics: ics, summary: name, firstStart: start,
            lastEnd: end)
    }

    private func titles(_ store: MailStore, _ range: Range<Int64> = 0..<10_000) async throws -> [String] {
        for try await rows in store.observeCalendarReminderCandidates(overlapping: range) {
            return rows.compactMap(\.object.summary)
        }
        return []
    }

    @Test func onlyCalendarsTheServerRingsFor() async throws {
        let store = try MailStore.inMemory()
        let loginId = try #require(try await store.ensureLogin(Seed.identity).id)
        let changes: [(String, (inout CalendarRecord) -> Void)] = [
            ("own", { _ in }), ("hidden", { $0.isEnabled = false }), ("muted", { $0.isMuted = true }),
            ("feed", { $0.sourceURL = "https://example.invalid/a.ics" }),
            ("delegated", { $0.delegatorURL = "/principals/users/michel/" }),
            (
                "read",
                {
                    $0.sharedBy = "/principals/users/sookie/"; $0.isWritable = false
                }
            ),
            ("edit", { $0.sharedBy = "/principals/users/sookie/" }),
        ]
        for (position, (name, change)) in changes.enumerated() {
            var row = CalendarRecord(loginId: loginId, url: "/cal/\(name)/", position: position, fetchedAt: 0)
            change(&row)
            let id = try #require(try await store.upsert(calendar: row).id)
            try await store.upsert(calendarObjects: [write(name)], calendarId: id)
        }
        #expect(try await titles(store) == ["own", "hidden", "edit"])
    }

    @Test func onlyObjectsWithAnAlarmInTheRange() async throws {
        let store = try MailStore.inMemory()
        let loginId = try #require(try await store.ensureLogin(Seed.identity).id)
        let id = try #require(
            try await store.upsert(calendar: CalendarRecord(loginId: loginId, url: "/cal/a/", fetchedAt: 0)).id)
        try await store.upsert(
            calendarObjects: [
                write("in"), write("silent", ics: "BEGIN:VCALENDAR"), write("endless", start: 10, end: nil),
                write("over", start: 1, end: 5), write("later", start: 9_000, end: 9_100),
            ], calendarId: id)
        #expect(try await titles(store, 100..<5_000) == ["endless", "in"])
    }

    @Test func mutingACalendarIsAChange() async throws {
        let store = try MailStore.inMemory()
        let loginId = try #require(try await store.ensureLogin(Seed.identity).id)
        var row = try await store.upsert(calendar: CalendarRecord(loginId: loginId, url: "/cal/a/", fetchedAt: 0))
        try await store.upsert(calendarObjects: [write("in")], calendarId: try #require(row.id))
        var seen: [Int] = []
        for try await rows in store.observeCalendarReminderCandidates(overlapping: 0..<10_000) {
            seen.append(rows.count)
            if rows.isEmpty { break }
            row.isMuted = true
            try await store.upsert(calendar: row)
        }
        #expect(seen == [1, 0])
    }
}
