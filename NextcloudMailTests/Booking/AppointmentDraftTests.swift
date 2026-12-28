// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import Testing

@testable import NextcloudMail

/// Between the fields and what the server stores, starting from what it really answered.
@Suite("Appointment draft")
@MainActor
struct AppointmentDraftTests {
    private let berlin: TimeZone
    private let today: Date
    private let text: BookingText

    init() throws {
        let grid = try GridFixture()
        berlin = grid.calendar.timeZone
        today = try grid.date("2027-01-14 10:40")
        text = BookingText(calendar: grid.calendar, locale: Locale(identifier: "en_GB"))
    }

    private func recorded() throws -> AppointmentSettings { try BookingFixture.recordedConfig().settings }

    private func calendar(_ uri: String) throws -> BookingCalendar {
        let info = CalendarRecord(id: 1, loginId: 1, url: "/calendars/me/\(uri)/", displayName: uri, fetchedAt: 0)
        return try #require(BookingCalendar(info))
    }

    /// Monday 16:13:20 to 00:13:20. Neither its seconds nor the midnight in it are anything a field
    /// can say.
    @Test("what nobody touched goes back as it came")
    func untouched() throws {
        let settings = try recorded()
        let draft = AppointmentDraft(settings, zone: berlin)
        #expect(draft.settings(today: today) == settings)
        #expect(draft.minutes == "30" && draft.dailyMaximum == "4")
        #expect(draft.hours.stretches(.monday).map(\.start) == [16 * 60 + 13])
        #expect(draft.hours.stretches(.tuesday).isEmpty)
        #expect(draft.problem(text) == nil)
    }

    @Test("recorded hours that go past midnight are no mistake, whatever else is changed")
    func pastMidnight() throws {
        let settings = try recorded()
        var draft = AppointmentDraft(settings, zone: berlin)
        let night = try #require(draft.hours.stretches(.monday).first)
        #expect(night.end == 24 * 60 + 13 && night.endOfClock == 13 && !draft.hours.isWrong(night))
        draft.name = "Another name"
        draft.hours.add(to: .friday)
        // The picker says again what it shows, and an end is changed and put back.
        for minute in [13, 30, 13] { draft.hours.change(night.id, on: .monday) { $0.setEnd(minute) } }
        #expect(draft.problem(text) == nil)
        let sent = try #require(draft.settings(today: today)?.availability)
        #expect(sent.slots[.monday] == settings.availability?.slots[.monday])

        // Another zone writes new moments, in their order, that say the same.
        draft.hours.zoneId = "America/New_York"
        #expect(draft.problem(text) == nil)
        let moved = try #require(draft.settings(today: today)?.availability?.slots[.monday]?.first)
        #expect(try clock(moved.start, "America/New_York") == "16:13:00")
        #expect(try clock(moved.end, "America/New_York") == "00:13:00")
        #expect(moved.end - moved.start == 8 * 3_600)
    }

    @Test("hours until midnight go back as they came; a midnight the user picks is before the start")
    func untilMidnight() throws {
        let grid = try GridFixture()
        let slot = AppointmentAvailability.Slot(
            start: Int(try grid.date("2027-01-11 16:00").timeIntervalSince1970),
            end: Int(try grid.date("2027-01-12 00:00").timeIntervalSince1970))
        var hours = WeeklyHours(AppointmentAvailability(timezoneId: "Europe/Berlin", slots: [.monday: [slot]]))
        #expect(hours.stretches(.monday).map(\.end) == [1_440] && hours.wrongDay == nil)
        #expect(hours.availability(today: today).slots[.monday] == [slot])

        hours.add(to: .tuesday)
        let own = try #require(hours.stretches(.tuesday).first?.id)
        hours.change(own, on: .tuesday) { $0.setEnd(0) }
        #expect(hours.wrongDay == .tuesday)
        hours.change(own, on: .tuesday) { $0.setEnd(1_439) }
        #expect(hours.wrongDay == nil)
    }

