// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailSync

/// Whether somebody can come at a certain time.
nonisolated enum Attendance: Hashable, Sendable {
    /// The server knows them and has nothing then.
    case free
    /// Said maybe to something, or did not answer it.
    case tentative
    case busy
    /// Away, or outside the hours they told the server.
    case away
    /// The server does not know them, or cannot be asked. Never the same as free.
    case unknown
    /// The question is on its way.
    case asking

    var isInTheWay: Bool { self == .busy || self == .away || self == .tentative }
}

/// Reading busy times: who can come, and when everybody can
/// ([ADR-0226](../../../../docs/decisions/0226-the-events-own-time-is-not-busy.md),
/// [ADR-0227](../../../../docs/decisions/0227-suggested-times-stay-in-the-day.md)).
nonisolated struct MeetingTimes: Hashable, Sendable {
    /// What is known, by lowercased address. Nobody without an answer is in here.
    var busy: [String: BusyTimes] = [:]
    /// When the event itself is in everybody's calendar already. A proposal is there at each of its times.
    /// Earliest first.
    var ownTimes: [DateInterval] = []

    /// The stretches of one person, without the event itself. Nil: not known.
    func periods(of address: String) -> [BusyTimes.Period]? {
        busy[address.lowercased()]?.periods.filter { !isOwn($0) }
    }

    /// Exactly one of the own times, or several that touch: the server makes one stretch of those.
    private func isOwn(_ period: BusyTimes.Period) -> Bool {
        var reached: Date?
        for time in ownTimes where time.start >= period.start && time.end <= period.end {
            guard time.start <= reached ?? period.start else { return false }
            reached = max(reached ?? time.end, time.end)
        }
        return reached == period.end
    }

    /// Nil: not known.
    func attendance(of address: String, at time: DateInterval) -> Attendance? {
        guard let periods = periods(of: address) else { return nil }
        let kinds = periods.filter { Self.overlaps($0, time) }.map(\.kind)
        if kinds.contains(.busy) { return .busy }
        if kinds.contains(.unavailable) { return .away }
        return kinds.contains(.tentative) ? .tentative : .free
    }

    /// Ending when the other begins is no overlap. An event without a length is in the way of nobody but
    /// those who are busy at that very moment.
    private static func overlaps(_ period: BusyTimes.Period, _ time: DateInterval) -> Bool {
        if time.duration == 0 { return period.start <= time.start && time.start < period.end }
        return period.start < time.end && period.end > time.start
    }

    // MARK: - Suggestions

    /// The hours a meeting is suggested in, on the user's clock.
    static let hours = 8..<20
    private static let days = 8

    /// Times like `time` when everybody who is known is free, earliest first.
    ///
    /// Tried are the event's own time, the same time on the next days, and whenever somebody becomes free
    /// after it.
    /// A weekend is suggested only to an event that is on one.
    ///
    /// - Parameter interval: what was asked about. Nothing is known after it.
    func suggestions(
        for time: DateInterval, isAllDay: Bool, of addresses: [String], within interval: DateInterval, now: Date,
        calendar: Calendar, limit: Int
    ) -> [DateInterval] {
        let known = addresses.compactMap(periods)
        guard !known.isEmpty else { return [] }
        let blocks = known.joined().map { DateInterval(start: $0.start, end: $0.end) }.sorted { $0.start < $1.start }
        let first = calendar.startOfDay(for: time.start)
        let isOnWeekend = calendar.isDateInWeekend(time.start)
        guard let last = calendar.date(byAdding: .day, value: Self.days, to: first) else { return [] }

        // The same reading of the clock every day, whatever the length of the day before.
        func later(_ days: Int) -> DateInterval? {
            guard let start = calendar.date(byAdding: .day, value: days, to: time.start),
                let end = calendar.date(byAdding: .day, value: days, to: time.end)
            else { return nil }
            return DateInterval(start: start, end: max(start, end))
        }
        var candidates = (0..<Self.days).compactMap(later)
        if !isAllDay {
            // Something over several days has no other time of day to try.
            guard calendar.isDate(time.start, inSameDayAs: max(time.start, time.end.addingTimeInterval(-1))) else {
                return []
            }
            candidates += blocks.map { DateInterval(start: Self.nextQuarter($0.end), duration: time.duration) }
        }
        let usual = Self.minutes(of: time, calendar)
        let allowed =
            min(Self.hours.lowerBound * 60, usual.lowerBound)...max(Self.hours.upperBound * 60, usual.upperBound)
        func suits(_ candidate: DateInterval) -> Bool {
            guard candidate.start >= max(now, time.start), candidate.start < last, candidate.end <= interval.end,
                candidate.start >= interval.start, isOnWeekend || !calendar.isDateInWeekend(candidate.start)
            else { return false }
            if !isAllDay {
                let minutes = Self.minutes(of: candidate, calendar)
                guard allowed.contains(minutes.lowerBound), allowed.contains(minutes.upperBound) else { return false }
            }
            return !blocks.contains { $0.start < candidate.end && $0.end > candidate.start }
        }
        var found: [DateInterval] = []
        for candidate in candidates.sorted(by: { $0.start < $1.start })
        where found.count < limit && candidate.start != found.last?.start && suits(candidate) {
            found.append(candidate)
        }
        return found
    }

    /// From midnight of the first day, so that a meeting over midnight ends after 24:00.
    private static func minutes(of time: DateInterval, _ calendar: Calendar) -> ClosedRange<Int> {
        let start = calendar.component(.hour, from: time.start) * 60 + calendar.component(.minute, from: time.start)
        return start...(start + Int(time.duration / 60))
    }

    private static func nextQuarter(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 900).rounded(.up) * 900)
    }
}

extension PersonAbsence {
    /// Whether an event is on one of the days somebody is away. The days are theirs, wherever they are, so
    /// the clock of the reader decides, as for an all-day event.
    nonisolated func covers(_ time: DateInterval, calendar: Calendar) -> Bool {
        guard let first = day(firstDay, calendar), let last = day(lastDay, calendar),
            let after = calendar.date(byAdding: .day, value: 1, to: last)
        else { return false }
        return time.start < after && time.end > first
    }

    nonisolated func day(_ text: String, _ calendar: Calendar) -> Date? {
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
