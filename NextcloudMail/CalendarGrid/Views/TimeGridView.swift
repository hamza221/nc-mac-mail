// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The day, week and compact day views: a time axis under an all-day area.
struct TimeGridView: View {
    let days: [CalendarGridDay]
    let items: [CalendarGridItem]
    let isCompact: Bool
    let context: CalendarGridContext

    /// What the scroll view leaves for its content: with "always show scroll bars" the columns
    /// are narrower than the header, which has to match them.
    @State private var axisWidth: CGFloat?
    @Environment(\.ncTheme) private var theme

    private var gutter: CGFloat { isCompact ? CalendarGridMetrics.compactHourGutter : CalendarGridMetrics.hourGutter }

    var body: some View {
        GeometryReader { proxy in
            let width = min(axisWidth ?? proxy.size.width, proxy.size.width)
            let allDay = DayRowLayout(
                items: items.filter { !TimeGridLayout.isOnTimeAxis($0) }, days: days,
                maximumLanes: context.configuration.limitsEvents
                    ? (isCompact ? CalendarGridMetrics.compactAllDayLanes : CalendarGridMetrics.allDayLanes) : nil)
            // One lane at least, so there is always somewhere to drop an all-day event.
            let allDayHeight =
                CGFloat(max(1, allDay.laneCount)) * CalendarGridMetrics.laneHeight
                + theme.metrics.spacing.tight
            let headerHeight = isCompact ? 0 : Self.headerHeight
            let step = context.configuration.density.minutes
            let hourHeight = max(
                CalendarGridMetrics.slotHeight * 60 / CGFloat(step),
                (proxy.size.height - headerHeight - allDayHeight) / 24)
            let placements = TimeGridLayout.placements(
                of: items, on: days, calendar: context.calendar,
                minimumMinutes: CalendarGridMetrics.minimumEventHeight / hourHeight * 60)
            let surface = TimeGridSurface(
                days: days, gutter: gutter, width: width, allDayHeight: allDayHeight,
                laneHeight: CalendarGridMetrics.laneHeight, hourHeight: hourHeight, scrollOffset: 0,
                placements: placements, allDay: allDay)
            VStack(alignment: .leading, spacing: 0) {
                if !isCompact {
                    TimeGridHeader(days: days, items: items, gutter: gutter, context: context)
                        .frame(width: width, height: headerHeight)
                }
                TimeGridBody(surface: surface, height: proxy.size.height - headerHeight, context: context)
            }
            .onPreferenceChange(TimeGridAxisWidth.self) { axisWidth = $0 }
        }
    }

    private static let headerHeight: CGFloat = 40
}

/// The width the axis was given inside its scroll view.
private struct TimeGridAxisWidth: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = value ?? nextValue() }
}

/// Day names, each a way into that day, and the week number in the corner.
private struct TimeGridHeader: View {
    let days: [CalendarGridDay]
    let items: [CalendarGridItem]
    let gutter: CGFloat
    let context: CalendarGridContext

    @Environment(\.ncTheme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            // Not a `Group`: without a week number that would be no view at all, and no gutter.
            ZStack {
                if context.configuration.showsWeekNumbers, let first = days.first {
                    CalendarWeekNumberButton(day: first.start, context: context)
                }
            }
            .frame(width: gutter)
            ForEach(days) { day in
                let isToday = day.contains(context.now)
                Button {
                    context.interaction.send(.showDay(day.start))
                } label: {
                    HStack(spacing: theme.metrics.spacing.tight) {
                        Text(context.labels.weekday(day.start)).foregroundStyle(.secondary)
                        CalendarDayNumber(text: context.labels.dayNumber(day.start), isToday: isToday)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    context.labels.spokenDay(
                        day, now: context.now, eventCount: items.count { day.intersects($0.start, $0.end) })
                )
                .accessibilityAddTraits(.isHeader)
            }
        }
    }
}

/// A day's number, on a filled shape today: weight and shape, not only colour.
struct CalendarDayNumber: View {
    let text: String
    let isToday: Bool
    var isDimmed = false

    @Environment(\.ncTheme) private var theme

