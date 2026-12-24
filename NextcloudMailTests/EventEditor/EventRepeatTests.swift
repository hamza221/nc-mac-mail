// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import Testing

@testable import NextcloudMail

@Suite("Repeat options")
@MainActor
struct EventRepeatTests {
    private let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt

    /// Wednesday 13 January 2027, 10:00 in Berlin: the second Wednesday.
    private func times(_ start: String = "2027-01-13 10:00", isAllDay: Bool = false) throws -> ICalEventTimes {
        let start = try EventEditorFixture.reading(start)
        return ICalEventTimes(
            start: start, end: start.addingTimeInterval(3_600), isAllDay: isAllDay, zone: .named("Europe/Berlin"))
    }

    private func rule(
        _ frequency: EventRepeat.Frequency, times custom: ICalEventTimes? = nil,
        _ edit: (inout EventRepeat, ICalEventTimes) throws -> Void = { _, _ in }
    ) throws -> String? {
        let times = try custom ?? times()
        var repetition = EventRepeat()
        repetition.setFrequency(frequency, times: times)
        try edit(&repetition, times)
        return repetition.recurrence(for: times, displayZone: berlin)?.rawValue
    }

    /// The expected texts were written by the web client's own library, `@nextcloud/calendar-js`, asked
    /// the way its editor asks it (`calendarObjectInstance.js`), for the same choices.
    @Test func theTextIsTheWebClients() throws {
        #expect(try rule(.never) == nil)
        #expect(try rule(.daily) == "FREQ=DAILY")
        #expect(try rule(.daily) { edit, _ in edit.change { $0.interval = 3 } } == "FREQ=DAILY;INTERVAL=3")
        #expect(
            try rule(.daily) { edit, _ in
                edit.change {
                    $0.interval = 3
                    $0.end = .after(5)
                }
            } == "FREQ=DAILY;COUNT=5;INTERVAL=3")
        #expect(try rule(.weekly) == "FREQ=WEEKLY;BYDAY=WE")
        #expect(
            try rule(.weekly) { edit, _ in
                edit.change {
                    $0.weekdays.append(.monday)
                    $0.interval = 2
                }
            } == "FREQ=WEEKLY;INTERVAL=2;BYDAY=WE,MO")
        #expect(
            try rule(.weekly) { edit, _ in
                let last = try EventEditorFixture.reading("2027-06-30 00:00")
                edit.change {
                    $0.interval = 2
                    $0.end = .on(last)
                }
            } == "FREQ=WEEKLY;INTERVAL=2;BYDAY=WE;UNTIL=20270630T215959Z")
        #expect(try rule(.monthly) == "FREQ=MONTHLY;BYMONTHDAY=13")
        #expect(
            try rule(.monthly) { edit, _ in edit.change { $0.monthDays.append(28) } } == "FREQ=MONTHLY;BYMONTHDAY=13,28")
        #expect(
            try rule(.monthly) { $0.setUsesPosition(true, times: $1) } == "FREQ=MONTHLY;BYDAY=WE;BYSETPOS=2")
        #expect(
            try rule(.monthly) { edit, times in
                edit.setUsesPosition(true, times: times)
                edit.change {
                    $0.positionDays = EventRepeat.workdays
                    $0.position = -1
                    $0.end = .after(4)
                }
            } == "FREQ=MONTHLY;COUNT=4;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1")
        #expect(try rule(.yearly) == "FREQ=YEARLY;BYMONTH=1;BYMONTHDAY=13")
        #expect(
            try rule(.yearly) { edit, _ in edit.change { $0.months.append(7) } }
                == "FREQ=YEARLY;BYMONTH=1,7;BYMONTHDAY=13")
        #expect(
            try rule(.yearly) { edit, times in
                edit.setUsesPosition(true, times: times)
                edit.change { $0.interval = 2 }
            } == "FREQ=YEARLY;INTERVAL=2;BYMONTH=1;BYDAY=WE;BYSETPOS=2")
    }

    @Test func theLastDayBelongsToTheSeries() throws {
        let last = try EventEditorFixture.reading("2027-01-15 00:00")
        func end(_ edit: inout EventRepeat, _: ICalEventTimes) { edit.change { $0.end = .on(last) } }
        var floating = try times()
        floating.setStartZone(.floating)
        #expect(try rule(.daily, times: times(isAllDay: true), end) == "FREQ=DAILY;UNTIL=20270115")
        #expect(try rule(.daily, times: floating, end) == "FREQ=DAILY;UNTIL=20270115T235959")
        let zoned = try times()
        let text = try #require(try rule(.daily, times: zoned, end))
        #expect(text == "FREQ=DAILY;UNTIL=20270115T225959Z")
        #expect(try starts(text, times: zoned).count == 3)
    }

    /// What the engine makes of a rule, in the first half of 2027.
    private func starts(_ rule: String, times: ICalEventTimes) throws -> [String] {
        var component = ICalComponent(name: "VEVENT")
        times.write(to: &component)
        component.recurrence = ICalRecurrence(rule)
        var calendar = ICalendar()
        calendar.root.components = [component]
        let range =
            try EventEditorFixture.reading("2027-01-01 00:00")..<EventEditorFixture.reading("2027-07-01 00:00")
        let expansion = calendar.occurrences(in: range, displayZone: berlin)
        #expect(expansion.unsupportedRule == nil)
        return expansion.occurrences.map {
            $0.start.formatted(.iso8601.year().month().day().timeZone(separator: .omitted)).prefix(10).description
        }
    }

    @Test func theEngineExpandsWhatTheOptionsSay() throws {
        let times = try times()
        #expect(
            try starts("FREQ=MONTHLY;BYDAY=WE;BYSETPOS=2", times: times) == [
                "2027-01-13", "2027-02-10", "2027-03-10", "2027-04-14", "2027-05-12", "2027-06-09",
            ])
        #expect(
            try starts("FREQ=MONTHLY;COUNT=4;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1", times: times) == [
                "2027-01-13", "2027-01-29", "2027-02-26", "2027-03-31",
            ])
        #expect(
            try starts("FREQ=WEEKLY;INTERVAL=2;BYDAY=WE,MO;COUNT=4", times: times) == [
                "2027-01-13", "2027-01-25", "2027-01-27", "2027-02-08",
            ])
    }

    @Test(
        "a rule the options can say in full is read, and written back as it was",
        arguments: [
            "FREQ=DAILY", "FREQ=DAILY;INTERVAL=3;COUNT=5", "FREQ=WEEKLY", "FREQ=WEEKLY;BYDAY=FR,MO;WKST=SU",
            "FREQ=WEEKLY;UNTIL=20270630T080000Z", "FREQ=MONTHLY", "FREQ=MONTHLY;BYMONTHDAY=1,31",
            "FREQ=MONTHLY;BYDAY=3WE", "FREQ=MONTHLY;BYDAY=-1FR", "FREQ=MONTHLY;BYDAY=SU,SA;BYSETPOS=1",
            "FREQ=YEARLY", "FREQ=YEARLY;BYMONTH=11;BYDAY=4TH", "FREQ=YEARLY;BYMONTH=1,7;BYMONTHDAY=13",
        ])
    func isSupported(_ raw: String) throws {
        let repetition = EventRepeat(ICalRecurrence(raw), times: try times(), displayZone: berlin)
        #expect(!repetition.isIncomplete)
        #expect(repetition.recurrence(for: try times(), displayZone: berlin)?.rawValue == ICalRecurrence(raw).rawValue)
    }

    /// The web client marks the same ones (`recurrenceRule.js`), and does not say so when a rule has more
    /// than one of them only by its month.
    @Test(
        "a rule that says more is kept until it is changed",
        arguments: [
            "FREQ=HOURLY", "FREQ=DAILY;BYDAY=MO", "FREQ=WEEKLY;BYMONTH=1", "FREQ=MONTHLY;BYMONTHDAY=-1",
            "FREQ=MONTHLY;BYDAY=MO,1FR", "FREQ=MONTHLY;BYDAY=FR;BYMONTHDAY=13", "FREQ=MONTHLY;BYDAY=MO;BYSETPOS=6",
            "FREQ=MONTHLY;BYDAY=MO;BYSETPOS=1,2", "FREQ=YEARLY;BYWEEKNO=20", "FREQ=YEARLY;BYDAY=20MO",
            "FREQ=DAILY;COUNT=3;UNTIL=20270201", "FREQ=WEEKLY;RSCALE=CHINESE",
        ])
    func isIncomplete(_ raw: String) throws {
        let times = try times()
        var repetition = EventRepeat(ICalRecurrence(raw), times: times, displayZone: berlin)
        #expect(repetition.isIncomplete)
        #expect(repetition.recurrence(for: times, displayZone: berlin)?.rawValue == ICalRecurrence(raw).rawValue)
        repetition.setFrequency(repetition.options.frequency == .daily ? .weekly : .daily, times: times)
        #expect(!repetition.isIncomplete)
        let new = try #require(repetition.recurrence(for: times, displayZone: berlin))
        guard case .rule = new else {
            Issue.record("still unsupported")
            return
        }
    }

    @Test func theRuleFollowsTheEvent() throws {
        let (old, new) = (try times(), try times("2027-02-18 10:00"))
        func moved(_ raw: String) throws -> String? {
            EventRepeat(ICalRecurrence(raw), times: old, displayZone: berlin).following(from: old, to: new)
                .recurrence(for: new, displayZone: berlin)?.rawValue
        }
        // From Wednesday the 13th to Thursday the 18th of February, the third of the month.
        #expect(try moved("FREQ=WEEKLY;BYDAY=WE") == "FREQ=WEEKLY;BYDAY=TH")
        #expect(try moved("FREQ=WEEKLY;BYDAY=MO,WE") == "FREQ=WEEKLY;BYDAY=MO,WE")
        #expect(try moved("FREQ=MONTHLY;BYMONTHDAY=13") == "FREQ=MONTHLY;BYMONTHDAY=18")
        #expect(try moved("FREQ=MONTHLY;BYDAY=2WE") == "FREQ=MONTHLY;BYDAY=TH;BYSETPOS=3")
        #expect(try moved("FREQ=MONTHLY;BYDAY=-1FR") == "FREQ=MONTHLY;BYDAY=-1FR")
        #expect(try moved("FREQ=YEARLY;BYMONTH=1;BYMONTHDAY=13") == "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=18")
        #expect(try moved("FREQ=DAILY;BYDAY=WE") == "FREQ=DAILY;BYDAY=WE")
        // There and back is where it was.
        let read = EventRepeat(ICalRecurrence("FREQ=WEEKLY;BYDAY=WE"), times: old, displayZone: berlin)
        #expect(read.following(from: old, to: new).following(from: new, to: old) == read)
    }

    @Test func inWords() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = berlin
        calendar.firstWeekday = 2
        let text = EventRepeatText(calendar: calendar, locale: Locale(identifier: "en_GB"))
        func words(_ raw: String?) throws -> String {
            text.summary(EventRepeat(raw.map { ICalRecurrence($0) }, times: try times(), displayZone: berlin))
        }
        #expect(try words(nil) == "Does not repeat")
        #expect(try words("FREQ=DAILY;COUNT=3") == "Daily 3 times")
        #expect(
            try words("FREQ=WEEKLY;INTERVAL=2;BYDAY=FR,WE;UNTIL=20270630T080000Z")
                == "Every 2 weeks on Wednesday, Friday until 30/06/2027")
        #expect(try words("FREQ=MONTHLY;BYMONTHDAY=13,28") == "Monthly on days 13, 28")
        #expect(try words("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1") == "Monthly on the last weekday")
        #expect(try words("FREQ=YEARLY;BYMONTH=11;BYDAY=4TH") == "Yearly in November on the fourth Thursday")
        #expect(try words("FREQ=HOURLY") == "Repeats in another way")
        #expect(text.week.first == .monday)
    }
}

