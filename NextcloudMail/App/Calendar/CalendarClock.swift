// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Observation

/// Today, and the user's calendar: first weekday, week numbering and time zone.
///
/// One for the app, so that at midnight or in another time zone every calendar surface changes
/// at the same moment. Everything comes from the system, except the zone when the user has chosen one
/// ([ADR-0241](../../../docs/decisions/0241-the-chosen-time-zone-is-the-whole-calendars.md)).
@MainActor
@Observable
final class CalendarClock {
    private(set) var calendar: Calendar
    private(set) var today: CivilDay
    /// The zone the user chose. Nil: the system's, wherever it goes.
    private(set) var fixedZone: TimeZone?

    @ObservationIgnored private let time: () -> Date
    @ObservationIgnored private let system: () -> Calendar
    @ObservationIgnored private let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    /// Waits for the next midnight of ``fixedZone``.
    @ObservationIgnored private var midnight: Task<Void, Never>?

    /// - Parameters:
    ///   - now, system: the time and the system's calendar; a test passes its own.
    ///   - center: where the system says that one of them changed.
    ///   - pause: how it waits for midnight in a chosen zone.
    init(
        now: @escaping () -> Date = { .now }, system: @escaping () -> Calendar = { .current },
        center: NotificationCenter = .default,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.pause = pause
        time = now
        self.system = system
        let calendar = system()
        self.calendar = calendar
        today = CivilDay(now(), in: calendar.timeZone)
        // The day change is also posted on waking after a midnight that was slept through.
        observers = [
            .NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
            NSLocale.currentLocaleDidChangeNotification,
        ].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    deinit { midnight?.cancel() }

    var timeZone: TimeZone { calendar.timeZone }
    /// The Mac's own, whatever was chosen.
    var systemTimeZone: TimeZone { system().timeZone }

    /// - Parameter zone: nil goes back to the system's.
    func setZone(_ zone: TimeZone?) {
        guard zone != fixedZone else { return }
        fixedZone = zone
        refresh()
    }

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
        var new = system()
        if let fixedZone { new.timeZone = fixedZone }
        if new != calendar { calendar = new }
        let day = CivilDay(time(), in: new.timeZone)
        if day != today { today = day }
        waitForMidnight()
    }

    /// The system announces its own midnight, and that is another moment than the chosen zone's.
    private func waitForMidnight() {
        midnight?.cancel()
        midnight = nil
        guard fixedZone != nil else { return }
        let now = time()
        guard let end = calendar.dateInterval(of: .day, for: now)?.end else { return }
        // Never nothing: a clock that runs a little behind this wait must not make it spin.
        let wait = max(1, end.timeIntervalSince(now))
        midnight = Task { [weak self, pause] in
            guard (try? await pause(.seconds(wait))) != nil, !Task.isCancelled else { return }
            self?.refresh()
        }
    }
}
