// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Observation

/// What one full calendar shows: the view, the day and the selection.
///
/// The main window has one for as long as the app runs, and every calendar window its own. Menu
/// commands act on whichever is in front (``CalendarCommandCenter``).
@MainActor
@Observable
final class CalendarViewState {
    /// The views to choose from, in the web's order. The compact day is the agenda panel's.
    nonisolated static let modes: [CalendarGridMode] = [.day, .week, .month, .year, .list, .yearList]

    /// The web server's default view.
    private(set) var mode: CalendarGridMode
    private(set) var anchor: DayAnchor
    var selection: CalendarGridSelection?
    /// What is in the toolbar's search field.
    var searchText = ""
    var isShowingTasks = false
    /// `⌘F` counts up here, and the field takes the keyboard.
    private(set) var searchRequests = 0
    /// The same for the grid.
    private(set) var gridFocusRequests = 0
    /// Opens the editor on a new event. Set by whoever has the window; without it New Event is disabled.
    var newEvent: (@MainActor () -> Void)?

    let clock: CalendarClock
    /// Called when the user changes the view, so that it can be remembered.
    @ObservationIgnored var modeDidChange: (@MainActor (CalendarGridMode) -> Void)?

    init(clock: CalendarClock, mode: CalendarGridMode = .month, anchor: DayAnchor = .today) {
        self.clock = clock
        self.mode = Self.modes.contains(mode) ? mode : .month
        self.anchor = anchor
    }

    var date: Date { clock.date(of: anchor) }

    /// Nil while nothing is searched.
    var search: CalendarSearchTerms? { CalendarSearchTerms(searchText) }

    func requestSearch() { searchRequests += 1 }
    func focusGrid() { gridFocusRequests += 1 }

    /// Goes to an event that was found, and opens it.
    func reveal(_ hit: CalendarEventHit) {
        show(clock.day(of: hit.entry.event.start))
        selection = .item(hit.id)
    }

    /// Shows a day. Today is kept as "today", so that midnight moves it on.
    func show(_ day: CivilDay) {
        anchor = day == clock.today ? .today : .day(day)
    }

    func show(_ mode: CalendarGridMode) {
        guard mode != self.mode, Self.modes.contains(mode) else { return }
        self.mode = mode
        modeDidChange?(mode)
    }

    func showToday() { anchor = .today }

    /// One page back or on.
    func step(by pages: Int) {
        let page: Calendar.Component =
            switch mode {
            case .day, .compactDay: .day
            case .week: .weekOfYear
            case .month, .list: .month
            case .year, .yearList: .year
            }
        guard let new = clock.calendar.date(byAdding: page, value: pages, to: date) else { return }
        show(clock.day(of: new))
    }

    /// What is on screen, in words: the window's title.
    func title(locale: Locale) -> String {
        let calendar = clock.calendar
        let zone = calendar.timeZone
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: zone)
        switch mode {
        case .day, .compactDay:
            return date.formatted(style.weekday(.wide).day().month(.wide).year())
        case .month, .list:
            return date.formatted(style.month(.wide).year())
        case .year:
            return date.formatted(style.year())
        case .week, .yearList:
            let interval = CalendarGridDates(CalendarGridConfiguration(calendar: calendar))
                .interval(for: mode, containing: date)
            // The interval ends at the midnight after its last day, which is not in it.
            let range = interval.start..<max(interval.start, interval.end.addingTimeInterval(-1))
            let words = Date.IntervalFormatStyle(locale: locale, calendar: calendar, timeZone: zone)
            return range.formatted(
                mode == .week ? words.day().month(.wide).year() : words.month(.wide).year())
        }
    }
}

extension CalendarGridMode {
    var title: String {
        switch self {
        case .day, .compactDay: String(localized: "Day")
        case .week: String(localized: "Week")
        case .month: String(localized: "Month")
        case .year: String(localized: "Year")
        case .list: String(localized: "List")
        case .yearList: String(localized: "List of a Year")
        }
    }
}