@Suite("Reminders")
@MainActor
struct EventReminderTests {
    private func text() -> EventReminderText {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return EventReminderText(calendar: calendar, locale: Locale(identifier: "en_GB"))
    }

    /// Whether the hour has a zero in front is a setting of the Mac.
    private func plain(_ words: String) -> String { words.replacingOccurrences(of: "at 0", with: "at ") }

    @Test func theSuggestionsInWords() {
        let text = text()
        func words(_ isAllDay: Bool) -> [String] {
            EventReminder.suggestions(isAllDay: isAllDay).map {
                plain(text.when(EventReminder(id: 0, seconds: $0), isAllDay: isAllDay))
            }
        }
        #expect(
            words(false) == [
                "At the start", "5 minutes before", "10 minutes before", "15 minutes before", "30 minutes before",
                "45 minutes before", "1 hour before", "2 hours before", "3 hours before", "1 day before",
                "2 days before",
            ])
        #expect(
            words(true) == [
                "On the day at 9:00", "1 day before at 9:00", "2 days before at 9:00", "3 days before at 9:00",
                "1 week before at 9:00",
            ])
    }

    @Test func triggersAreTheWebClients() {
        func trigger(_ seconds: Int) -> String? {
            EventReminder(id: 0, seconds: seconds).alarm.component.property("TRIGGER")?.serializedLine
        }
        #expect(trigger(-900) == "TRIGGER:-PT15M")
        #expect(trigger(-86_400) == "TRIGGER:-P1D")
        #expect(trigger(32_400) == "TRIGGER:PT9H")
        #expect(trigger(-39 * 3_600) == "TRIGGER:-P1DT15H")
        #expect(trigger(-604_800) == "TRIGGER:-P1W")
    }

    @Test func aDayDistanceIsWhatWasTyped() {
        var reminder = EventReminder(id: 0, seconds: -15 * 3_600, isDefault: true)
        #expect(reminder.dayDistance == .init(amount: 1, unit: .days, minutes: 540))
        reminder.dayDistance.minutes = 8 * 60 + 30
        #expect(reminder.secondsFromStart == -(15 * 3_600 + 1_800))
        // The calendar's default is the user's own once it is changed.
        #expect(!reminder.isDefault)
        reminder.dayDistance = .init(amount: 2, unit: .weeks, minutes: 0)
        #expect(reminder.secondsFromStart == -14 * 86_400)
        #expect(reminder.dayDistance == .init(amount: 2, unit: .weeks, minutes: 0))
        reminder.dayDistance = .init(amount: 0, unit: .days, minutes: 540)
        #expect(reminder.secondsFromStart == 32_400)
    }

    @Test func otherClientsRemindersAreRead() throws {
        func read(_ lines: String...) throws -> EventReminder {
            let component = try EventDraftTests.component(
                ["UID:a", "DTSTART:20270114T090000Z"], alarm: ["BEGIN:VALARM"] + lines + ["END:VALARM"])
            return EventReminder(id: 0, alarm: try #require(component.alarms.first))
        }
        let text = text()
        let end = try read("ACTION:PROCEDURE", "TRIGGER;RELATED=END:-PT10M", "ATTACH:x")
        #expect(text.when(end, isAllDay: false) == "10 minutes before the end")
        #expect(text.kind(end.action) == "Other reminder")
        #expect(!end.canEditTime(isAllDay: false))
        let date = try read("ACTION:AUDIO", "TRIGGER;VALUE=DATE-TIME:20270113T080000Z")
        #expect(plain(text.when(date, isAllDay: false)) == "13 Jan 2027 at 8:00")
        #expect(date.canEditTime(isAllDay: false))
        #expect(!(try read("ACTION:DISPLAY", "TRIGGER:PT10M")).canEditTime(isAllDay: false))
        #expect(try read("ACTION:DISPLAY", "TRIGGER:PT10M").canEditTime(isAllDay: true))
    }
}
