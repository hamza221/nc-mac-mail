// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Testing

@testable import NextcloudMail

/// Date grouping, as a pure function, by the web client's `groupEnvelopesByDate` rules.
///
/// Every date is built from components against a fixed UTC calendar and a fixed `now`, so
/// the suite has no dependency on when it runs or where the machine is.
@Suite("Message list date grouping")
struct MessageListSectionTests {
    /// Weeks start on Sunday unless a test says otherwise; set explicitly so the locale's
    /// default cannot move a week boundary under the suite.
    private static func calendar(firstWeekday: Int = 1) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private static func date(
        _ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, hour: Int = 12, minute: Int = 0
    ) throws -> Date {
        try #require(
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private static func group(_ date: Date, now: Date, _ calendar: Calendar) -> MessageDateGroup {
        MessageDateGroup.of(date, now: now, calendar: calendar)
    }

    @Test("Last hour, Today, Yesterday, This week, Last week, Last month, months of this year, then years")
    func everyBucket() throws {
        let calendar = try Self.calendar()
        // Thursday 24 September 2026, 12:00 UTC; the week began on Sunday the 20th.
        let now = try Self.date(calendar, 2026, 9, 24)
        #expect(Self.group(try Self.date(calendar, 2026, 9, 24, hour: 11, minute: 30), now: now, calendar) == .lastHour)
        #expect(Self.group(try Self.date(calendar, 2026, 9, 24, hour: 1), now: now, calendar) == .today)
        #expect(Self.group(try Self.date(calendar, 2026, 9, 23, hour: 1), now: now, calendar) == .yesterday)
        #expect(Self.group(try Self.date(calendar, 2026, 9, 20, hour: 0), now: now, calendar) == .thisWeek)
        #expect(Self.group(try Self.date(calendar, 2026, 9, 18), now: now, calendar) == .lastWeek)
        #expect(Self.group(try Self.date(calendar, 2026, 9, 13, hour: 0), now: now, calendar) == .lastWeek)
        #expect(Self.group(try Self.date(calendar, 2026, 9, 12, hour: 23), now: now, calendar) == .lastMonth)
        #expect(Self.group(try Self.date(calendar, 2026, 8, 30), now: now, calendar) == .lastMonth)
        #expect(Self.group(try Self.date(calendar, 2026, 8, 1), now: now, calendar) == .month(8))
        #expect(Self.group(try Self.date(calendar, 2026, 1, 1), now: now, calendar) == .month(1))
        #expect(Self.group(try Self.date(calendar, 2025, 12, 31), now: now, calendar) == .year(2025))
        #expect(Self.group(try Self.date(calendar, 2019, 5, 5), now: now, calendar) == .year(2019))
    }

    @Test("across New Year, last year's mail is in its year even when it is days old")
    func theYearBoundaryIsTheWebRule() throws {
        let calendar = try Self.calendar()
        // 2 January 2026, midday.
        let now = try Self.date(calendar, 2026, 1, 2)
        // 31 December: the week began on Sunday 28 December, and the week wins over the year.
        #expect(Self.group(try Self.date(calendar, 2025, 12, 31), now: now, calendar) == .thisWeek)
        // 21 December: the previous calendar week, also last year.
        #expect(Self.group(try Self.date(calendar, 2025, 12, 21), now: now, calendar) == .lastWeek)
        // 20 December: within the last month — "Last month" is a span, not a calendar month.
        #expect(Self.group(try Self.date(calendar, 2025, 12, 20), now: now, calendar) == .lastMonth)
        // 1 December: past a month back and last year, so its year, never "December".
        #expect(Self.group(try Self.date(calendar, 2025, 12, 1), now: now, calendar) == .year(2025))
        // Just after midnight on New Year's Day is plain "Yesterday".
        #expect(Self.group(try Self.date(calendar, 2026, 1, 1, hour: 0, minute: 30), now: now, calendar) == .yesterday)
    }

    @Test("one month back clamps at the end of a short month")
    func lastMonthClampsRatherThanOverflows() throws {
        let calendar = try Self.calendar()
        // 31 March: a month back is 28 February, not JavaScript's 3 March.
        let now = try Self.date(calendar, 2026, 3, 31)
        #expect(Self.group(try Self.date(calendar, 2026, 3, 1), now: now, calendar) == .lastMonth)
        #expect(Self.group(try Self.date(calendar, 2026, 2, 28, hour: 13), now: now, calendar) == .lastMonth)
        #expect(Self.group(try Self.date(calendar, 2026, 2, 27), now: now, calendar) == .month(2))
    }

    @Test("This week runs to the week's start; Last week is the previous calendar week, not seven days")
    func calendarWeeks() throws {
        let calendar = try Self.calendar(firstWeekday: 2)
        // Friday 20 November 2026, midday; the week began on Monday the 16th.
        let now = try Self.date(calendar, 2026, 11, 20)
        // The web's own case: Wednesday the 18th is This week, the previous Friday Last week.
        #expect(Self.group(try Self.date(calendar, 2026, 11, 18, hour: 9), now: now, calendar) == .thisWeek)
        #expect(Self.group(try Self.date(calendar, 2026, 11, 13, hour: 9), now: now, calendar) == .lastWeek)
        // Saturday the 14th is within seven days but in the previous week.
        #expect(Self.group(try Self.date(calendar, 2026, 11, 14), now: now, calendar) == .lastWeek)
        // Monday the 9th is eleven days back; a rolling week would have called it Last month.
        #expect(Self.group(try Self.date(calendar, 2026, 11, 9, hour: 0), now: now, calendar) == .lastWeek)
        #expect(Self.group(try Self.date(calendar, 2026, 11, 8, hour: 23), now: now, calendar) == .lastMonth)
    }

    @Test("on the week's first day there is no This week section")
    func firstDayOfTheWeek() async throws {
        let calendar = try Self.calendar(firstWeekday: 2)
        // Monday 16 November 2026: yesterday was Sunday, the last day of the previous week.
        let now = try Self.date(calendar, 2026, 11, 16)
        #expect(Self.group(try Self.date(calendar, 2026, 11, 15), now: now, calendar) == .yesterday)
        #expect(Self.group(try Self.date(calendar, 2026, 11, 14), now: now, calendar) == .lastWeek)
        #expect(Self.group(try Self.date(calendar, 2026, 11, 9, hour: 0), now: now, calendar) == .lastWeek)
        #expect(Self.group(try Self.date(calendar, 2026, 11, 8, hour: 23), now: now, calendar) == .lastMonth)

        let mirror = try await MessageListMirror.seed()
        try await mirror.addMessages(
            sentAt: try [15, 14, 10, 1].map { day in
                Int64(try Self.date(calendar, 2026, 11, day).timeIntervalSince1970)
            }
        )
        let rows = try await mirror.store.messages(mailboxId: mirror.mailboxId, view: .flat, range: 0..<10)
        let sections = MessageListSection.dateGrouped(rows, now: now, calendar: calendar)
        #expect(sections.map(\.dateGroup) == [.yesterday, .lastWeek, .lastMonth])
    }

    @Test("the first weekday moves the week boundary")
    func firstWeekdayMovesTheBoundary() throws {
        let sundayFirst = try Self.calendar(firstWeekday: 1)
        let mondayFirst = try Self.calendar(firstWeekday: 2)
        // Friday 20 November 2026, midday.
        let now = try Self.date(sundayFirst, 2026, 11, 20)
        let sunday = try Self.date(sundayFirst, 2026, 11, 15)
        let sundayBefore = try Self.date(sundayFirst, 2026, 11, 8)
        #expect(Self.group(sunday, now: now, sundayFirst) == .thisWeek)
        #expect(Self.group(sunday, now: now, mondayFirst) == .lastWeek)
        #expect(Self.group(sundayBefore, now: now, sundayFirst) == .lastWeek)
        #expect(Self.group(sundayBefore, now: now, mondayFirst) == .lastMonth)
    }

    @Test("a message dated ahead of this machine's clock reads as the newest bucket")
    func clockSkewDoesNotInventASection() throws {
        let calendar = try Self.calendar()
        let now = try Self.date(calendar, 2026, 9, 24)
        #expect(Self.group(now.addingTimeInterval(90), now: now, calendar) == .lastHour)
        #expect(Self.group(now.addingTimeInterval(86_400 * 3), now: now, calendar) == .lastHour)
    }

    @Test("sections run newest first, drop empty groups, and reverse for oldest first")
    func sectionOrder() async throws {
        let calendar = try Self.calendar()
        let now = try Self.date(calendar, 2026, 9, 24)
        let mirror = try await MessageListMirror.seed()
        try await mirror.addMessages(
            sentAt: [
                Int64(try Self.date(calendar, 2026, 9, 21).timeIntervalSince1970),
                Int64(try Self.date(calendar, 2026, 9, 15).timeIntervalSince1970),
                Int64(try Self.date(calendar, 2026, 9, 1).timeIntervalSince1970),
                Int64(try Self.date(calendar, 2026, 9, 24, hour: 8).timeIntervalSince1970),
                Int64(try Self.date(calendar, 2026, 2, 3).timeIntervalSince1970),
                Int64(try Self.date(calendar, 2026, 6, 3).timeIntervalSince1970),
                Int64(try Self.date(calendar, 2024, 1, 1).timeIntervalSince1970),
                Int64(try Self.date(calendar, 2023, 1, 1).timeIntervalSince1970),
            ]
        )
        let rows = try await mirror.store.messages(mailboxId: mirror.mailboxId, view: .flat, range: 0..<10)

        let newest = MessageListSection.dateGrouped(rows, order: .newest, now: now, calendar: calendar)
        #expect(
            newest.map(\.dateGroup) == [
                .today, .thisWeek, .lastWeek, .lastMonth, .month(6), .month(2), .year(2024), .year(2023),
            ])
        #expect(
            newest.map(\.title) == [
                "Today", "This week", "Last week", "Last month", "June", "February", "2024", "2023",
            ])
        #expect(newest.allSatisfy { $0.rows.count == 1 })

        let oldest = MessageListSection.dateGrouped(rows, order: .oldest, now: now, calendar: calendar)
        #expect(
            oldest.map(\.dateGroup) == [
                .year(2023), .year(2024), .month(2), .month(6), .lastMonth, .lastWeek, .thisWeek, .today,
            ])
        #expect(Set(oldest.map(\.id)).count == oldest.count)
    }
}
