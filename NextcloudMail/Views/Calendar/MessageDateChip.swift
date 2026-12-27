// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The date a message names, and whether the user is free then: one line under the header.
struct MessageDateChip: View {
    let date: FoundDate
    /// Nil until the calendars were asked.
    let clashes: [CalendarClash]?
    let messageId: Int64
    let shell: CalendarShell

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    var body: some View {
        if let clashes {
            HStack(spacing: theme.metrics.spacing.standard) {
                Button {
                    shell.showInAgenda(date.interval, isAllDay: !date.hasTime)
                } label: {
                    HStack(spacing: theme.metrics.spacing.tight) {
                        MailSymbol.calendar.view(size: .small, label: .decorative)
                        // The title in it may be written in the other direction.
                        Text(verbatim: "\(when) · \u{2068}\(availability(clashes))\u{2069}").lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .buttonStyle(.tertiary)
                .help("Show this day in the agenda")
                .accessibilityHint(Text("Shows this day in the agenda"))
                Spacer(minLength: 0)
                if shell.canCreateEvents {
                    Button("Create event") { shell.createEvent(from: messageId) }
                        .buttonStyle(.tertiary)
                        .fixedSize()
                }
            }
        }
    }

    private var when: String {
        let when = shell.when(locale)
        guard !date.hasTime, let end = date.end, end.timeIntervalSince(date.start) > 90_000 else {
            return when.moment(date.start, hasTime: date.hasTime)
        }
        return "\(when.day(date.start)) – \(when.day(end.addingTimeInterval(-1)))"
    }

    private func availability(_ clashes: [CalendarClash]) -> String {
        if date.hasTime { return ClashText.overlaps(clashes) }
        return switch clashes.count {
        case 0: String(localized: "Nothing planned")
        case 1: String(localized: "1 event")
        default: String(localized: "\(clashes.count) events")
        }
    }
}
