// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// A month to pick a day in: in the agenda panel and above the calendar list.
///
/// It turns pages on its own and follows the selected day when that moves to another month.
struct MiniMonth: View {
    let selected: CivilDay
    let clock: CalendarClock
    let onPick: (CivilDay) -> Void

    /// Pages turned away from the selected day's month.
    @State private var page = 0
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    /// Every month has room for six weeks, so that turning a page moves nothing below it.
    private static let weekCount = 6
    private static let rowHeight: CGFloat = 24

    var body: some View {
        let calendar = clock.calendar
        let dates = CalendarGridDates(CalendarGridConfiguration(calendar: calendar))
        let labels = CalendarGridLabels(calendar: calendar, locale: locale)
        let selectedDate = selected.start(in: calendar.timeZone)
        let month = calendar.date(byAdding: .month, value: page, to: selectedDate) ?? selectedDate
        let weeks = dates.monthWeeks(containing: month)
        let first = dates.interval(for: .list, containing: month)
        VStack(spacing: theme.metrics.spacing.hairline) {
            HStack {
                pageButton(.previousPage, String(localized: "Previous month"), by: -1)
                Text(title(month, calendar)).font(.headline).frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                pageButton(.nextPage, String(localized: "Next month"), by: 1)
            }
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(weeks.first ?? []) { day in
                        Text(labels.weekdayInitial(day.start))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
                    }
                }
                .accessibilityHidden(true)
                ForEach(weeks, id: \.first?.id) { week in
                    GridRow {
                        ForEach(week) { day in
                            dayButton(day, labels: labels, isInMonth: day.start >= first.start && day.start < first.end)
                        }
                    }
                }
            }
            .frame(height: Self.rowHeight * CGFloat(Self.weekCount + 1), alignment: .top)
        }
        .onChange(of: selected) { page = 0 }
    }

    private func title(_ month: Date, _ calendar: Calendar) -> String {
        month.formatted(
            Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.wide).year())
    }

    private func pageButton(_ symbol: MailSymbol, _ label: String, by step: Int) -> some View {
        Button {
            page += step
        } label: {
            symbol.view(size: .small, label: .content(label))
        }
        .buttonStyle(.borderless)
        .help(Text(verbatim: label))
    }

    private func dayButton(_ day: CalendarGridDay, labels: CalendarGridLabels, isInMonth: Bool) -> some View {
        let civil = clock.day(of: day.start)
        let isSelected = civil == selected
        return Button {
            onPick(civil)
        } label: {
            CalendarDayNumber(text: labels.dayNumber(day.start), isToday: civil == clock.today, isDimmed: !isInMonth)
                .font(.callout)
                .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: theme.metrics.radius.small)
                            .strokeBorder(theme.colors.primary, lineWidth: 2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(labels.listDay(day.start))
        .accessibilityValue(civil == clock.today ? Text("Today") : Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
