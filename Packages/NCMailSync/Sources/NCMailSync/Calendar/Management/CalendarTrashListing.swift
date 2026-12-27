// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailCore
internal import NCMailNet
internal import NCMailStore

extension CalendarTrash {
    /// - Parameters:
    ///   - home: the login's own home, whose listing has the deleted calendars.
    ///   - objects: every deleted event and task, its delegators' among them.
    ///   - calendars: the login's rows, to say where something was.
    ///   - zone: for a time without one.
    init(home: CalendarHome, objects: [TrashedCalendarObject], calendars: [CalendarRecord], zone: TimeZone) {
        let day = 86_400.0
        retentionDays = home.trashBin?.retention.map { Int((Double($0.components.seconds) / day).rounded(.up)) }
        bin = home.trashBin?.url
        items =
            home.deletedCalendars.map { calendar in
                Item(
                    url: calendar.url, kind: .calendar, title: calendar.displayName, color: calendar.color,
                    deletedAt: calendar.deletedAt, canChange: calendar.canWrite ?? true)
            }
            + objects.map { Self.item($0, among: calendars, zone: zone) }
        items.sort { ($0.deletedAt ?? .distantPast, $1.url.path()) > ($1.deletedAt ?? .distantPast, $0.url.path()) }
    }

    private static func item(
        _ object: TrashedCalendarObject, among calendars: [CalendarRecord], zone: TimeZone
    ) -> Item {
        var item = Item(url: object.url, kind: .event, title: nil, deletedAt: object.deletedAt)
        item.calendarId = calendar(of: object, among: calendars)
        // One that cannot be read can still be restored, and is listed without a name.
        guard let calendar = try? ICalendar.parse(object.calendarData) else { return item }
        let parts = calendar.root.components.filter { ["VEVENT", "VTODO"].contains($0.name.uppercased()) }
        guard let main = parts.first(where: { $0.property("RECURRENCE-ID") == nil }) ?? parts.first else { return item }
        let event = ICalEvent(component: main)
        item.kind = main.name.uppercased() == "VTODO" ? .task : .event
        item.title = event.summary
        guard let start = event.start ?? (item.kind == .task ? ICalTodo(component: main).due : nil) else { return item }
        item.isAllDay = start.isDateOnly
        item.start = calendar.date(of: start, displayZone: start.isDateOnly ? .gmt : zone)
        return item
    }

    /// The server names the calendar as the login's home does, except for a delegator's: there it adds
    /// `_delegated_by_`, and the calendar is in the delegator's home under its own name.
    private static func calendar(of object: TrashedCalendarObject, among calendars: [CalendarRecord]) -> Int64? {
        func last(_ path: String?) -> String? { path?.split(separator: "/").last.map { String($0) } }
        let delegator = last(object.delegator)
        let name = delegator == nil ? object.calendarURI : object.sourceCalendarURI ?? object.calendarURI
        return calendars.first { row in
            let uri = last(row.url)
            return last(row.delegatorURL) == delegator && (uri == name || uri?.removingPercentEncoding == name)
        }?.id
    }
}
