// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailSync
import NextcloudUI

extension AttendeeTimes {
    /// People's times for the calendar grid: their busy stretches, each with a name and a word, and over all
    /// the days that are shown a bar for everybody whose times are not there. An empty column would say
    /// "free".
    func items(
        of people: [(address: String, name: String)], in shown: DateInterval, text: EventEditorText
    ) -> [CalendarGridItem] {
        people.enumerated().flatMap { order, person -> [CalendarGridItem] in
            let color = NCUsernameColor.rgb(for: person.address)
            // Not the stretches first: those of the week before are still there when a week is turned.
            let attendance = attendance(of: person.address, at: shown)
            guard attendance != .asking, attendance != .unknown, let periods = times.periods(of: person.address)
            else {
                return [
                    CalendarGridItem(
                        id: "people/\(order)/all", title: "\(person.name): \(text.attendance(attendance))",
                        start: shown.start, end: shown.end, isAllDay: true, color: color, answer: .proposed,
                        calendarOrder: order, canMove: false, canChangeAllDay: false)
                ]
            }
            return periods.enumerated().map { index, period in
                CalendarGridItem(
                    id: "people/\(order)/\(index)", title: Self.title(person.name, period.kind),
                    start: period.start, end: period.end, color: color, isTentative: period.kind == .tentative,
                    isFree: period.kind == .unavailable, calendarOrder: order, canMove: false,
                    canChangeAllDay: false)
            }
        }
    }

    private static func title(_ name: String, _ kind: BusyTimes.Kind) -> String {
        switch kind {
        case .busy: String(localized: "\(name), busy")
        case .tentative: String(localized: "\(name), maybe")
        case .unavailable: String(localized: "\(name), away")
        }
    }
}
