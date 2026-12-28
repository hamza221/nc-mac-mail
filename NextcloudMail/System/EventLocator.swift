// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore

/// Finds the occurrence a link means.
nonisolated enum EventLocator {
    enum Wanted: Sendable, Equatable {
        case next
        case recurrence(String)
        /// The web's way to name one: its original start.
        case start(Date)
    }

    struct Found: Equatable, Sendable {
        var recurrenceID: ICalRecurrenceID
        var start: Date
    }

    /// - Returns: nil when nothing of the object ever happens, or it cannot be read. A certain
    ///   occurrence that was deleted falls back to the next one.
    static func find(_ wanted: Wanted, in object: CalendarObjectRecord, now: Date, timeZone: TimeZone) -> Found? {
        guard let calendar = try? ICalendar.parse(object.ics) else { return nil }
        func occurrences(_ from: Date, _ to: Date) -> [ICalOccurrence] {
            guard from < to else { return [] }
            return calendar.occurrences(in: from..<to, displayZone: timeZone).occurrences
        }
        let year: TimeInterval = 366 * 86_400
        let first = Date(timeIntervalSince1970: TimeInterval(object.firstStart ?? 0)).addingTimeInterval(-86_400)
        let names = names(of: wanted)
        if !names.isEmpty {
            // Near where it was first, then anywhere: it may have been moved.
            let near = names.lazy.compactMap(day).first ?? now
            let found =
                occurrences(near.addingTimeInterval(-2 * 86_400), near.addingTimeInterval(2 * 86_400))
                .first { names.contains($0.recurrenceID.rawValue) }
                ?? occurrences(max(first, near.addingTimeInterval(-year)), near.addingTimeInterval(year))
                .first { names.contains($0.recurrenceID.rawValue) }
            if let found { return Found(recurrenceID: found.recurrenceID, start: found.start) }
        }
        let next = occurrences(now, now.addingTimeInterval(5 * year)).first { $0.end > now || $0.start >= now }
        let last = { () -> ICalOccurrence? in
            let end = object.lastEnd.map { Date(timeIntervalSince1970: TimeInterval($0) + 2 * 86_400) } ?? now
            return occurrences(max(first, end.addingTimeInterval(-year)), end).last ?? occurrences(first, end).last
        }
        return (next ?? last()).map { Found(recurrenceID: $0.recurrenceID, start: $0.start) }
    }

    /// The ways the wanted occurrence can be spelled. A start is an instant, a day or a floating
    /// time, and only the event says which.
    private static func names(of wanted: Wanted) -> [String] {
        switch wanted {
        case .next: return []
        case .recurrence(let name): return [name]
        case .start(let date):
            let instant = ICalDateTime.utc(date).raw
            return [instant, String(instant.dropLast()), String(instant.prefix(8))]
        }
    }

    /// The day in a recurrence id. The zone does not matter to look around it.
    private static func day(_ name: String) -> Date? {
        let digits = name.prefix(8)
        guard digits.count == 8, let number = Int(digits) else { return nil }
        return CivilDay(year: number / 10_000, month: number / 100 % 100, day: number % 100).start(in: .gmt)
    }
}
