// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The bars and lines of one row of days, with "+N more" where they do not fit.
///
/// Built day by day, each day's heading before the events that start on it: VoiceOver reads
/// views in the order they are made, and `accessibilitySortPriority` did not change that for
/// views at different depths. Anything behind the bars has to be drawn before this view, since
/// a bar reaches over the days after its own.
struct DayRowBars<Heading: View>: View {
    let layout: DayRowLayout
    let days: [CalendarGridDay]
    let dayWidth: CGFloat
    /// From the top of the row to its first bar.
    let top: CGFloat
    let context: CalendarGridContext
    @ViewBuilder let heading: (Int) -> Heading

    var body: some View {
        let bars = Dictionary(grouping: layout.visible, by: \.firstDay)
        ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
            heading(index)
                .frame(width: dayWidth)
                .offset(x: CGFloat(index) * dayWidth)
            ForEach((bars[index] ?? []).sorted { $0.lane < $1.lane }) { bar in
                DayRowEventView(
                    placement: bar, width: CGFloat(bar.lastDay - bar.firstDay + 1) * dayWidth - gap,
                    isPast: context.isPast(bar.item), isSelected: context.isSelected(bar.item), labels: context.labels,
                    interaction: context.interaction
                )
                .equatable()
                .offset(
                    x: CGFloat(index) * dayWidth + 1, y: top + CGFloat(bar.lane) * CalendarGridMetrics.laneHeight)
            }
            if layout.hiddenCounts[index] > 0 {
                CalendarMoreButton(
                    count: layout.hiddenCounts[index], day: day, items: layout.items(onDay: index), context: context
                )
                .frame(width: dayWidth - gap, height: CalendarGridMetrics.laneHeight)
                .offset(
                    x: CGFloat(index) * dayWidth + 1,
                    y: top + CGFloat(max(0, layout.laneCount - 1)) * CalendarGridMetrics.laneHeight)
            }
        }
    }

    /// Between bars that meet at midnight.
    private var gap: CGFloat { 3 }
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
                        .shadow(color: .black.opacity(0.25), radius: CalendarGridMetrics.barWidth)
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
            }
            ZStack(alignment: .topLeading) {
                ForEach(Array(row.days.enumerated()), id: \.element.id) { index, day in
                    background(day)
                        .frame(width: dayWidth, height: row.height)
                        .offset(x: CGFloat(index) * dayWidth)
                }
                .accessibilityHidden(true)
                if let range = context.selectedRange {
                    DayRowRange(range: range, days: row.days, dayWidth: dayWidth, height: row.height)
                }
                DayRowBars(
                    layout: row.layout, days: row.days, dayWidth: dayWidth, top: surface.dayNumberHeight,
                    context: context, heading: dayNumber)
                DayRowDragPreview(
                    days: row.days, dayWidth: dayWidth, isAllDayArea: false, height: row.height, context: context)
            }
            .offset(x: surface.gutter)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            context.labels.weekNumber(row.days.first.map { context.dates.weekNumber(of: $0.start) } ?? 0))
    }

    private func isOutside(_ day: CalendarGridDay) -> Bool { day.start < month.start || day.start >= month.end }

    private func background(_ day: CalendarGridDay) -> some View {
        ZStack(alignment: .leading) {
            if day.contains(context.now) {
                Rectangle().fill(theme.colors.primarySurface.opacity(0.6))
            } else if isOutside(day) {
                Rectangle().fill(.quinary)
            } else {
                Color.clear
            }
            Rectangle().fill(.separator).frame(width: 1)
        }
    }

    private func dayNumber(_ index: Int) -> some View {
        let day = row.days[index]
        // The first of a month says which, or a grid of six weeks shows two "3"s.
        let isFirst = context.calendar.component(.day, from: day.start) == 1
        return Button {
            context.interaction.send(.showDay(day.start))
        } label: {
            CalendarDayNumber(
                text: isFirst ? context.labels.dayAndMonth(day.start) : context.labels.dayNumber(day.start),
                isToday: day.contains(context.now), isDimmed: isOutside(day)
            )
            .font(.subheadline)
            .lineLimit(1)
            .frame(height: surface.dayNumberHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            context.labels.spokenDay(day, now: context.now, eventCount: row.layout.items(onDay: index).count)
        )
        .accessibilityAddTraits(.isHeader)
    }
}
