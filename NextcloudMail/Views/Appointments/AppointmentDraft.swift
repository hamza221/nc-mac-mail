// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// An appointment configuration while it is being edited: what is in the fields.
///
/// What was not touched goes back exactly as it came, also where another client chose something
/// these fields cannot say.
nonisolated struct AppointmentDraft: Hashable, Sendable {
    var name = ""
    var location = ""
    var makesConversation = false
    var notes = ""
    /// As typed.
    var minutes = "5"
    /// Seconds, like every length below.
    var increment = 15 * 60
    var calendarURI: String?
    /// Other calendars whose events block a time.
    var busyURIs: [String] = []
    var visibility = AppointmentSettings.Visibility.private
    var hours: WeeklyHours
    /// 0 is none.
    var before = 0
    var after = 0
    var notice = 0
    /// As typed; empty is no limit.
    var dailyMaximum = ""
    /// Nil is no limit. Two months, as on the web.
    var future: Int? = 60 * 86_400
    /// Moments: the start of the first day, and the end of the last.
    var firstDay: Int?
    var lastDay: Int?

    private var loaded: AppointmentSettings?

    /// The web client's defaults.
    init(calendar: BookingCalendar?, zone: TimeZone) {
        calendarURI = calendar?.uri
        hours = .usual(in: zone)
    }

    init(_ settings: AppointmentSettings, zone: TimeZone) {
        name = settings.name
        location = settings.location ?? ""
        makesConversation = settings.createTalkRoom
        notes = settings.description ?? ""
        minutes = String(Int((Double(settings.length) / 60).rounded()))
        increment = settings.increment
        calendarURI = settings.targetCalendarUri
        busyURIs = settings.calendarFreeBusyUris
        visibility = settings.visibility
        hours = settings.availability.map(WeeklyHours.init) ?? .usual(in: zone)
        before = settings.preparationDuration
        after = settings.followupDuration
        notice = settings.timeBeforeNextSlot
        dailyMaximum = settings.dailyMax.map(String.init) ?? ""
        future = settings.futureLimit
        firstDay = settings.start
        lastDay = settings.end
        loaded = settings
    }

    /// Books into this calendar, which blocks times anyway.
    mutating func book(into calendar: BookingCalendar) {
        calendarURI = calendar.uri
        busyURIs.removeAll { $0 == calendar.uri }
    }

    /// What is missing or wrong first, by the rules of the web client's form and of the server.
    func problem(_ text: BookingText) -> String? {
        if name.allSatisfy(\.isWhitespace) { return String(localized: "It needs a name.") }
        if (BookingText.number(minutes) ?? 0) < 1 { return String(localized: "It has to last at least one minute.") }
        if calendarURI == nil { return String(localized: "There is no calendar to book into.") }
        if let day = hours.wrongDay {
            return String(localized: "On \(text.name(day)), the hours end before they start.")
        }
        if !dailyMaximum.allSatisfy(\.isWhitespace), (BookingText.number(dailyMaximum) ?? 0) < 1 {
            return String(localized: "The most bookings per day has to be a number, or empty.")
        }
        if let firstDay, let lastDay, firstDay >= lastDay {
            return String(localized: "The last day is before the first.")
        }
        return nil
    }

    /// The body of a create or an update. Nil while there is a problem with it.
    func settings(today: Date) -> AppointmentSettings? {
        guard let calendarURI, let typed = BookingText.number(minutes), typed > 0 else { return nil }
        let untouched =
            loaded.map { String(Int((Double($0.length) / 60).rounded())) == minutes ? $0.length : nil } ?? nil
        return AppointmentSettings(
            name: name, description: notes, location: location.isEmpty ? nil : location, visibility: visibility,
            targetCalendarUri: calendarURI, calendarFreeBusyUris: busyURIs,
            availability: hours.availability(today: today), start: firstDay, end: lastDay,
            length: untouched ?? typed * 60, increment: increment, preparationDuration: before, followupDuration: after,
            timeBeforeNextSlot: notice, dailyMax: BookingText.number(dailyMaximum), futureLimit: future,
            createTalkRoom: makesConversation)
    }
}

nonisolated extension BookingText {
    func name(_ day: WeeklyHours.Weekday) -> String {
        let names = Self.symbols(calendar, locale)
        // Foundation counts from Sunday.
        return names[((WeeklyHours.Weekday.allCases.firstIndex(of: day) ?? 0) + 1) % 7]
    }

    /// From the user's first weekday on.
    var week: [WeeklyHours.Weekday] {
        let days = WeeklyHours.Weekday.allCases
        let first = (calendar.firstWeekday + 5) % 7
        return Array(days[first...] + days[..<first])
    }

    private static func symbols(_ calendar: Calendar, _ locale: Locale) -> [String] {
        var calendar = calendar
        calendar.locale = locale
        return calendar.standaloneWeekdaySymbols
    }
}
