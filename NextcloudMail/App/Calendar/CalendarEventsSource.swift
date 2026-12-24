// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import OSLog
import Observation

/// The events of one calendar surface: the agenda panel's day, or what a full view shows.
///
/// Each surface has its own, because each shows its own range; they share the
/// ``CalendarExpander``. A view passes everything the events depend on to ``show(_:)`` whenever it
/// changes and draws ``snapshot``:
///
/// ```swift
/// CalendarGridView(mode: mode, date: date, items: source.snapshot.items, …)
///     .onChange(of: query, initial: true) { source.show(query) }
///     .onDisappear { source.stop() }
/// ```
///
/// The old snapshot stays until the new one is there, so paging never blinks: the grid draws only
/// what falls in its own days.
@MainActor
@Observable
final class CalendarEventsSource {
    typealias Expand = @Sendable ([CalendarObjectRecord], CalendarEventsQuery) async -> CalendarEventsSnapshot?

    private(set) var snapshot = CalendarEventsSnapshot()

    private let store: MailStore
    @ObservationIgnored private let expand: Expand
    @ObservationIgnored private var query: CalendarEventsQuery?
    /// The rows of the query's interval; nil until they were read.
    @ObservationIgnored private var objects: [CalendarObjectRecord]?
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var expansion: Task<Void, Never>?
    /// Counts the expansions asked for. An answer to any but the last one is dropped.
    @ObservationIgnored private var generation = 0

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    /// - Parameter expand: a test passes one it can hold back.
    init(store: MailStore, expand: @escaping Expand) {
        self.store = store
        self.expand = expand
    }

    convenience init(store: MailStore, expander: CalendarExpander) {
        self.init(store: store) { await expander.snapshot(of: $0, for: $1) }
    }

    func show(_ new: CalendarEventsQuery) {
        guard new != query || observation == nil else { return }
        let isSameRange = new.interval == query?.interval && observation != nil
        query = new
        if isSameRange {
            update()
        } else {
            observe(new.interval)
        }
    }

    /// Nothing is watching any more. The snapshot stays, for a surface that comes back.
    func stop() {
        observation?.cancel()
        observation = nil
        expansion?.cancel()
        expansion = nil
        generation += 1
    }

    private func observe(_ interval: DateInterval) {
        observation?.cancel()
        // An answer for the range before this one must not arrive any more.
        expansion?.cancel()
        generation += 1
        objects = nil
        let range = Int64(interval.start.timeIntervalSince1970)..<Int64(interval.end.timeIntervalSince1970.rounded(.up))
        observation = Task { [weak self, store] in
            do {
                for try await rows in store.observeCalendarObjects(overlapping: range) {
                    self?.objects = rows
                    self?.update()
                }
            } catch {
                Self.logger.error("event observation stopped: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func update() {
        guard let objects, let query else { return }
        expansion?.cancel()
        generation += 1
        let current = generation
        expansion = Task { [weak self, expand] in
            guard let new = await expand(objects, query), let self, current == generation else { return }
            if new != snapshot { snapshot = new }
        }
    }
}