    var body: some View {
        Text(text)
            .fontWeight(isToday ? .bold : .regular)
            .monospacedDigit()
            .foregroundStyle(
                isToday ? AnyShapeStyle(theme.colors.onPrimary) : AnyShapeStyle(isDimmed ? .secondary : .primary)
            )
            .padding(.horizontal, theme.metrics.spacing.tight)
            .background {
                if isToday {
                    RoundedRectangle(cornerRadius: theme.metrics.radius.small).fill(theme.colors.primary)
                }
            }
    }
}

struct CalendarWeekNumberButton: View {
    let day: Date
    let context: CalendarGridContext

    var body: some View {
        let number = context.dates.weekNumber(of: day)
        Button {
            context.interaction.send(.showWeek(day))
        } label: {
            Text(number, format: .number.locale(context.labels.locale))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(context.labels.weekNumber(number))
        .accessibilityLabel(context.labels.weekNumber(number))
    }
}

/// The scroll offset, kept out of view state: it changes on every frame of a scroll, and only
/// the pointer needs it.
private final class ScrollOffset {
    var y: CGFloat = 0
}

/// The all-day area and the axis: one surface for the pointer, so a drag can go between them.
private struct TimeGridBody: View {
    let surface: TimeGridSurface
    let height: CGFloat
    let context: CalendarGridContext

    @State private var scroll = ScrollPosition(edge: .top)
    @State private var offset = ScrollOffset()
    @Environment(\.ncTheme) private var theme

    private var interaction: CalendarGridInteraction { context.interaction }
    private var viewport: CGFloat { max(0, height - surface.allDayHeight) }
    private var contentHeight: CGFloat { surface.hourHeight * 24 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TimeGridAllDayArea(surface: surface, context: context)
                .frame(width: surface.width, height: surface.allDayHeight, alignment: .topLeading)
            ScrollView(.vertical) {
                TimeGridAxis(surface: surface, context: context)
                    .frame(height: contentHeight)
                    .frame(maxWidth: .infinity)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: TimeGridAxisWidth.self, value: proxy.size.width)
                        }
                    }
            }
            .scrollPosition($scroll)
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.y
            } action: { _, y in
                offset.y = y
                interaction.surfaceScrolled(scrolled)
            }
        }
        .modifier(
            CalendarGridPointer(
                context: context, width: surface.width, surface: { scrolled }, pointerDragged: autoscroll)
        )
        .modifier(Autoscroller(interaction: interaction, scrollBy: scrollBy))
        .onAppear { scroll.scrollTo(y: clamped(y(ofMinute: initialMinute))) }
        .onChange(of: surface.hourHeight) { old, new in scroll.scrollTo(y: offset.y / old * new) }
        .onChange(of: surface.days) {
            // Paging keeps the hours in place, but an invitation has to be on screen.
            if let wanted = wantedMinutes {
                reveal(wanted.lowerBound, wanted.upperBound)
            } else if let proposed = proposedMinute {
                reveal(proposed, proposed + 60)
            }
        }
        .onChange(of: context.reveal) {
            if let wanted = wantedMinutes { reveal(wanted.lowerBound, wanted.upperBound) }
        }
        .onChange(of: context.selection) { revealSelection() }
    }

    /// The surface as it is on screen now.
    private var scrolled: TimeGridSurface {
        TimeGridSurface(
            days: surface.days, gutter: surface.gutter, width: surface.width, allDayHeight: surface.allDayHeight,
            laneHeight: surface.laneHeight, hourHeight: surface.hourHeight, scrollOffset: offset.y,
            placements: surface.placements, allDay: surface.allDay)
    }

    private func y(ofMinute minute: Double) -> CGFloat { minute / 60 * surface.hourHeight }
    private func clamped(_ y: CGFloat) -> CGFloat { min(max(y, 0), max(0, contentHeight - viewport)) }

    // MARK: What to show first

    private var proposedMinute: Double? {
        surface.placements.filter { $0.item.answer == .proposed }.map(\.startMinute).min()
    }

    /// What the caller asked for, with a little of the day around it.
    private var wantedMinutes: ClosedRange<Double>? {
        guard let time = context.reveal, let day = surface.days.first(where: { $0.intersects(time.start, time.end) })
        else { return nil }
        let clock = CalendarGridClock(calendar: context.calendar)
        let start = clock.minute(of: time.start, in: day)
        return max(0, start - 30)...max(start, min(24 * 60, clock.minute(of: time.end, in: day) + 30))
    }

    /// What was asked for, else the invitation, else two hours before now, else the start of a working day.
    private var initialMinute: Double {
        if let wantedMinutes { return wantedMinutes.lowerBound - 30 }
        if let proposedMinute { return proposedMinute - 60 }
        guard let today = surface.days.first(where: { $0.contains(context.now) }) else { return 7 * 60 }
        return CalendarGridClock(calendar: context.calendar).minute(of: context.now, in: today) - 120
    }

    private func revealSelection() {
        guard !interaction.isDragging else { return }
        switch context.selection {
        case .item(let id):
            guard let placement = surface.placements.first(where: { $0.item.id == id }) else { return }
            reveal(placement.startMinute, placement.endMinute)
        case .range(let range) where !range.isAllDay:
            let clock = CalendarGridClock(calendar: context.calendar)
            guard let day = surface.days.last(where: { $0.intersects(range.start, range.end) }) else { return }
            reveal(clock.minute(of: range.start, in: day), clock.minute(of: range.end, in: day))
        default: return
        }
    }

    private func reveal(_ start: Double, _ end: Double) {
        let top = y(ofMinute: start)
        let bottom = y(ofMinute: end)
        if top < offset.y || bottom - top > viewport {
            scroll.scrollTo(y: clamped(top))
        } else if bottom > offset.y + viewport {
            scroll.scrollTo(y: clamped(bottom - viewport))
        }
    }

    // MARK: Scrolling while dragging

    private func autoscroll(_ point: CGPoint) {
        let y = point.y - surface.allDayHeight
        let speed: CGFloat =
            if interaction.drag?.origin.minute == nil {
                0
            } else if y >= 0, y < Self.autoscrollReach {
                -1
            } else if y > viewport - Self.autoscrollReach {
                1
            } else {
                0
            }
        if interaction.autoscroll != speed { interaction.autoscroll = speed }
    }

    private func scrollBy(_ distance: CGFloat) {
        let target = clamped(offset.y + distance)
        if target != offset.y { scroll.scrollTo(y: target) }
    }

    private static let autoscrollReach: CGFloat = 24
}

