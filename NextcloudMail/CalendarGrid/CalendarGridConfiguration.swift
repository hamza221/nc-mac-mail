// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// Which calendar surface to draw. The names are the web client's.
nonisolated enum CalendarGridMode: String, CaseIterable, Hashable, Sendable {
    case day
    case week
    case month
    case year
    /// One month of days with events.
    case list
    /// Twelve months of days with events, starting with the date's month.
    case yearList
    /// The day view narrowed for the agenda panel, which draws its own date header.
    case compactDay

    /// A time axis, as opposed to day cells or rows.
    var isTimeGrid: Bool { self == .day || self == .week || self == .compactDay }
    var isList: Bool { self == .list || self == .yearList }
}

/// How the grid draws, as opposed to what.
nonisolated struct CalendarGridConfiguration: Hashable, Sendable {
    /// The length of one row of the time axis, and the step a drag snaps to.
    enum Density: Int, CaseIterable, Hashable, Sendable {
        case fiveMinutes = 5
        case tenMinutes = 10
        case fifteenMinutes = 15
        case twentyMinutes = 20
        case thirtyMinutes = 30
        case sixtyMinutes = 60

        var minutes: Int { rawValue }
    }

    /// Carries the first weekday, the week numbering and the time zone to draw in.
    var calendar: Calendar
    var density: Density
    /// Week and month only: a day view opened on a Saturday still shows it.
    var showsWeekends: Bool
    var showsWeekNumbers: Bool
    /// Off, month rows and the all-day area grow to show every event.
    var limitsEvents: Bool

    init(
        calendar: Calendar = .current,
        density: Density = .thirtyMinutes,
        showsWeekends: Bool = true,
        showsWeekNumbers: Bool = false,
        limitsEvents: Bool = true
    ) {
        self.calendar = calendar
        self.density = density
        self.showsWeekends = showsWeekends
        self.showsWeekNumbers = showsWeekNumbers
        self.limitsEvents = limitsEvents
    }
}
