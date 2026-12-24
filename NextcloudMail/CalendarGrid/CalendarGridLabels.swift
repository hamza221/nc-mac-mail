// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// Every string the grid shows or speaks about dates and events, for one calendar and locale.
///
/// A value of its own so that VoiceOver's reading of an event is tested as text.
nonisolated struct CalendarGridLabels: Hashable, Sendable {
    let calendar: Calendar
    let locale: Locale

    private var style: Date.FormatStyle {
        Date.FormatStyle(
            date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    // MARK: Visible

    func time(_ date: Date) -> String { date.formatted(style.hour().minute()) }

    func times(_ range: CalendarGridRange) -> String {
        range.isAllDay ? String(localized: "All day") : "\(time(range.start)) – \(time(range.end))"
    }

    /// The time axis: whole hours, as the locale writes them.
    func hour(_ date: Date) -> String {
        // `j` is "the locale's hour"; without minutes a 24-hour locale would show a bare "9".
        let usesHalves = Locale.HourCycle.usesHalfDays(locale)
        return date.formatted(usesHalves ? style.hour() : style.hour().minute())
    }

    func weekday(_ date: Date) -> String { date.formatted(style.weekday(.abbreviated)) }
    func weekdayInitial(_ date: Date) -> String { date.formatted(style.weekday(.narrow)) }
    func dayNumber(_ date: Date) -> String { date.formatted(style.day()) }
    func monthName(_ date: Date) -> String { date.formatted(style.month(.wide)) }
    func dayAndMonth(_ date: Date) -> String { date.formatted(style.day().month(.abbreviated)) }

    func listDay(_ date: Date) -> String { date.formatted(style.weekday(.wide).day().month(.wide).year()) }

    func title(_ item: CalendarGridItem) -> String {
        guard item.title.allSatisfy(\.isWhitespace) else { return item.title }
        return item.kind == .event ? String(localized: "Untitled event") : String(localized: "Untitled task")
    }

    func weekNumber(_ number: Int) -> String { String(localized: "Week \(number)") }
    func more(_ count: Int) -> String { String(localized: "+\(count) more") }

    /// The first line of the tooltip and of a drag's copy.
    func summary(_ item: CalendarGridItem) -> String {
        [times(item.range), title(item), item.location, states(item).joined(separator: ", ")]
            .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: Spoken

    func spokenDay(_ day: CalendarGridDay, now: Date, eventCount: Int) -> String {
        var parts = [fullDate(day.start)]
        if day.contains(now) { parts.append(String(localized: "Today")) }
        parts.append(events(eventCount))
        return parts.joined(separator: ", ")
    }

    func events(_ count: Int) -> String {
        switch count {
        case 0: String(localized: "No events")
        case 1: String(localized: "1 event")
        default: String(localized: "\(count) events")
        }
    }

    func spokenMore(_ count: Int, on day: Date) -> String {
        count == 1
            ? String(localized: "1 more event on \(fullDate(day))")
            : String(localized: "\(count) more events on \(fullDate(day))")
    }

    /// Title, then when, then everything the drawing says with a shape or a colour.
    func spoken(_ item: CalendarGridItem) -> String {
        var parts = [title(item), spoken(item.range)]
        parts += states(item)
        if let location = item.location, !location.isEmpty { parts.append(location) }
        if let calendarName = item.calendarName { parts.append(calendarName) }
        return parts.joined(separator: ", ")
    }

    func spoken(_ range: CalendarGridRange) -> String {
        let last = calendar.startOfDay(for: max(range.start, range.end.addingTimeInterval(-1)))
        let isOneDay = calendar.isDate(range.start, inSameDayAs: last)
        if range.isAllDay {
            return isOneDay
                ? String(localized: "All day, \(fullDate(range.start))")
                : String(localized: "All day, \(fullDate(range.start)) to \(fullDate(last))")
        }
        let start = "\(fullDate(range.start)), \(time(range.start))"
        let end = isOneDay ? time(range.end) : "\(fullDate(range.end)), \(time(range.end))"
        return String(localized: "\(start) to \(end)")
    }

    func states(_ item: CalendarGridItem) -> [String] {
        var states: [String] = []
        switch item.kind {
        case .event: break
        case .task(isCompleted: false): states.append(String(localized: "Task"))
        case .task(isCompleted: true): states.append(String(localized: "Completed task"))
        }
        if item.needsDecision { states.append(String(localized: "Needs your decision")) }
        if item.isCancelled { states.append(String(localized: "Cancelled")) }
        switch item.answer {
        case .settled: break
        case .needsAction: states.append(String(localized: "Invitation, not answered"))
        case .declined: states.append(String(localized: "Declined"))
        case .allDeclined: states.append(String(localized: "All participants declined"))
        case .proposed: states.append(String(localized: "Proposed"))
        }
        if item.isTentative { states.append(String(localized: "Tentative")) }
        if item.isFree { states.append(String(localized: "Free")) }
        if item.hasAttendees { states.append(String(localized: "With attendees")) }
        return states
    }

    private func fullDate(_ date: Date) -> String {
        date.formatted(style.weekday(.wide).day().month(.wide).year())
    }
}

extension Locale.HourCycle {
    fileprivate nonisolated static func usesHalfDays(_ locale: Locale) -> Bool {
        switch locale.hourCycle {
        case .oneToTwelve, .zeroToEleven: true
        default: false
        }
    }
}
