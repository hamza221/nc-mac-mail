// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The year view: twelve small months, with marks under the days that have events.
struct YearGridView: View {
    /// The first instant of each month.
    let months: [Date]
    let items: [CalendarGridItem]
    let context: CalendarGridContext

    @State private var contentWidth: CGFloat?
    @Environment(\.ncTheme) private var theme

    var body: some View {
        GeometryReader { proxy in
            let width = min(contentWidth ?? proxy.size.width, proxy.size.width)
            let marks = YearMarks(items: items, months: months, calendar: context.calendar)
            let layout = YearLayout(
                months: months, dates: context.dates, width: width, available: proxy.size.height,
                spacing: theme.metrics.spacing.loose, showsWeekNumbers: context.configuration.showsWeekNumbers)
            ScrollView(.vertical) {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(layout.surface.months.enumerated()), id: \.element.start) { _, month in
                        YearMonthView(month: month, layout: layout, marks: marks, context: context)
                            .frame(
                                width: month.frame.width + layout.gutter,
                                height: month.frame.height + YearLayout.titleHeight, alignment: .topLeading
                            )
                            .offset(x: month.frame.minX - layout.gutter, y: month.frame.minY - YearLayout.titleHeight)
                    }
                }
                .frame(width: width, height: layout.height, alignment: .topLeading)
                .modifier(
                    CalendarGridPointer(
                        context: context, width: width, surface: { layout.surface }, opensDays: true)
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    contentWidth = $0
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Where the twelve months go. Pure, because the pointer needs the same numbers as the drawing.
nonisolated struct YearLayout: Sendable {
    /// The month's name and the weekday letters.
    static let titleHeight: CGFloat = 44

    let surface: YearSurface
    let height: CGFloat
    /// Week numbers, before each month.
    let gutter: CGFloat

    init(
        months: [Date], dates: CalendarGridDates, width: CGFloat, available: CGFloat, spacing: CGFloat,
        showsWeekNumbers: Bool
    ) {
        let minimum = CalendarGridMetrics.minimumYearMonth
        let columns = min(
            max(1, Int((width - spacing) / (minimum.width + spacing))), CalendarGridMetrics.maximumYearColumns)
        let rows = (months.count + columns - 1) / columns
        let cell = CGSize(
            width: (width - spacing) / CGFloat(columns) - spacing,
            height: max(minimum.height, (available - spacing) / CGFloat(max(1, rows)) - spacing))
        let gutter = showsWeekNumbers ? CalendarGridMetrics.weekNumberGutter : 0
        self.gutter = gutter
        height = spacing + CGFloat(rows) * (cell.height + spacing)
        surface = YearSurface(
            months: months.enumerated().map { index, month in
                YearSurface.Month(
                    start: month, days: Self.days(ofMonth: month, calendar: dates.calendar),
                    frame: CGRect(
                        x: spacing + CGFloat(index % columns) * (cell.width + spacing) + gutter,
                        y: spacing + CGFloat(index / columns) * (cell.height + spacing) + Self.titleHeight,
                        width: max(1, cell.width - gutter), height: cell.height - Self.titleHeight))
            })
    }

    private static func days(ofMonth month: Date, calendar: Calendar) -> [CalendarGridDay?] {
        let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        let weekday = calendar.component(.weekday, from: month)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        var days: [CalendarGridDay?] = Array(repeating: nil, count: leading)
        var date = month
        for _ in 0..<count {
            let day = CalendarGridDay(containing: date, calendar: calendar)
            days.append(day)
            date = day.end
        }
        days += Array(repeating: nil, count: max(0, YearSurface.rows * YearSurface.columns - days.count))
        return days
    }
}

/// What each day of a year is marked with.
///
/// One pass over the events: asking every day for its events would be 365 passes.
nonisolated struct YearMarks: Sendable {
    static let maximum = 3

    struct Day: Hashable, Sendable {
        /// The first events of the day, in reading order.
        var marks: [CalendarGridItem] = []
        var count = 0
    }

    private var days: [Date: Day] = [:]

    init(items: [CalendarGridItem], months: [Date], calendar: Calendar) {
        guard let first = months.first, let last = months.last,
            let end = calendar.date(byAdding: .month, value: 1, to: last)
        else { return }
        for item in CalendarGridOrder.items(items, in: DateInterval(start: first, end: end), calendar: calendar) {
            var day = CalendarGridDay(containing: max(item.start, first), calendar: calendar)
            while day.start < end, day.intersects(item.start, item.end) {
                days[day.start, default: Day()].count += 1
                if days[day.start, default: Day()].marks.count < Self.maximum {
                    days[day.start, default: Day()].marks.append(item)
                }
                day = CalendarGridDay(containing: day.end, calendar: calendar)
            }
        }
    }

    subscript(_ day: CalendarGridDay) -> Day { days[day.start] ?? Day() }
}

private struct YearMonthView: View {
    let month: YearSurface.Month
    let layout: YearLayout
    let marks: YearMarks
    let context: CalendarGridContext

    @Environment(\.ncTheme) private var theme

    var body: some View {
        let cell = CGSize(
            width: month.frame.width / CGFloat(YearSurface.columns),
            height: month.frame.height / CGFloat(YearSurface.rows))
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                Text(context.labels.monthName(month.start))
                    .font(.headline)
                    .padding(.leading, theme.metrics.spacing.tight)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 0) {
                    ForEach(0..<YearSurface.columns, id: \.self) { column in
                        Text(weekday(column))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: cell.width)
                    }
                }
                .accessibilityHidden(true)
            }
            .offset(x: layout.gutter)
            if layout.gutter > 0 { weekNumbers(cell: cell) }
            ForEach(Array(month.days.enumerated()), id: \.offset) { index, day in
                if let day {
                    YearDayView(
                        day: day, marks: marks[day], isToday: day.contains(context.now), labels: context.labels,
                        now: context.now, isHighlighted: isHighlighted(day), interaction: context.interaction
                    )
                    .equatable()
                    .frame(width: cell.width, height: cell.height)
                    .offset(
                        x: layout.gutter + CGFloat(index % YearSurface.columns) * cell.width,
                        y: YearLayout.titleHeight + CGFloat(index / YearSurface.columns) * cell.height)
                }
            }
            YearDragHighlight(month: month, cell: cell, context: context)
                .offset(x: layout.gutter, y: YearLayout.titleHeight)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(context.labels.monthName(month.start))
    }

