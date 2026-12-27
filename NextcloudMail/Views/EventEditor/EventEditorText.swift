// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// The words of the event editor, in the user's language and calendar.
nonisolated struct EventEditorText: Sendable {
    /// The user's, in the zone the calendar is shown in.
    let calendar: Calendar
    let locale: Locale

    var repetition: EventRepeatText { EventRepeatText(calendar: calendar, locale: locale) }
    var reminder: EventReminderText { EventReminderText(calendar: calendar, locale: locale) }

    /// A calendar for readings (`ICalEventTimes`), which are clocks in GMT.
    var readings: Calendar {
        var calendar = calendar
        calendar.timeZone = .gmt
        return calendar
    }

    /// When it happens, on the user's clock.
    func whenHere(_ times: ICalEventTimes, zones: ICalendar) -> String {
        let interval = times.interval(in: zones, displayZone: calendar.timeZone)
        return CalendarGridLabels(calendar: calendar, locale: locale).spoken(
            CalendarGridRange(start: interval.start, end: interval.end, isAllDay: times.isAllDay))
    }

    /// The event's own clock, where that is another one: "10:00 in Tokyo".
    func whenThere(_ times: ICalEventTimes) -> String? {
        guard !times.isAllDay, hasOtherZone(times) else { return nil }
        let labels = CalendarGridLabels(calendar: readings, locale: locale)
        let start = String(localized: "\(labels.time(times.start)) in \(zone(times.startZone))")
        let end =
            times.endZone == times.startZone
            ? labels.time(times.end) : String(localized: "\(labels.time(times.end)) in \(zone(times.endZone))")
        return times.end == times.start ? start : "\(start) – \(end)"
    }

    /// What the fields say, wherever the user is.
    func when(_ times: ICalEventTimes) -> String {
        let labels = CalendarGridLabels(calendar: readings, locale: locale)
        guard times.isAllDay else {
            let range = labels.spoken(CalendarGridRange(start: times.start, end: times.end, isAllDay: false))
            if !hasOtherZone(times) { return range }
            return times.startZone == times.endZone
                ? "\(range) (\(zone(times.startZone)))" : "\(range) (\(zone(times.startZone)), \(zone(times.endZone)))"
        }
        let first = readings.startOfDay(for: times.start)
        let after = readings.date(byAdding: .day, value: 1, to: readings.startOfDay(for: times.end)) ?? times.end
        return labels.spoken(CalendarGridRange(start: first, end: after, isAllDay: true))
    }

    func hasOtherZone(_ times: ICalEventTimes) -> Bool {
        let here = ICalEventTimes.Zone(calendar.timeZone)
        return times.startZone != here || times.endZone != here
    }

    func zone(_ zone: ICalEventTimes.Zone) -> String {
        switch zone {
        case .floating: String(localized: "any time zone")
        case .utc: String(localized: "UTC")
        case .named(let id): Self.city(id)
        }
    }

    /// "Buenos Aires" of `America/Argentina/Buenos_Aires`.
    static func city(_ id: String) -> String {
        (id.split(separator: "/").last.map(String.init) ?? id).replacingOccurrences(of: "_", with: " ")
    }

    // MARK: - People

    private static let namedPeople = 3

    func names(_ people: [String]) -> String {
        guard people.count > Self.namedPeople + 1 else { return people.formatted(.list(type: .and).locale(locale)) }
        let rest = String(localized: "\(people.count - Self.namedPeople) more")
        return (people.prefix(Self.namedPeople) + [rest]).formatted(.list(type: .and).locale(locale))
    }

    func told(_ people: [CalendarEvent.Person], isAskedAgain: Bool) -> String {
        let names = names(people.map(\.displayName))
        return isAskedAgain
            ? String(localized: "\(names) will get an email and be asked to answer again.")
            : String(localized: "\(names) will get an email.")
    }

    func answer(_ answer: CalendarEvent.Answer?) -> String {
        switch answer {
        case .accepted: String(localized: "Accepted")
        case .tentative: String(localized: "Maybe")
        case .declined: String(localized: "Declined")
        case .needsAction, nil: String(localized: "No answer")
        }
    }

    // MARK: - Choices

    func update(_ scope: ICalScope, isRecurring: Bool) -> String {
        switch scope {
        case .occurrence:
            isRecurring ? String(localized: "Update This Date") : String(localized: "Update")
        case .future: String(localized: "Update This and Future Dates")
        case .series: String(localized: "Update Entire Series")
        }
    }

    func delete(_ scope: ICalScope, isRecurring: Bool) -> String {
        switch scope {
        case .occurrence: isRecurring ? String(localized: "Delete This Date") : String(localized: "Delete")
        case .future: String(localized: "Delete This and Future Dates")
        case .series: String(localized: "Delete Entire Series")
        }
    }

    /// The fixed values of a property with what the user calls them, the default first.
    static let statuses: [(value: String, title: String)] = [
        ("CONFIRMED", String(localized: "Confirmed")), ("TENTATIVE", String(localized: "Tentative")),
        ("CANCELLED", String(localized: "Cancelled")),
    ]
    static let visibilities: [(value: String, title: String)] = [
        ("PUBLIC", String(localized: "Public")), ("CONFIDENTIAL", String(localized: "Time and date only")),
        ("PRIVATE", String(localized: "Private")),
    ]
    static let transparencies: [(value: String, title: String)] = [
        ("OPAQUE", String(localized: "Busy")), ("TRANSPARENT", String(localized: "Free")),
    ]

    /// The web client's categories (`defaultCategories.js`).
    static let categories = [
        String(localized: "Anniversary"), String(localized: "Appointment"), String(localized: "Business"),
        String(localized: "Education"), String(localized: "Holiday"), String(localized: "Meeting"),
        String(localized: "Miscellaneous"), String(localized: "Non-working hours"), String(localized: "Not in office"),
        String(localized: "Personal"), String(localized: "Phone call"), String(localized: "Sick day"),
        String(localized: "Special occasion"), String(localized: "Travel"), String(localized: "Vacation"),
    ]

    /// Colours to pick from without the colour panel, named as CSS does.
    static let colors: [(name: String, title: String)] = [
        ("tomato", String(localized: "Tomato")), ("orange", String(localized: "Orange")),
        ("gold", String(localized: "Gold")), ("yellowgreen", String(localized: "Yellow green")),
        ("seagreen", String(localized: "Sea green")), ("teal", String(localized: "Teal")),
        ("deepskyblue", String(localized: "Sky blue")), ("royalblue", String(localized: "Royal blue")),
        ("slateblue", String(localized: "Slate blue")), ("orchid", String(localized: "Orchid")),
        ("sienna", String(localized: "Sienna")), ("slategray", String(localized: "Slate gray")),
    ]

    /// The links in a text that may be opened from an event anybody can have sent.
    static func links(in text: String) -> [(range: Range<String.Index>, url: URL)] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return []
        }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let url = match.url, let range = Range(match.range, in: text), mayOpen(url) else { return nil }
            return (range, url)
        }
    }

    static func mayOpen(_ url: URL) -> Bool {
        ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "")
    }

    static func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for link in links(in: text) {
            if let start = AttributedString.Index(link.range.lowerBound, within: result),
                let end = AttributedString.Index(link.range.upperBound, within: result)
            {
                result[start..<end].link = link.url
            }
        }
        return result
    }
}
