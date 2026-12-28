// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import GRDB
import Testing

@testable import NCMailStore

/// What the plan asks of a big calendar: 10,000 objects, 500 of them series without an end
/// (ADR-0142). Reported like ``PerformanceTests``; the ceilings only catch an index that has
/// fallen out of use.
@Suite("Calendar performance", .serialized)
struct CalendarPerformanceTests {
    static let objectCount = 10_000
    static let endlessCount = 500
    private static let day: Int64 = 86_400
    /// 1 January 2027. The objects are spread over the ten years around it.
    private static let now: Int64 = 1_798_761_600

    /// About the size of an event with two attendees as the server stores it, 1.1 kB.
    private static func object(_ index: Int) -> CalendarObjectWrite {
        let isEndless = index % (objectCount / endlessCount) == 0
        let start = now + (Int64(index % 3650) - 1825) * day + Int64(index % 9) * 3600
        let uid = "generated-\(index)-3f0c9a52-7f0e-4c7b-9d1e-5b1f6f7a1c2d"
        let title = "Meeting \(index) about \(PerformanceTests.topics[index % PerformanceTests.topics.count])"
        let text = String(repeating: "Agenda item with a few words to read. ", count: 8)
        let people = [index % 200, (index + 7) % 200].map { "person\($0)@example.invalid" }
        let ics = """
            BEGIN:VCALENDAR\r
            VERSION:2.0\r
            PRODID:-//Generated//EN\r
            BEGIN:VEVENT\r
            UID:\(uid)\r
            DTSTAMP:20270101T000000Z\r
            CREATED:20270101T000000Z\r
            LAST-MODIFIED:20270101T000000Z\r
            SEQUENCE:2\r
            DTSTART;TZID=Europe/Berlin:20270101T100000\r
            DTEND;TZID=Europe/Berlin:20270101T110000\r
            \(isEndless ? "RRULE:FREQ=WEEKLY;BYDAY=MO\r\n" : "")SUMMARY:\(title)\r
            LOCATION:Room \(index % 40)\r
            DESCRIPTION:\(text)\r
            ORGANIZER;CN=Person:mailto:\(people[0])\r
            ATTENDEE;CN=Person;PARTSTAT=ACCEPTED;ROLE=REQ-PARTICIPANT:mailto:\(people[0])\r
            ATTENDEE;CN=Other;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:\(people[1])\r
            BEGIN:VALARM\r
            ACTION:DISPLAY\r
            TRIGGER;RELATED=START:-PT15M\r
            END:VALARM\r
            END:VEVENT\r
            END:VCALENDAR\r

            """
        return CalendarObjectWrite(
            href: "/remote.php/dav/calendars/ada/personal/\(uid).ics", etag: "\"\(index)\"", uid: uid,
            component: "VEVENT", ics: ics, summary: title, status: "CONFIRMED", firstStart: start,
            lastEnd: isEndless ? nil : start + 3600,
            ownPartstat: index % 100 == 0 ? "NEEDS-ACTION" : "ACCEPTED", location: "Room \(index % 40)",
            description: text,
            attendees: people.map { CalendarAttendeeWrite(email: $0, name: "Person", partstat: "ACCEPTED") })
    }

    @Test func rangeQueriesOnABigCalendar() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ws47-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try MailStore(url: directory.appending(path: "mirror.sqlite"))
        let loginId = try #require(try await store.ensureLogin(Seed.identity).id)
        let calendars = try await store.syncCalendars(
            [CalendarRecord(loginId: loginId, url: "/personal/", fetchedAt: 1)], loginId: loginId)
        let calendarId = try #require(calendars.first?.id)
        try await store.vacuum()
        let emptySize = store.fileSizeOnDisk()

        let objects = (0..<Self.objectCount).map(Self.object)
        let raw = objects.reduce(0) { $0 + $1.ics.utf8.count }
        let clock = ContinuousClock()
        // Batches of 100, as `calendar-multiget` delivers them.
        let seeding = try await clock.measure {
            for start in stride(from: 0, to: objects.count, by: 100) {
                try await store.upsert(
                    calendarObjects: Array(objects[start..<start + 100]), calendarId: calendarId)
            }
        }
        try await store.vacuum()
        reportMeasurement(
            "\(Self.objectCount) calendar objects (\(raw / 1024) kB of iCalendar) written in \(seeding), "
                + "\((store.fileSizeOnDisk() - emptySize) / 1024) kB on disk with attendees and search")