    private func weekNumbers(cell: CGSize) -> some View {
        ForEach(0..<YearSurface.rows, id: \.self) { row in
            let days = month.days[(row * YearSurface.columns)..<((row + 1) * YearSurface.columns)]
            if let first = days.compactMap(\.self).first {
                CalendarWeekNumberButton(day: first.start, context: context)
                    .frame(width: layout.gutter, height: cell.height)
                    .offset(y: YearLayout.titleHeight + CGFloat(row) * cell.height)
            }
        }
    }

    /// The first full row names every column.
    private func weekday(_ column: Int) -> String {
        month.days[YearSurface.columns + column].map { context.labels.weekdayInitial($0.start) } ?? ""
    }

    private func isHighlighted(_ day: CalendarGridDay) -> Bool {
        guard let range = context.selectedRange else { return false }
        return day.intersects(range.start, range.end)
    }
}

/// The days a drag or drop covers. Apart from the days, so they are not drawn again as it moves.
private struct YearDragHighlight: View {
    let month: YearSurface.Month
    let cell: CGSize
    let context: CalendarGridContext

    var body: some View {
        if let range = context.interaction.drag?.range(context.editor) ?? context.interaction.dropRange {
            ForEach(Array(month.days.enumerated()), id: \.offset) { index, day in
                if let day, day.intersects(range.start, range.end) {
                    CalendarRangeHighlight(text: nil)
                        .frame(width: cell.width, height: cell.height)
                        .offset(
                            x: CGFloat(index % YearSurface.columns) * cell.width,
                            y: CGFloat(index / YearSurface.columns) * cell.height)
                }
            }
        }
    }
}

private struct YearDayView: View, Equatable {
    let day: CalendarGridDay
    let marks: YearMarks.Day
    let isToday: Bool
    let labels: CalendarGridLabels
    let now: Date
    let isHighlighted: Bool
    let interaction: CalendarGridInteraction

    @Environment(\.ncTheme) private var theme

    /// Without `now`, which only matters to a day through `isToday`.
    nonisolated static func == (first: Self, second: Self) -> Bool {
        first.day == second.day && first.marks == second.marks && first.isToday == second.isToday
            && first.labels == second.labels && first.isHighlighted == second.isHighlighted
    }

    var body: some View {
        VStack(spacing: theme.metrics.spacing.hairline) {
            CalendarDayNumber(text: labels.dayNumber(day.start), isToday: isToday)
                .font(.subheadline)
            HStack(spacing: theme.metrics.spacing.hairline) {
                ForEach(marks.marks) { item in
                    mark(item)
                }
            }
            .frame(height: Self.markSize)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if isHighlighted { CalendarRangeHighlight(text: nil) }
        }
        .help(marks.count == 0 ? "" : labels.events(marks.count))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(labels.spokenDay(day, now: now, eventCount: marks.count))
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { interaction.send(.showDay(day.start)) }
    }

    private static let markSize: CGFloat = 5

    @ViewBuilder private func mark(_ item: CalendarGridItem) -> some View {
        let ink = CalendarEventInk(color: item.color)
        if item.isOutlined || item.isFree {
            Circle().strokeBorder(ink, lineWidth: 1).frame(width: Self.markSize, height: Self.markSize)
        } else {
            Circle().fill(ink).frame(width: Self.markSize, height: Self.markSize)
        }
    }
}
