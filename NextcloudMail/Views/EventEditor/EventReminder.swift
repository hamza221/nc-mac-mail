// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// One reminder of an event. It keeps the alarm it was read from, with whatever another client put
/// there, until the user changes it.
nonisolated struct EventReminder: Identifiable, Equatable, Sendable {
    /// The web client marks a reminder that came from the calendar's setting with this.
    static let defaultMark = "X-NC-DEFAULT-ALARM"

    enum Unit: Int, CaseIterable, Hashable, Sendable {
        case minutes = 60
        case hours = 3_600
        case days = 86_400
        case weeks = 604_800
    }

    /// "15 minutes", for an event with a time.
    struct Distance: Hashable, Sendable {
        var amount: Int
        var unit: Unit
        var isBefore: Bool
    }

    /// "2 days before at 9:00", for an all-day event. Zero days is the day itself.
    struct DayDistance: Hashable, Sendable {
        var amount: Int
        /// Days or weeks.
        var unit: Unit
        /// After midnight.
        var minutes: Int
    }

    static let amounts = 0...3_600

    let id: Int
    private(set) var alarm: ICalAlarm

    init(id: Int, alarm: ICalAlarm) {
        self.id = id
        self.alarm = alarm
    }

    /// - Parameter seconds: from the event's start, negative before it.
    init(id: Int, seconds: Int, isDefault: Bool = false) {
        self.id = id
        alarm = ICalAlarm(action: .display, trigger: .beforeOrAfterStart(Self.duration(seconds)))
        if isDefault { alarm.component.addProperty(DirectoryProperty(name: Self.defaultMark, value: "true")) }
    }

    /// The web client's suggestions (`defaultAlarmProvider.js`).
    static func suggestions(isAllDay: Bool) -> [Int] {
        isAllDay
            ? [9, -15, -39, -63, -159].map { $0 * 3_600 }
            : [0, -5, -10, -15, -30, -45, -60, -120, -180, -1_440, -2_880].map { $0 * 60 }
    }

    /// Days apart from the rest, which is how the web client writes them too.
    private static func duration(_ seconds: Int) -> ICalDuration {
        ICalDuration(days: seconds / 86_400, seconds: seconds % 86_400)
    }

    var isDefault: Bool { alarm.component.property(Self.defaultMark) != nil }

    var action: ICalAlarm.Action {
        get { alarm.action ?? .display }
        set { if newValue != action { alarm.action = newValue } }
    }

    /// Seconds from the event's start; nil for a reminder from its end or at a date.
    var secondsFromStart: Int? {
        get {
            guard case .beforeOrAfterStart(let duration) = alarm.trigger else { return nil }
            return duration.days * 86_400 + duration.seconds
        }
        set {
            guard let newValue, newValue != secondsFromStart else { return }
            alarm.trigger = .beforeOrAfterStart(Self.duration(newValue))
            own()
        }
    }

    /// The moment of a reminder on a date.
    var date: Date? {
        get {
            guard case .at(let time) = alarm.trigger else { return nil }
            // The RFC wants UTC; anything else is read as the web client would.
            return time.date ?? ICalendar().date(of: time, displayZone: .current)
        }
        set {
            guard let newValue, newValue != date else { return }
            alarm.trigger = .at(.utc(newValue))
            own()
        }
    }

    /// Changed by the user, so no longer the calendar's.
    private mutating func own() { alarm.component.removeProperties(Self.defaultMark) }

    /// Whether the fields can say when it is. As on the web: not from the end, and not after the
    /// start, except on the day itself.
    func canEditTime(isAllDay: Bool) -> Bool {
        if date != nil { return true }
        guard let seconds = secondsFromStart else { return false }
        return seconds <= (isAllDay ? 86_399 : 0)
    }

    var distance: Distance {
        get {
            let seconds = secondsFromStart ?? 0
            let size = abs(seconds)
            let unit = size == 0 ? .minutes : Unit.allCases.last { size % $0.rawValue == 0 } ?? .minutes
            return Distance(amount: size / unit.rawValue, unit: unit, isBefore: seconds <= 0)
        }
        set { secondsFromStart = newValue.amount * newValue.unit.rawValue * (newValue.isBefore ? -1 : 1) }
    }

    var dayDistance: DayDistance {
        get {
            let seconds = secondsFromStart ?? 0
            let days = max(0, -Int((Double(seconds) / 86_400).rounded(.down)))
            let minutes = (seconds + days * 86_400) / 60
            let isWeeks = days > 0 && days % 7 == 0
            return DayDistance(amount: isWeeks ? days / 7 : days, unit: isWeeks ? .weeks : .days, minutes: minutes)
        }
        set { secondsFromStart = newValue.minutes * 60 - newValue.amount * newValue.unit.rawValue }
    }

    /// With what RFC 5545 §3.6.6 asks for: a description, and for an email a subject and whom to
    /// write to. The web client fills them in when it saves.
    func complete(title: String, attendees: [DirectoryProperty]) -> ICalAlarm {
        var alarm = alarm
        guard alarm.action == .display || alarm.action == .email else { return alarm }
        if alarm.component.property("DESCRIPTION") == nil {
            alarm.component.setText("DESCRIPTION", to: String(localized: "This is an event reminder."))
        }
        for name in ["SUMMARY", "ATTENDEE"] { alarm.component.removeProperties(name) }
        guard alarm.action == .email else { return alarm }
        alarm.component.setText("SUMMARY", to: title.isEmpty ? String(localized: "Untitled event") : title)
        for attendee in attendees {
            let kind = attendee.parameter("CUTYPE")?.values.first?.uppercased()
            guard kind != "ROOM", kind != "RESOURCE" else { continue }
            alarm.component.addProperty(DirectoryProperty(name: "ATTENDEE", value: attendee.rawValue))
        }
        return alarm
    }
}

