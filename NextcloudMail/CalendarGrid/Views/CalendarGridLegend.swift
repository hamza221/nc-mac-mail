// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// What the event styles mean, for the calendar's settings. The rows are the web client's, plus
/// "proposed", which only this app draws.
struct CalendarGridLegend: View {
    var color = NCRGB(red8: 0, green8: 103, blue8: 158)

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.ncTheme) private var theme

    private struct Row: Identifiable {
        let id: String
        let name: String
        let meaning: String
        var isPast = false
        var style: (inout CalendarGridItem) -> Void = { _ in }
    }

    var body: some View {
        let labels = CalendarGridLabels(calendar: calendar, locale: locale)
        Grid(
            alignment: .leading, horizontalSpacing: theme.metrics.spacing.comfortable,
            verticalSpacing: theme.metrics.spacing.standard
        ) {
            ForEach(Self.rows) { row in
                GridRow {
                    let item = item(row)
                    ZStack(alignment: .leading) {
                        CalendarEventBackground(
                            item: item, isPast: row.isPast, isSelected: false,
                            shape: UnevenRoundedRectangle(
                                topLeadingRadius: theme.metrics.radius.small,
                                bottomLeadingRadius: theme.metrics.radius.small,
                                bottomTrailingRadius: theme.metrics.radius.small,
                                topTrailingRadius: theme.metrics.radius.small))
                        CalendarEventTitle(item: item, title: labels.title(item), isPast: row.isPast)
                            .lineLimit(1)
                            .padding(.leading, CalendarGridMetrics.barWidth + theme.metrics.spacing.tight)
                    }
                    .font(.subheadline)
                    .frame(width: Self.sampleSize.width, height: Self.sampleSize.height)
                    Text(row.meaning).font(.callout)
                }
                // The sample is a drawing of the words beside it.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.meaning)
            }
        }
    }

    private static let sampleSize = CGSize(width: 130, height: 24)

    private func item(_ row: Row) -> CalendarGridItem {
        var item = CalendarGridItem(id: row.id, title: row.name, start: .distantPast, end: .distantPast, color: color)
        row.style(&item)
        return item
    }

    private static let rows: [Row] = [
        Row(
            id: "busy", name: String(localized: "Busy"),
            meaning: String(localized: "Busy: your time is marked as occupied")),
        Row(
            id: "free", name: String(localized: "Free"),
            meaning: String(localized: "Free: your time is still available")
        ) { $0.isFree = true },
        Row(
            id: "tentative", name: String(localized: "Tentative"),
            meaning: String(localized: "Tentative: your participation is uncertain")
        ) { $0.isTentative = true },
        Row(
            id: "invited", name: String(localized: "Invited"),
            meaning: String(localized: "Invited: you have not yet responded to this invitation")
        ) { $0.answer = .needsAction },
        Row(
            id: "proposed", name: String(localized: "Proposed"),
            meaning: String(localized: "Proposed: the invitation in the open message, not in your calendar yet")
        ) { $0.answer = .proposed },
        Row(
            id: "declined", name: String(localized: "Declined"),
            meaning: String(localized: "Declined: you declined this event")
        ) { $0.answer = .declined },
        Row(
            id: "allDeclined", name: String(localized: "All declined"),
            meaning: String(localized: "All declined: all participants declined")
        ) { $0.answer = .allDeclined },
        Row(
            id: "cancelled", name: String(localized: "Cancelled"),
            meaning: String(localized: "Cancelled: the organizer called this event off")
        ) { $0.isCancelled = true },
        Row(
            id: "attendees", name: String(localized: "Attendees"),
            meaning: String(localized: "This event has one or more attendees")
        ) { $0.hasAttendees = true },
        Row(
            id: "task", name: String(localized: "Task"),
            meaning: String(localized: "Task: ticked and struck through once completed")
        ) { $0.kind = .task(isCompleted: false) },
        Row(
            id: "past", name: String(localized: "Past event"),
            meaning: String(localized: "Events that have already ended have a fainter background and lighter text"),
            isPast: true),
    ]
}