    @Test("every field arrives in its own place and in no other")
    func fields() throws {
        let settings = try recorded()
        func changed(_ edit: (inout AppointmentDraft) -> Void) throws -> [String] {
            var draft = AppointmentDraft(settings, zone: berlin)
            edit(&draft)
            let new = try #require(draft.settings(today: today))
            let (before, after) = (try json(settings), try json(new))
            return Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
        }
        #expect(try changed { $0.name = "Tasting" } == ["name"])
        #expect(try changed { $0.location = "" } == ["location"])
        #expect(try changed { $0.makesConversation = true } == ["createTalkRoom"])
        #expect(try changed { $0.notes = "Bring shoes" } == ["description"])
        #expect(try changed { $0.minutes = "45" } == ["length"])
        #expect(try changed { $0.increment = 600 } == ["increment"])
        #expect(try changed { $0.calendarURI = "other" } == ["targetCalendarUri"])
        #expect(try changed { $0.busyURIs = [] } == ["calendarFreeBusyUris"])
        #expect(try changed { $0.visibility = .public } == ["visibility"])
        #expect(try changed { $0.hours.add(to: .friday) } == ["availability"])
        #expect(try changed { $0.before = 0 } == ["preparationDuration"])
        #expect(try changed { $0.after = 600 } == ["followupDuration"])
        #expect(try changed { $0.notice = 3_600 } == ["timeBeforeNextSlot"])
        #expect(try changed { $0.dailyMaximum = "" } == ["dailyMax"])
        #expect(try changed { $0.future = nil } == ["futureLimit"])
        #expect(try changed { $0.firstDay = 1_800_000_000 } == ["start"])
        #expect(try changed { $0.lastDay = 1_800_000_000 } == ["end"])
    }

