// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The bars and lines of one row of days, with "+N more" where they do not fit.
struct DayRowBars: View {
    let layout: DayRowLayout
    let days: [CalendarGridDay]
    let dayWidth: CGFloat
    let context: CalendarGridContext
    /// Reading priority of the row's first day: a week of a month interleaves day numbers and
    /// events, so that VoiceOver finishes a day before the next one.
    var isGroupedByDay = false

    var body: some View {
        ForEach(layout.visible) { bar in
            let width = CGFloat(bar.lastDay - bar.firstDay + 1) * dayWidth
            DayRowEventView(
                placement: bar, width: width - Self.gap, isPast: context.isPast(bar.item),
                isSelected: context.isSelected(bar.item), labels: context.labels, interaction: context.interaction
            )
            .equatable()
            .accessibilitySortPriority(isGroupedByDay ? Self.priority(day: bar.firstDay, lane: bar.lane + 1) : 0)
            .offset(x: CGFloat(bar.firstDay) * dayWidth + 1, y: CGFloat(bar.lane) * CalendarGridMetrics.laneHeight)
        }
        ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
            if layout.hiddenCounts[index] > 0 {
                CalendarMoreButton(
                    count: layout.hiddenCounts[index], day: day, items: layout.items(onDay: index), context: context
                )
                .frame(width: dayWidth - Self.gap, height: CalendarGridMetrics.laneHeight)
                .accessibilitySortPriority(isGroupedByDay ? Self.priority(day: index, lane: layout.laneCount) : 0)
                .offset(
                    x: CGFloat(index) * dayWidth + 1,
                    y: CGFloat(max(0, layout.laneCount - 1)) * CalendarGridMetrics.laneHeight)
            }
        }
    }

    /// Higher is read first.
    static func priority(day: Int, lane: Int) -> Double { Double(-day * 1_000 - lane) }

    /// Between bars that meet at midnight.
    private static let gap: CGFloat = 3
}

/// A range of whole days in one row.
struct DayRowRange: View {
    let range: CalendarGridRange
    let days: [CalendarGridDay]
    let dayWidth: CGFloat
    let height: CGFloat

    var body: some View {
        if let first = days.firstIndex(where: { $0.intersects(range.start, range.end) }),
            let last = days.lastIndex(where: { $0.intersects(range.start, range.end) })
        {
            CalendarRangeHighlight(text: nil)
                .frame(width: CGFloat(last - first + 1) * dayWidth, height: height)
                .offset(x: CGFloat(first) * dayWidth)
        }
    }
}

/// What the drag or drop in progress would do, in one row of days.
struct DayRowDragPreview: View {
    let days: [CalendarGridDay]
    let dayWidth: CGFloat
    /// The all-day area shows only what ends up there; a month shows timed events too.
    let isAllDayArea: Bool
    /// The cell, for a new event or a drop. Nil: the row is as high as its container.
    var height: CGFloat?
    let context: CalendarGridContext

    var body: some View {
        if let drag = context.interaction.drag {
            let range = drag.range(context.editor)
            if let item = drag.item {
                let moved = item.placed(at: range)
                if !isAllDayArea || !TimeGridLayout.isOnTimeAxis(moved) {
                    let layout = DayRowLayout(items: [moved], days: days, maximumLanes: nil)
                    ForEach(layout.visible) { bar in
                        DayRowEventView(
                            placement: bar, width: CGFloat(bar.lastDay - bar.firstDay + 1) * dayWidth, isPast: false,
                            isSelected: true, labels: context.labels, interaction: context.interaction
                        )
                        .background(.background)
                        .shadow(radius: CalendarGridMetrics.barWidth)
                        .offset(x: CGFloat(bar.firstDay) * dayWidth)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            } else if range.isAllDay {
                highlight(range)
            }
        } else if let range = context.interaction.dropRange, range.isAllDay {
            highlight(range)
        }
    }

    private func highlight(_ range: CalendarGridRange) -> some View {
        DayRowRange(
            range: range, days: days, dayWidth: dayWidth, height: height ?? CalendarGridMetrics.laneHeight)
    }
}

/// The month view: one row per week.
struct MonthGridView: View {
    let weeks: [[CalendarGridDay]]
    /// The month being shown; the days around it are dimmed.
    let month: DateInterval
    let items: [CalendarGridItem]
    let context: CalendarGridContext

    @State private var scroll = ScrollPosition(edge: .top)
    @State private var contentWidth: CGFloat?
    @Environment(\.ncTheme) private var theme

    private var gutter: CGFloat {
        context.configuration.showsWeekNumbers ? CalendarGridMetrics.weekNumberGutter : 0
    }

    var body: some View {
        GeometryReader { proxy in
            let width = min(contentWidth ?? proxy.size.width, proxy.size.width)
            let surface = surface(width: width, available: proxy.size.height - Self.headerHeight)
            VStack(alignment: .leading, spacing: 0) {
                header.frame(width: width, height: Self.headerHeight)
                ScrollView(.vertical) {
                    content(surface)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.width
                        } action: {
                            contentWidth = $0
                        }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollPosition($scroll)
            }
            .onChange(of: context.selection) { reveal(in: surface) }
        }
    }

    private static let headerHeight: CGFloat = 28

    private func surface(width: CGFloat, available: CGFloat) -> DayRowSurface {
        let even = max(CalendarGridMetrics.minimumMonthRow, available / CGFloat(max(1, weeks.count)))
        let lane = CalendarGridMetrics.laneHeight
        let number = CalendarGridMetrics.dayNumberHeight
        let lanes = context.configuration.limitsEvents ? max(1, Int((even - number) / lane)) : nil
        var y: CGFloat = 0
        let rows = weeks.map { days in
            let layout = DayRowLayout(items: items, days: days, maximumLanes: lanes)
            let height = max(even, number + CGFloat(layout.laneCount) * lane + theme.metrics.spacing.tight)
            defer { y += height }
            return DayRowSurface.Row(days: days, layout: layout, minY: y, height: lanes == nil ? height : even)
        }
        return DayRowSurface(rows: rows, gutter: gutter, width: width, dayNumberHeight: number, laneHeight: lane)
    }

    private func reveal(in surface: DayRowSurface) {
        guard !context.interaction.isDragging, let selection = context.selection else { return }
        let row = surface.rows.first { row in
            switch selection {
            case .item(let id): row.layout.visible.contains { $0.item.id == id }
            case .range(let range): row.days.contains { $0.intersects(range.start, range.end) }
            }
        }
        // Rows scroll only when they do not all fit.
        if let row { scroll.scrollTo(id: row.days.first?.id, anchor: nil) }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutter)
            ForEach(weeks.first ?? []) { day in
                Text(context.labels.weekday(day.start))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
        }
        // Every day is read with its weekday.
        .accessibilityHidden(true)
    }

    private func content(_ surface: DayRowSurface) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(surface.rows.enumerated()), id: \.element.days.first?.id) { _, row in
                MonthWeekRow(row: row, surface: surface, month: month, context: context)
                    .frame(width: surface.width, height: row.height, alignment: .topLeading)
            }
        }
        .scrollTargetLayout()
        .modifier(CalendarGridPointer(context: context, width: surface.width, surface: { surface }))
    }
}

