// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// What the calendar has at the time of an invitation, in one line.
nonisolated enum ClashText {
    /// More titles than this are a number.
    private static let named = 2

    /// "Overlaps “Supplier meeting” and 2 more".
    static func overlaps(_ clashes: [CalendarClash]) -> String {
        let titles = clashes.prefix(named).map { "“\($0.title)”" }
        let rest = clashes.count - titles.count
        guard let first = titles.first else { return String(localized: "You are free") }
        switch (titles.count, rest) {
        case (1, _): return String(localized: "Overlaps \(first)")
        case (_, 0): return String(localized: "Overlaps \(first) and \(titles[1])")
        default: return String(localized: "Overlaps \(first), \(titles[1]) and \(rest) more")
        }
    }

    /// For the dates of a series, in the order of `dates`.
    static func overlaps(_ clashes: [[CalendarClash]], on dates: [Date], when: EventWhen) -> String {
        let taken = zip(dates, clashes).filter { !$0.1.isEmpty }
        guard let first = taken.first, let clash = first.1.first else {
            return String(localized: "You are free on the next \(clashes.count) dates")
        }
        let day = when.day(first.0)
        return taken.count == 1
            ? String(localized: "1 of the next \(clashes.count) dates overlaps “\(clash.title)”, on \(day)")
            : String(
                localized:
                    "\(taken.count) of the next \(clashes.count) dates overlap, first “\(clash.title)” on \(day)")
    }
}

/// A warning sign and words, or the words alone when there is nothing in the way.
struct ClashLine: View {
    let text: String
    let isClash: Bool

    @Environment(\.ncTheme) private var theme

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            if isClash {
                MailSymbol.warning.view(size: .small, label: .decorative)
                    .foregroundStyle(theme.colors.warning.element)
            } else {
                MailSymbol.checkmark.view(size: .small, label: .decorative)
                    .foregroundStyle(theme.colors.success.element)
            }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}
