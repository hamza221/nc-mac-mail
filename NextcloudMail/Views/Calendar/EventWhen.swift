// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// How mail says when an event is, for one calendar and locale.
nonisolated struct EventWhen: Hashable, Sendable {
    let calendar: Calendar
    let locale: Locale

    private var style: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    private var interval: Date.IntervalFormatStyle {
        Date.IntervalFormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    /// "Thu, 14 Jan 2027, 10:00 – 11:00", with both days when it ends on another.
    func full(_ start: Date, _ end: Date, isAllDay: Bool) -> String {
        let days = style.weekday(.abbreviated).day().month(.abbreviated).year()
        guard isAllDay else {
            guard end > start else { return start.formatted(days.hour().minute()) }
            return (start..<end).formatted(
                interval.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute())
        }
        // The end is the midnight after the last day.
        let last = end.addingTimeInterval(-1)
        guard last > start, !calendar.isDate(start, inSameDayAs: last) else { return start.formatted(days) }
        return (start..<last).formatted(interval.weekday(.abbreviated).day().month(.abbreviated).year())
    }

    func full(_ date: EventDate) -> String { full(date.start, date.end, isAllDay: date.isAllDay) }

    /// "Thu 14 Jan".
    func day(_ date: Date) -> String {
        date.formatted(style.weekday(.abbreviated).day().month(.abbreviated))
    }

    /// "Thu 14 Jan, 10:00".
    func moment(_ date: Date, hasTime: Bool) -> String {
        guard hasTime else { return day(date) }
        return date.formatted(style.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    /// "tomorrow at 10:00", or the date when that is further away.
    func relative(_ date: Date, hasTime: Bool, now: Date) -> String {
        // The system's formatter counts from now and cannot be told another. Only its words are used.
        let days =
            calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)
            ).day ?? 0
        guard (-1...1).contains(days) else { return moment(date, hasTime: hasTime) }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        formatter.formattingContext = .middleOfSentence
        let word = formatter.localizedString(from: DateComponents(day: days))
        return hasTime ? String(localized: "\(word) at \(date.formatted(style.hour().minute()))") : word
    }
}

/// The user's calendar and language for a view that says when something is.
@MainActor
extension CalendarShell {
    func when(_ locale: Locale) -> EventWhen { EventWhen(calendar: clock.calendar, locale: locale) }
}