/// Runs only while the pointer drags near an end of the axis.
private struct Autoscroller: ViewModifier {
    let interaction: CalendarGridInteraction
    let scrollBy: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content.task(id: interaction.autoscroll) {
            while interaction.autoscroll != 0, !Task.isCancelled {
                scrollBy(interaction.autoscroll * Self.pointsPerStep)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    /// About 500 points a second.
    private static let pointsPerStep: CGFloat = 8
}

private struct TimeGridAllDayArea: View {
    let surface: TimeGridSurface
    let context: CalendarGridContext

    @Environment(\.ncTheme) private var theme

    var body: some View {
        ZStack(alignment: .topLeading) {
            TimeGridLines(surface: surface, isAxis: false, context: context)
            Text("All day")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(
                    width: surface.gutter - theme.metrics.spacing.standard, height: surface.laneHeight,
                    alignment: .trailing
                )
                .accessibilityHidden(true)
            ZStack(alignment: .topLeading) {
                if let range = context.selectedRange, range.isAllDay {
                    DayRowRange(
                        range: range, days: surface.days, dayWidth: surface.dayWidth, height: surface.allDayHeight)
                }
                DayRowBars(
                    layout: surface.allDay, days: surface.days, dayWidth: surface.dayWidth,
                    top: TimeGridSurface.allDayInset, context: context
                ) { _ in EmptyView() }
                DayRowDragPreview(days: surface.days, dayWidth: surface.dayWidth, isAllDayArea: true, context: context)
            }
            .offset(x: surface.gutter)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("All-day events"))
    }
}

private struct TimeGridAxis: View {
    let surface: TimeGridSurface
    let context: CalendarGridContext

    @Environment(\.ncTheme) private var theme

    var body: some View {
        let byDay = Dictionary(grouping: surface.placements, by: \.day)
        ZStack(alignment: .topLeading) {
            TimeGridLines(surface: surface, isAxis: true, context: context)
            hourLabels
            ZStack(alignment: .topLeading) {
                if let range = context.selectedRange, !range.isAllDay {
                    TimeGridRange(range: range, surface: surface, context: context)
                }
                ForEach(Array(surface.days.enumerated()), id: \.element.id) { index, day in
                    TimeGridDayColumn(
                        day: day, placements: byDay[index] ?? [], surface: surface, context: context)
                }
                TimeGridDragPreview(surface: surface, context: context)
                TimeGridNowLine(surface: surface, context: context)
            }
            .offset(x: surface.gutter)
        }
    }

    private var hourLabels: some View {
        let clock = CalendarGridClock(calendar: context.calendar)
        return ForEach(1..<24, id: \.self) { hour in
            // Any ordinary day does; the labels are the axis's, not a day's.
            Text(context.labels.hour(clock.date(minute: hour * 60, on: Self.referenceDay(context.calendar))))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(
                    width: surface.gutter - theme.metrics.spacing.standard, height: Self.labelHeight,
                    alignment: .trailing
                )
                .offset(y: CGFloat(hour) * surface.hourHeight - Self.labelHeight / 2)
        }
        .accessibilityHidden(true)
    }

    private static let labelHeight: CGFloat = 14

    /// 1 July 2001, a day on which no zone changed its clocks, so that all 24 hours exist.
    private static func referenceDay(_ calendar: Calendar) -> Date {
        calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 15_638_400))
    }
}