    private func json(_ settings: AppointmentSettings) throws -> [String: AnyJSON] {
        try #require(
            try JSONDecoder().decode(AnyJSON.self, from: JSONEncoder().encode(settings)).objectValue)
    }

    @Test("a new one has the web client's defaults")
    func defaults() throws {
        var draft = AppointmentDraft(calendar: try calendar("personal"), zone: berlin)
        draft.name = "Tasting"
        let settings = try #require(draft.settings(today: today))
        #expect(settings.length == 300 && settings.increment == 900)
        #expect(settings.preparationDuration == 0 && settings.followupDuration == 0 && settings.timeBeforeNextSlot == 0)
        #expect(settings.dailyMax == nil && settings.futureLimit == 5_184_000)
        #expect(settings.start == nil && settings.end == nil)
        #expect(settings.visibility == .private && settings.calendarFreeBusyUris.isEmpty && !settings.createTalkRoom)
        let week = try #require(settings.availability)
        #expect(week.timezoneId == "Europe/Berlin")
        #expect(
            week.slots.mapValues(\.count) == [
                .monday: 1, .tuesday: 1, .wednesday: 1, .thursday: 1, .friday: 1, .saturday: 0, .sunday: 0,
            ])
        let grid = try GridFixture()
        #expect(week.slots[.monday]?.first?.start == Int(try grid.date("2027-01-14 09:00").timeIntervalSince1970))
        #expect(week.slots[.monday]?.first?.end == Int(try grid.date("2027-01-14 17:00").timeIntervalSince1970))
    }

    @Test("the booking calendar blocks times by itself")
    func target() throws {
        var draft = AppointmentDraft(try recorded(), zone: berlin)
        draft.busyURIs = ["personal", "work"]
        draft.book(into: try calendar("work"))
        #expect(draft.calendarURI == "work" && draft.busyURIs == ["personal"])
    }

    @Test("what is refused, by the web's form or the server, is said before it is sent")
    func problems() throws {
        func problem(_ edit: (inout AppointmentDraft) -> Void) throws -> String? {
            var draft = AppointmentDraft(try recorded(), zone: berlin)
            edit(&draft)
            return draft.problem(text)
        }
        #expect(try problem { _ in } == nil)
        #expect(try problem { $0.name = "  " } == "It needs a name.")
        #expect(try problem { $0.minutes = "0" } != nil)
        #expect(try problem { $0.minutes = "soon" } != nil)
        #expect(try problem { $0.calendarURI = nil } != nil)
        #expect(try problem { $0.dailyMaximum = "0" } != nil)
        #expect(try problem { $0.dailyMaximum = "many" } != nil)
        #expect(try problem { $0.dailyMaximum = " " } == nil)
        #expect(
            try problem {
                $0.firstDay = 200
                $0.lastDay = 200
            } == "The last day is before the first.")
        #expect(
            try problem { draft in
                draft.hours.add(to: .friday)
                guard let id = draft.hours.stretches(.friday).first?.id else { return }
                draft.hours.change(id, on: .friday) { $0.setEnd($0.start) }
            } == "On Friday, the hours end before they start.")
    }

    // MARK: - Hours

    private func clock(_ moment: Int?, _ zone: String) throws -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(try #require(moment)))
        return date.formatted(
            Date.ISO8601FormatStyle(timeZone: try #require(TimeZone(identifier: zone))).time(
                includingFractionalSeconds: false))
    }

    @Test("another time zone keeps what the clock says")
    func zones() throws {
        var hours = WeeklyHours.usual(in: berlin)
        for zone in ["Asia/Kathmandu", "America/New_York", "UTC"] {
            hours.zoneId = zone
            let week = hours.availability(today: today)
            #expect(week.timezoneId == zone)
            #expect(try clock(week.slots[.monday]?.first?.start, zone) == "09:00:00")
            #expect(try clock(week.slots[.monday]?.first?.end, zone) == "17:00:00")
            #expect(WeeklyHours(week).stretches(.monday).map(\.start) == [540])
        }
    }

    @Test("a time that this day does not have is written on the next one")
    func gap() throws {
        // Clocks go from 2:00 to 3:00 in Berlin on 28 March 2027.
        let sunday = try GridFixture().date("2027-03-28 12:00")
        var hours = WeeklyHours(zoneId: "Europe/Berlin", days: [:])
        hours.add(to: .monday)
        let id = try #require(hours.stretches(.monday).first?.id)
        hours.change(id, on: .monday) {
            $0.start = 150
            $0.setEnd(200)
        }
        let slot = hours.availability(today: sunday).slots[.monday]?.first
        #expect(try clock(slot?.start, "Europe/Berlin") == "02:30:00")
        #expect(try clock(slot?.end, "Europe/Berlin") == "03:20:00")
    }

    @Test("hours are added after the last ones, and the last one of a day leaves it empty")
    func adding() throws {
        var hours = WeeklyHours.usual(in: berlin)
        hours.add(to: .monday)
        #expect(hours.stretches(.monday).map { [$0.start, $0.end] } == [[540, 1_020], [1_080, 1_200]])
        hours.add(to: .monday)
        hours.add(to: .monday)
        #expect(hours.stretches(.monday).allSatisfy(\.isForward) && hours.wrongDay == nil)
        for stretch in hours.stretches(.tuesday) { hours.remove(stretch.id, from: .tuesday) }
        #expect(hours.stretches(.tuesday).isEmpty)
        #expect(hours.availability(today: today).slots[.tuesday]?.isEmpty == true)
    }

    // MARK: - Words

    @Test("the lengths are the web client's, and one it does not have stays a choice")
    func lengths() {
        #expect(
            BookingText.lengths(0...3_600, including: 0).map { $0 / 60 } == Array(stride(from: 5, through: 60, by: 5)))
        #expect(BookingText.lengths(0...3_600, including: 420).contains(420))
        #expect(
            BookingText.lengths(7 * 86_400...365 * 86_400, including: nil).map { $0 / 86_400 }
                == [7, 14, 28, 30, 42, 60, 90, 180, 270, 365])
        #expect(text.length(300) == "5 minutes")
        #expect(text.length(3_600) == "1 hour")
        #expect(text.length(5_400) == "1 hour, 30 minutes")
        #expect(text.length(14 * 86_400) == "2 weeks")
        #expect(text.length(60 * 86_400) == "2 months")
        #expect(text.length(365 * 86_400) == "1 year")
    }

    @Test("numbers are read in any script, and nothing else is")
    func numbers() {
        #expect(BookingText.number(" 45 ") == 45)
        #expect(BookingText.number("٤٥") == 45)
        for wrong in ["", "-5", "4.5", "½", "999999999999"] { #expect(BookingText.number(wrong) == nil, "\(wrong)") }
    }

    @Test("a week begins where the user's does")
    func week() throws {
        #expect(text.week.first == .monday && text.name(.monday) == "Monday" && text.name(.sunday) == "Sunday")
        let american = BookingText(calendar: try GridFixture(firstWeekday: 1).calendar, locale: text.locale)
        #expect(american.week.first == .sunday && american.week.last == .saturday)
    }

    @Test("a limit says when, a refusal says why")
    func failures() throws {
        #expect(text.failure(.success, at: today) == nil)
        #expect(
            text.failure(.failure(.rateLimited(retryAfter: .seconds(1_200))), at: today)?.contains("11:00") == true)
        #expect(
            text.failure(.failure(.server(status: 422, message: "Length must be greater than zero")), at: today)?
                .contains("Length must") == true)
        #expect(text.failure(.failure(.notFound), at: today)?.contains("does not exist") == true)
    }
}