/// When a reminder is due, in words (`alarmFormat.js`).
nonisolated struct EventReminderText: Sendable {
    let calendar: Calendar
    let locale: Locale

    func when(_ reminder: EventReminder, isAllDay: Bool) -> String {
        switch reminder.alarm.trigger {
        case nil: return String(localized: "At a time that cannot be read")
        case .at:
            let style = Date.FormatStyle(
                date: .abbreviated, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            return reminder.date?.formatted(style) ?? ""
        case .beforeOrAfterStart:
            let seconds = reminder.secondsFromStart ?? 0
            return isAllDay && seconds < 86_400 ? onDay(reminder.dayDistance) : fromStart(seconds)
        case .beforeOrAfterEnd(let duration):
            let seconds = duration.days * 86_400 + duration.seconds
            if seconds == 0 { return String(localized: "At the end") }
            return seconds < 0
                ? String(localized: "\(length(-seconds)) before the end")
                : String(localized: "\(length(seconds)) after the end")
        }
    }

    func kind(_ action: ICalAlarm.Action) -> String {
        switch action {
        case .display: String(localized: "Notification")
        case .email: String(localized: "Email")
        case .audio: String(localized: "Notification with sound")
        case .other: String(localized: "Other reminder")
        }
    }

    func unit(_ unit: EventReminder.Unit) -> String {
        switch unit {
        case .minutes: String(localized: "minutes")
        case .hours: String(localized: "hours")
        case .days: String(localized: "days")
        case .weeks: String(localized: "weeks")
        }
    }

    private func fromStart(_ seconds: Int) -> String {
        if seconds == 0 { return String(localized: "At the start") }
        return seconds < 0
            ? String(localized: "\(length(-seconds)) before") : String(localized: "\(length(seconds)) after the start")
    }

    private func onDay(_ distance: EventReminder.DayDistance) -> String {
        let time = Date(timeIntervalSince1970: TimeInterval(distance.minutes * 60)).formatted(
            Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: .gmt))
        if distance.amount == 0 { return String(localized: "On the day at \(time)") }
        return String(localized: "\(length(distance.amount * distance.unit.rawValue)) before at \(time)")
    }

    /// In the largest unit that says it exactly.
    private func length(_ seconds: Int) -> String {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        formatter.calendar = calendar
        formatter.unitsStyle = .full
        var parts = DateComponents()
        switch EventReminder.Unit.allCases.last(where: { seconds % $0.rawValue == 0 }) {
        case .weeks:
            formatter.allowedUnits = .weekOfMonth
            parts.weekOfMonth = seconds / 604_800
        case .days:
            formatter.allowedUnits = .day
            parts.day = seconds / 86_400
        case .hours:
            formatter.allowedUnits = .hour
            parts.hour = seconds / 3_600
        case .minutes:
            formatter.allowedUnits = .minute
            parts.minute = seconds / 60
        case nil:
            formatter.allowedUnits = [.day, .hour, .minute, .second]
            parts.second = seconds
        }
        return formatter.string(from: parts) ?? ""
    }
}