/// One day's events, as a group VoiceOver names by its date.
private struct TimeGridDayColumn: View {
    let day: CalendarGridDay
    let placements: [TimeGridPlacement]
    let surface: TimeGridSurface
    let context: CalendarGridContext

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.accessibilityHidden(true)
            ForEach(placements) { placement in
                let frame = TimeGridSurface.frame(
                    of: placement, dayWidth: surface.dayWidth, hourHeight: surface.hourHeight)
                TimeGridEventView(
                    placement: placement, size: CGSize(width: frame.width - 1, height: frame.height - 1),
                    isPast: context.isPast(placement.item), isSelected: context.isSelected(placement.item),
                    labels: context.labels, interaction: context.interaction
                )
                .equatable()
                .offset(x: frame.minX - CGFloat(placement.day) * surface.dayWidth, y: frame.minY)
            }
        }
        .frame(width: surface.dayWidth, alignment: .topLeading)
        .offset(x: CGFloat(surface.days.firstIndex(of: day) ?? 0) * surface.dayWidth)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(context.labels.spokenDay(day, now: context.now, eventCount: placements.count))
    }
}

/// Hour and day lines, today's tint, and the hour a daylight-saving day skips.
private struct TimeGridLines: View {
    let surface: TimeGridSurface
    let isAxis: Bool
    let context: CalendarGridContext

    @Environment(\.ncTheme) private var theme