        let now = Self.now
        let ranges: [(String, Range<Int64>)] = [
            ("a day", now..<now + Self.day),
            ("a month", now..<now + 31 * Self.day),
            ("a year", now..<now + 365 * Self.day),
            ("a month four years back", now - 1460 * Self.day..<now - 1429 * Self.day),
            ("a month in 2047", now + 7300 * Self.day..<now + 7331 * Self.day),
        ]
        for (name, range) in ranges {
            let count = try await store.calendarObjects(overlapping: range).count
            let elapsed = try await PerformanceTests.best(of: 5) {
                _ = try await store.calendarObjects(overlapping: range)
            }
            reportMeasurement(
                "\(name): \(count) candidates in \(elapsed.formatted(.number.precision(.fractionLength(2)))) ms")
            #expect(count >= 100 && count < Self.objectCount / 2)
            #expect(elapsed < 100)
        }
        let waiting = try await PerformanceTests.best(of: 5) {
            var values = store.observeUnansweredCalendarObjects(endingAfter: now).makeAsyncIterator()
            _ = try await values.next()
        }
        reportMeasurement("unanswered: \(waiting.formatted(.number.precision(.fractionLength(2)))) ms")
        #expect(waiting < 100)
        let linked = try await PerformanceTests.best(of: 5) {
            var values = store.observeCalendarObjects(aboutMessages: [1], link: "%3Cnowhere%3E", loginId: loginId)
                .makeAsyncIterator()
            _ = try await values.next()
        }
        reportMeasurement("made from a message: \(linked.formatted(.number.precision(.fractionLength(2)))) ms")
        #expect(linked < 500)
        let several = [now..<now + 3_600, now + 180 * Self.day..<now + 180 * Self.day + 3_600]
        let apart = try await PerformanceTests.best(of: 5) {
            var values = store.observeCalendarObjects(overlappingAnyOf: several).makeAsyncIterator()
            _ = try await values.next()
        }
        reportMeasurement("two hours half a year apart: \(apart.formatted(.number.precision(.fractionLength(2)))) ms")
        #expect(apart < 100)
        for (name, text) in [("a common word", "meeting"), ("one title", "\"meeting 4711\"")] {
            let elapsed = try await PerformanceTests.best(of: 5) { _ = try await store.searchCalendarObjects(text) }
            reportMeasurement("search, \(name): \(elapsed.formatted(.number.precision(.fractionLength(2)))) ms")
            #expect(elapsed < 500)
        }
        for (name, text) in [("any of three words", "nothing nowhere 4711"), ("accents", "méeting")] {
            let terms = try #require(CalendarSearchTerms(text))
            let elapsed = try await PerformanceTests.best(of: 5) {
                _ = try await store.read { try MailStore.fetchObjects($0, matching: terms, limit: 500) }
            }
            reportMeasurement(
                "calendar search, \(name): \(elapsed.formatted(.number.precision(.fractionLength(2)))) ms")
            #expect(elapsed < 1_000)
        }
    }

    /// The timings above would not notice a scan of 10,000 rows on a fast Mac. The plan does.
    @Test func theRangeQuerySeeksTheRangeIndexTwice() async throws {
        let store = try MailStore.inMemory()
        let plan = try await store.read { db in
            try Row.fetchAll(
                db, sql: "EXPLAIN QUERY PLAN " + MailStore.rangeSQL,
                arguments: ["from": 0, "to": 1, "loginId": nil]
            ).map { $0["detail"] as String }
        }
        #expect(plan.filter { $0.contains("SEARCH calendarObject USING INDEX idxCalendarObjectRange") }.count == 2)
        #expect(!plan.contains { $0.hasPrefix("SCAN calendarObject") })
        let tasks = try await store.read { db in
            try Row.fetchAll(
                db, sql: "EXPLAIN QUERY PLAN " + MailStore.unscheduledSQL, arguments: ["loginId": nil]
            ).map { $0["detail"] as String }
        }
        #expect(tasks.contains { $0.contains("SEARCH calendarObject USING INDEX idxCalendarObjectRange") })
    }
}
