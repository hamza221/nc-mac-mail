// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Observation

/// Whose times are asked for, and which days of them.
nonisolated struct AttendeeTimesQuery: Hashable, Sendable {
    var addresses: [String]
    var interval: DateInterval
    var loginId: Int64
    var sessionId: String
    var isOffline: Bool

    /// The week of a day and the eight days after it, so that times can be suggested from its last day
    /// on, and moving an event within the week asks nothing new.
    static func interval(around time: DateInterval, calendar: Calendar) -> DateInterval {
        let week = calendar.dateInterval(of: .weekOfYear, for: time.start) ?? time
        let end = calendar.date(byAdding: .day, value: 8, to: max(week.end, time.end)) ?? time.end
        return DateInterval(start: week.start, end: end)
    }
}

/// The free and busy times of the people of an event or a proposal, read from the rows ``SchedulingSync`` writes.
@MainActor
@Observable
final class AttendeeTimes {
    private(set) var times = MeetingTimes()
    private(set) var details: [String: PersonDetails] = [:]
    /// Whoever the server said something about, "I do not know them" included.
    private(set) var answered: Set<String> = []
    private(set) var query: AttendeeTimesQuery?

    @ObservationIgnored private let services: any PeopleServices

    init(services: any PeopleServices) { self.services = services }

    func attendance(of address: String, at time: DateInterval) -> Attendance {
        let address = address.lowercased()
        guard let query, query.interval.start <= time.start, query.interval.end >= time.end else {
            return services.isOffline() ? .unknown : .asking
        }
        if let known = times.attendance(of: address, at: time) { return known }
        return answered.contains(address) || query.isOffline ? .unknown : .asking
    }

    /// Who is away on a day of the event.
    func absence(of address: String, at time: DateInterval, calendar: Calendar) -> PersonAbsence? {
        details[address.lowercased()]?.absence.flatMap { $0.covers(time, calendar: calendar) ? $0 : nil }
    }

    /// Asks and follows the answers until the task is cancelled.
    func follow(_ query: AttendeeTimesQuery, ownTimes: [DateInterval], wantsDetails: Bool) async {
        let isSameRange = self.query.map { $0.interval == query.interval && $0.loginId == query.loginId } ?? false
        self.query = query
        times.ownTimes = ownTimes
        if !isSameRange { (times.busy, answered) = ([:], []) }
        guard !query.addresses.isEmpty else { return }
        if let scheduling = services.scheduling(query.sessionId) {
            await scheduling.requestBusyTimes(of: query.addresses, in: query.interval)
            if wantsDetails { await scheduling.requestDetails(of: query.addresses) }
        }
        async let details: Void = followDetails(query, isWanted: wantsDetails)
        let keys = query.addresses.map { SchedulingKey.busy($0, in: query.interval) }
        let owner = Dictionary(zip(keys, query.addresses)) { first, _ in first }
        await observe(.busyTimes, keys, query) { [self] rows in
            var busy: [String: BusyTimes] = [:]
            var answered: Set<String> = []
            for row in rows {
                guard let address = owner[row.key] else { continue }
                answered.insert(address)
                if let value = SchedulingAnswer<BusyTimes>(row).value { busy[address] = value }
            }
            if times.busy != busy { times.busy = busy }
            if self.answered != answered { self.answered = answered }
        }
        await details
    }

    private func followDetails(_ query: AttendeeTimesQuery, isWanted: Bool) async {
        guard isWanted else { return }
        await observe(.personDetails, query.addresses, query) { [self] rows in
            let found = Dictionary(
                rows.compactMap { row in SchedulingAnswer<PersonDetails>(row).value.map { (row.key, $0) } }
            ) { first, _ in first }
            if details != found { details = found }
        }
    }

    private func observe(
        _ kind: SchedulingKind, _ keys: [String], _ query: AttendeeTimesQuery,
        _ apply: ([ServerResultRecord]) -> Void
    ) async {
        do {
            for try await rows in services.store.observeServerResults(kind: kind.rawValue, keys: keys) {
                apply(rows.filter { $0.loginId == query.loginId })
            }
        } catch {
            EventEditorModel.logger.error(
                "free times are not followed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}