private struct MonthWeekRow: View {
    let row: DayRowSurface.Row
    let surface: DayRowSurface
    let month: DateInterval
    let context: CalendarGridContext

    @Environment(\.ncTheme) private var theme

    var body: some View {
        let dayWidth = row.days.isEmpty ? 0 : (surface.width - surface.gutter) / CGFloat(row.days.count)
        ZStack(alignment: .topLeading) {
            Rectangle().fill(.separator).frame(height: 1).accessibilityHidden(true)
            if surface.gutter > 0, let first = row.days.first {
                CalendarWeekNumberButton(day: first.start, context: context)
                    .frame(width: surface.gutter, height: surface.dayNumberHeight)
                    .accessibilitySortPriority(DayRowBars.priority(day: -1, lane: 0))
            }
            ZStack(alignment: .topLeading) {
                ForEach(Array(row.days.enumerated()), id: \.element.id) { index, day in
                    cell(day, index: index)
                        .frame(width: dayWidth, height: row.height)
                        .accessibilitySortPriority(DayRowBars.priority(day: index, lane: 0))
                        .offset(x: CGFloat(index) * dayWidth)
                }
                if let range = context.selectedRange {
                    DayRowRange(range: range, days: row.days, dayWidth: dayWidth, height: row.height)
                }
                ZStack(alignment: .topLeading) {
                    DayRowBars(
                        layout: row.layout, days: row.days, dayWidth: dayWidth, context: context, isGroupedByDay: true)
                }
                .offset(y: surface.dayNumberHeight)
                // Dropping goes on the day, so the copy is drawn at the top of the cell and the
                // highlight over all of it.
                DayRowDragPreview(
                    days: row.days, dayWidth: dayWidth, isAllDayArea: false, height: row.height, context: context
                )
            }
            .offset(x: surface.gutter)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            context.labels.weekNumber(row.days.first.map { context.dates.weekNumber(of: $0.start) } ?? 0))
    }

    private func cell(_ day: CalendarGridDay, index: Int) -> some View {
        let isToday = day.contains(context.now)
        let isOutside = !month.contains(day.start) || day.start == month.end
        // The first of a month says which, or a grid of six weeks shows two "3"s.
        let isFirst = context.calendar.component(.day, from: day.start) == 1
        return ZStack(alignment: .top) {
            if isToday {
                Rectangle().fill(theme.colors.primarySurface.opacity(0.6))
            } else if isOutside {
                Rectangle().fill(.quinary)
            }
            Rectangle().fill(.separator).frame(width: 1).frame(maxWidth: .infinity, alignment: .leading)
            Button {
                context.interaction.send(.showDay(day.start))
            } label: {
                CalendarDayNumber(
                    text: isFirst ? context.labels.dayAndMonth(day.start) : context.labels.dayNumber(day.start),
                    isToday: isToday
                )
                .font(.subheadline)
                .lineLimit(1)
                .frame(height: surface.dayNumberHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isOutside ? .secondary : .primary)
            .accessibilityLabel(
                context.labels.spokenDay(day, now: context.now, eventCount: row.layout.items(onDay: index).count)
            )
            .accessibilityAddTraits(.isHeader)
        }
    }
}
