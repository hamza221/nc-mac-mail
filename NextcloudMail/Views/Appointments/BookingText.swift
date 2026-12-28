// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailNet
import NCMailSync

/// The words of appointments and proposals, in the user's language and calendar.
nonisolated struct BookingText: Sendable {
    let calendar: Calendar
    let locale: Locale

    static let offline = String(localized: "You are offline. Changes need a connection.")

    /// What to say after a command that did not work. What was typed is still there.
    func failure(_ outcome: CommandOutcome, at now: Date) -> String? {
        guard case .failure(let error) = outcome else { return nil }
        switch error {
        case .rateLimited(let retryAfter?):
            // The server does not say how much of its window has passed, so this is the latest.
            let time = CalendarGridLabels(calendar: calendar, locale: locale)
                .time(now.addingTimeInterval((retryAfter / .seconds(1)).rounded(.up)))
            return String(
                localized: "The server allows only so many changes at a time. It takes the next one by \(time).")
        case .rateLimited:
            return String(localized: "The server allows only so many changes at a time. Try again later.")
        case .transport: return String(localized: "The server could not be reached. Nothing was changed.")
        case .notFound: return String(localized: "It does not exist any more. Somebody may have deleted it elsewhere.")
        case .server(_, let message?): return String(localized: "The server refused it: \(message)")
        default: return String(localized: "The server could not do this. Try again later.")
        }
    }

    // MARK: - Lengths

    /// What the web client offers, in seconds, by length. A month is 30 days and a year 365.
    private static let units: [(seconds: Int, parts: DateComponents)] = {
        var units: [(seconds: Int, parts: DateComponents)] = []
        for minutes in stride(from: 5, through: 55, by: 5) { units.append((minutes * 60, .init(minute: minutes))) }
        for hours in [1, 2, 6] { units.append((hours * 3_600, .init(hour: hours))) }
        for days in [1, 2] { units.append((days * 86_400, .init(day: days))) }
        for weeks in [1, 2, 4, 6] { units.append((weeks * 604_800, .init(weekOfMonth: weeks))) }
        for months in [1, 2, 3, 6, 9] { units.append((months * 2_592_000, .init(month: months))) }
        units.append((31_536_000, .init(year: 1)))
        return units.sorted { $0.seconds < $1.seconds }
    }()

    /// The choices in a range, and the value that is set now where another client chose something
    /// else.
    static func lengths(_ range: ClosedRange<Int>, including current: Int?) -> [Int] {
        var all = units.map(\.seconds).filter(range.contains)
        if let current, current > 0, !all.contains(current) {
            all.append(current)
            all.sort()
        }
        return all
    }

    func length(_ seconds: Int) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        var calendar = calendar
        calendar.locale = locale
        formatter.calendar = calendar
        if let known = Self.units.first(where: { $0.seconds == seconds }) {
            formatter.allowedUnits = [.year, .month, .weekOfMonth, .day, .hour, .minute]
            return formatter.string(from: known.parts) ?? String(seconds)
        }
        formatter.allowedUnits = [.day, .hour, .minute]
        return formatter.string(from: TimeInterval(seconds)) ?? String(seconds)
    }

    /// A whole number typed in any script; nil for anything else.
    static func number(_ text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count < 9 else { return nil }
        return text.reduce(0 as Int?) { sum, character in
            guard let sum, let digit = character.wholeNumberValue, (0...9).contains(digit) else { return nil }
            return sum * 10 + digit
        }
    }
}
