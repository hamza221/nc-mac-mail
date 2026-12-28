// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Observation

/// The calendar's share of Spotlight and the widgets. Both show the events of shown calendars of
/// signed-in logins, so both start over when those change.
extension SystemIntegration {
    /// How far around today Spotlight finds events.
    private static let spotlightReach: TimeInterval = 366 * 86_400
    /// The web dashboard's two weeks.
    private static let widgetReach = 14

    static func feedSpotlightEvents(
        store: MailStore, access: SignedInCalendars, indexer: SpotlightIndexer
    ) -> Task<Void, Never> {
        Task {
            var current: Task<Void, Never>?
            var last: Set<Int64>?
            for await shown in Observations({ access.shownCalendars }) {
                // A login's colours and addresses change here as well, and say nothing to Spotlight.
                guard let shown, shown != last else { continue }
                last = shown
                current?.cancel()
                let range = range(from: .now.addingTimeInterval(-spotlightReach), to: .now + spotlightReach)
                current = Task.detached {
                    for await objects in throttled(store.observeCalendarObjects(overlapping: range)) {
                        await indexer.updateEvents(objects.filter { shown.contains($0.calendarId) })
                        try? await Task.sleep(for: throttle)
                    }
                }
            }
            current?.cancel()
        }
    }

    static func feedWidgetEvents(
        store: MailStore, access: SignedInCalendars, shell: CalendarShell, writer: WidgetSnapshotWriter
    ) -> Task<Void, Never> {
        let (clock, expander) = (shell.clock, shell.expander)
        return Task {
            var current: Task<Void, Never>?
            var last: (query: CalendarEventsQuery, zone: String?)?
            for await (query, zone) in Observations({
                (access.logins.map { widgetQuery(clock: clock, logins: $0) }, clock.fixedZone?.identifier)
            }) {
                guard let query, query != last?.query || zone != last?.zone else { continue }
                last = (query, zone)
                current?.cancel()
                let range = range(from: query.interval.start, to: query.interval.end)
                current = Task.detached {
                    for await objects in throttled(store.observeCalendarObjects(overlapping: range)) {
                        guard let snapshot = await expander.snapshot(of: objects, for: query) else { continue }
                        await writer.update(
                            events: widgetEvents(snapshot, now: .now, timeZone: query.timeZone), fixedZone: zone)
                        try? await Task.sleep(for: throttle)
                    }
                }
            }
            current?.cancel()
        }
    }

    /// From the start of today, so that the query changes once a day and not every second.
    static func widgetQuery(clock: CalendarClock, logins: [CalendarLogin]) -> CalendarEventsQuery {
        let start = clock.today.start(in: clock.timeZone)
        let end = clock.calendar.date(byAdding: .day, value: widgetReach, to: start) ?? start
        return CalendarEventsQuery(
            interval: DateInterval(start: start, end: end), timeZone: clock.timeZone, logins: logins,
            options: CalendarDisplayOptions(showsDeclined: false, showsTasks: false))
    }

    nonisolated static func widgetEvents(
        _ snapshot: CalendarEventsSnapshot, now: Date, timeZone: TimeZone
    ) -> [WidgetSnapshot.Event] {
        snapshot.entries.values.filter { $0.event.end > now }
            .sorted {
                ($0.event.start, $0.event.details.title, $0.id) < ($1.event.start, $1.event.details.title, $1.id)
            }
            .compactMap { WidgetSnapshot.Event($0, timeZone: timeZone) }
    }

    private static func range(from start: Date, to end: Date) -> Range<Int64> {
        Int64(start.timeIntervalSince1970)..<Int64(end.timeIntervalSince1970.rounded(.up))
    }
}

extension SignedInCalendars {
    /// Nil while the logins are not known.
    var shownCalendars: Set<Int64>? {
        logins.map { Set($0.flatMap(\.calendars).filter(\.isShown).map(\.id)) }
    }
}
