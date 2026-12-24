// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Observation

/// Today, and the user's calendar: first weekday, week numbering and time zone.
///
/// One for the app, so that at midnight or in another time zone every calendar surface changes
/// at the same moment. Everything comes from the system; there is no setting to disagree with.
@MainActor
@Observable
final class CalendarClock {
    private(set) var calendar: Calendar
    private(set) var today: CivilDay

    @ObservationIgnored private let time: () -> Date
    @ObservationIgnored private let system: () -> Calendar
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    /// - Parameters:
    ///   - now, system: the time and the system's calendar; a test passes its own.
    ///   - center: where the system says that one of them changed.
    init(
        now: @escaping () -> Date = { .now }, system: @escaping () -> Calendar = { .current },
        center: NotificationCenter = .default
    ) {
        time = now
        self.system = system
        let calendar = system()
        self.calendar = calendar
        today = CivilDay(now(), in: calendar.timeZone)
        // The day change is also posted on waking after a midnight that was slept through.
        observers = [
            .NSCalendarDayChanged, .NSSystemTimeZoneDidChange, NSLocale.currentLocaleDidChangeNotification,
        ].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    var timeZone: TimeZone { calendar.timeZone }
    /// The moment. Nothing observes it: what has to move with it asks a timeline.
    var now: Date { time() }

    func date(of anchor: DayAnchor) -> Date { day(of: anchor).start(in: timeZone) }

    func day(of anchor: DayAnchor) -> CivilDay {
        switch anchor {
        case .today: today
        case .day(let day): day
        }
    }

    func day(of date: Date) -> CivilDay { CivilDay(date, in: timeZone) }

    private func refresh() {
        // Foundation keeps the zone it read first until it is told to look again.
        NSTimeZone.resetSystemTimeZone()
        let new = system()
        if new != calendar { calendar = new }
        let day = CivilDay(time(), in: new.timeZone)
        if day != today { today = day }
    }
}