    var body: some View {
        // Shapes rather than one `Canvas`: at five minutes a row the axis is 5,760 points tall,
        // and a canvas would back all of it with a bitmap.
        ZStack(alignment: .topLeading) {
            ForEach(Array(surface.days.enumerated()), id: \.element.id) { index, day in
                ZStack(alignment: .topLeading) {
                    // Alone, today needs no telling apart, as in the web client's day view.
                    if day.contains(context.now), surface.days.count > 1 {
                        Rectangle().fill(theme.colors.primarySurface.opacity(0.6))
                    }
                    if isAxis, let missing = CalendarGridClock(calendar: context.calendar).missingMinutes(in: day) {
                        CalendarEventStripes(spacing: 5, thickness: 1)
                            .fill(.tertiary)
                            .frame(height: CGFloat(missing.count) / 60 * surface.hourHeight)
                            .clipped()
                            .offset(y: CGFloat(missing.lowerBound) / 60 * surface.hourHeight)
                    }
                    Rectangle().fill(.separator).frame(width: 1)
                }
                .frame(width: surface.dayWidth, alignment: .topLeading)
                .offset(x: surface.gutter + CGFloat(index) * surface.dayWidth)
            }
            TimeGridRules(count: isAxis ? 24 : 1).fill(.separator)
                .padding(.leading, isAxis ? surface.gutter : 0)
            if !isAxis {
                Rectangle().fill(.separator).frame(height: 1).frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Evenly spaced horizontal lines, the first at the top.
private nonisolated struct TimeGridRules: Shape {
    let count: Int

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for index in 0..<count {
            let y = rect.minY + rect.height * CGFloat(index) / CGFloat(count)
            path.addRect(CGRect(x: rect.minX, y: y, width: rect.width, height: 1))
        }
        return path
    }
}

/// The current time.
private struct TimeGridNowLine: View {
    let surface: TimeGridSurface
    let context: CalendarGridContext

    @Environment(\.ncTheme) private var theme

    var body: some View {
        if let index = surface.days.firstIndex(where: { $0.contains(context.now) }) {
            let minute = CalendarGridClock(calendar: context.calendar).minute(of: context.now, in: surface.days[index])
            HStack(spacing: 0) {
                Circle().frame(width: CalendarGridMetrics.markerSize, height: CalendarGridMetrics.markerSize)
                Rectangle().frame(height: 2)
            }
            .foregroundStyle(theme.colors.error.element)
            .frame(width: surface.dayWidth, height: CalendarGridMetrics.markerSize)
            .offset(
                x: CGFloat(index) * surface.dayWidth,
                y: minute / 60 * surface.hourHeight - CalendarGridMetrics.markerSize / 2
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The selected or created range on the axis, over every day it touches.
private struct TimeGridRange: View {
    let range: CalendarGridRange
    let surface: TimeGridSurface
    let context: CalendarGridContext
    var showsTimes = false

    @Environment(\.ncTheme) private var theme

    var body: some View {
        let clock = CalendarGridClock(calendar: context.calendar)
        ForEach(Array(surface.days.enumerated()), id: \.element.id) { index, day in
            if day.intersects(range.start, range.end) {
                let top = clock.minute(of: range.start, in: day) / 60 * surface.hourHeight
                let bottom = clock.minute(of: range.end, in: day) / 60 * surface.hourHeight
                CalendarRangeHighlight(text: showsTimes ? context.labels.times(range) : nil)
                    .frame(width: surface.dayWidth, height: max(bottom - top, CalendarGridMetrics.minimumEventHeight))
                    .offset(x: CGFloat(index) * surface.dayWidth, y: top)
            }
        }
    }
}

/// The look of "this range", for the keyboard cursor, a new event and a drop.
struct CalendarRangeHighlight: View {
    let text: String?

    @Environment(\.ncTheme) private var theme

    var body: some View {
        RoundedRectangle(cornerRadius: theme.metrics.radius.small)
            .fill(theme.colors.primary.opacity(0.15))
            .strokeBorder(theme.colors.primary, lineWidth: 2)
            .overlay(alignment: .topLeading) {
                if let text {
                    Text(text)
                        .font(.caption.weight(theme.typography.element))
                        .padding(theme.metrics.spacing.tight)
                }
            }
            .calendarGridSelectionAnchor(true)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// What the drag or drop in progress would do, on the axis.
private struct TimeGridDragPreview: View {
    let surface: TimeGridSurface
    let context: CalendarGridContext

    var body: some View {
        if let drag = context.interaction.drag {
            let range = drag.range(context.editor)
            if let item = drag.item {
                let moved = item.placed(at: range)
                ForEach(
                    TimeGridLayout.placements(
                        of: [moved], on: surface.days, calendar: context.calendar,
                        minimumMinutes: CalendarGridMetrics.minimumEventHeight / surface.hourHeight * 60)
                ) { placement in
                    let frame = TimeGridSurface.frame(
                        of: placement, dayWidth: surface.dayWidth, hourHeight: surface.hourHeight)
                    TimeGridEventView(
                        placement: placement, size: frame.size, isPast: false, isSelected: true, labels: context.labels,
                        interaction: context.interaction
                    )
                    .shadow(color: .black.opacity(0.25), radius: CalendarGridMetrics.barWidth)
                    .offset(x: frame.minX, y: frame.minY)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            } else if !range.isAllDay {
                TimeGridRange(range: range, surface: surface, context: context, showsTimes: true)
            }
        } else if let range = context.interaction.dropRange, !range.isAllDay {
            TimeGridRange(range: range, surface: surface, context: context, showsTimes: true)
        }
    }
}

extension CalendarGridItem {
    /// The copy that follows the pointer. A new id, or it would dim with the original.
    func placed(at range: CalendarGridRange) -> CalendarGridItem {
        var copy = self
        copy.id = "drag-" + id
        copy.start = range.start
        copy.end = range.end
        copy.isAllDay = range.isAllDay
        return copy
    }
}
