// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// Where the selected event or range is on screen, so a caller can attach the quick editor to it:
/// `.overlayPreferenceValue(CalendarGridSelectionAnchor.self) { … }`.
struct CalendarGridSelectionAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        // An event over several days is drawn in several pieces; the first one will do.
        value = value ?? nextValue()
    }
}

extension View {
    /// Publishes this view's frame as the selection's, when it is the selection.
    func calendarGridSelectionAnchor(_ isSelected: Bool) -> some View {
        overlay {
            if isSelected {
                Color.clear.anchorPreference(key: CalendarGridSelectionAnchor.self, value: .bounds) { $0 }
            }
        }
    }
}

/// One event on the time axis.
///
/// `Equatable`, and compared without its interaction: a week holds a few hundred of these and a
/// selection change concerns two.
struct TimeGridEventView: View, Equatable {
    let placement: TimeGridPlacement
    let size: CGSize
    let isPast: Bool
    let isSelected: Bool
    let labels: CalendarGridLabels
    let interaction: CalendarGridInteraction

    @Environment(\.ncTheme) private var theme

    nonisolated static func == (first: Self, second: Self) -> Bool {
        first.placement == second.placement && first.size == second.size && first.isPast == second.isPast
            && first.isSelected == second.isSelected && first.labels == second.labels
    }

    var body: some View {
        let item = placement.item
        VStack(alignment: .leading, spacing: 0) {
            CalendarEventTitle(item: item, title: labels.title(item), isPast: isPast)
                .lineLimit(size.height < Self.twoLines ? 1 : nil)
            if size.height >= Self.twoLines {
                // Side by side, events get narrow; the start is the half that matters.
                Text(size.width < Self.widthForTimes ? labels.time(item.start) : labels.times(item.range)).font(
                    .caption
                ).foregroundStyle(.secondary).lineLimit(1)
                    .layoutPriority(1)
            }
            if size.height >= Self.threeLines, let location = item.location, !location.isEmpty {
                Text(location).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .font(.subheadline)
        .padding(.leading, CalendarGridMetrics.barWidth + theme.metrics.spacing.tight)
        .padding(.trailing, theme.metrics.spacing.hairline)
        .padding(.vertical, size.height < Self.twoLines ? 0 : theme.metrics.spacing.hairline)
        .frame(width: size.width, height: size.height, alignment: size.height < Self.twoLines ? .leading : .topLeading)
        .clipped()
        .background {
            CalendarEventBackground(item: item, isPast: isPast, isSelected: isSelected, shape: shape)
        }
        .modifier(CalendarEventElement(item: item, isSelected: isSelected, labels: labels, interaction: interaction))
    }

    private static let widthForTimes: CGFloat = 100
    private static let twoLines: CGFloat = 34
    private static let threeLines: CGFloat = 50

    private var shape: UnevenRoundedRectangle {
        let top = placement.continuesBefore ? 0 : theme.metrics.radius.small
        let bottom = placement.continuesAfter ? 0 : theme.metrics.radius.small
        return UnevenRoundedRectangle(
            topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top)
    }
}

/// One event in a row of days: a bar when it covers whole days, else a line with its time.
struct DayRowEventView: View, Equatable {
    let placement: DayRowPlacement
    let width: CGFloat
    let isPast: Bool
    let isSelected: Bool
    let labels: CalendarGridLabels
    let interaction: CalendarGridInteraction

    @Environment(\.ncTheme) private var theme

    nonisolated static func == (first: Self, second: Self) -> Bool {
        first.placement == second.placement && first.width == second.width && first.isPast == second.isPast
            && first.isSelected == second.isSelected && first.labels == second.labels
    }

    var body: some View {
        let item = placement.item
        Group {
            if isBar { bar(item) } else { line(item) }
        }
        .font(.subheadline)
        .lineLimit(1)
        .frame(width: width, height: CalendarGridMetrics.laneHeight - theme.metrics.spacing.hairline)
        .modifier(CalendarEventElement(item: item, isSelected: isSelected, labels: labels, interaction: interaction))
    }

    /// Everything that covers more than its one day: a line across two days would have its marker
    /// on one and its time on the other.
    private var isBar: Bool {
        !TimeGridLayout.isOnTimeAxis(placement.item) || placement.firstDay != placement.lastDay
            || placement.continuesBefore || placement.continuesAfter
    }

    private func bar(_ item: CalendarGridItem) -> some View {
        HStack(spacing: theme.metrics.spacing.tight) {
            CalendarEventTitle(item: item, title: labels.title(item), isPast: isPast)
            Spacer(minLength: 0)
            if !item.isAllDay, !placement.continuesBefore {
                Text(labels.time(item.start)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, CalendarGridMetrics.barWidth + theme.metrics.spacing.tight)
        .padding(.trailing, theme.metrics.spacing.tight)
        .frame(maxHeight: .infinity)
        .background {
            CalendarEventBackground(item: item, isPast: isPast, isSelected: isSelected, shape: shape)
        }
    }

    private func line(_ item: CalendarGridItem) -> some View {
        HStack(spacing: theme.metrics.spacing.tight) {
            CalendarEventMarker(item: item)
            CalendarEventTitle(item: item, title: labels.title(item), isPast: isPast, showsTaskBox: false)
            Spacer(minLength: 0)
            // The title goes first: in a narrow cell the time alone says nothing.
            if width >= Self.widthForTime {
                Text(labels.time(item.start)).font(.caption).foregroundStyle(.secondary).layoutPriority(1)
            }
        }
        .padding(.horizontal, theme.metrics.spacing.tight)
        .frame(maxHeight: .infinity)
        .foregroundStyle(isPast ? .secondary : .primary)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: theme.metrics.radius.small)
                    .fill(theme.colors.primarySurface)
                    .strokeBorder(theme.colors.primary, lineWidth: 2)
            }
        }
    }

    private static let widthForTime: CGFloat = 96

    private var shape: UnevenRoundedRectangle {
        let leading = placement.continuesBefore ? 0 : theme.metrics.radius.small
        let trailing = placement.continuesAfter ? 0 : theme.metrics.radius.small
        return UnevenRoundedRectangle(
            topLeadingRadius: leading, bottomLeadingRadius: leading, bottomTrailingRadius: trailing,
            topTrailingRadius: trailing)
    }
}

/// What every drawing of an event has in common: how it is read, and that it dims while it is
/// being dragged. The tooltip is not here: one per event was a quarter of the time a busy week took
/// to open, so the surface has one for whatever is under the pointer.
struct CalendarEventElement: ViewModifier {
    let item: CalendarGridItem
    let isSelected: Bool
    let labels: CalendarGridLabels
    let interaction: CalendarGridInteraction

    func body(content: Content) -> some View {
        content
            .opacity(interaction.draggedItemID == item.id ? 0.4 : 1)
            .calendarGridSelectionAnchor(isSelected)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(labels.spoken(item))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { interaction.send(.open(item.id)) }
    }
}

/// An event as a row, in the lists and in the "+N more" popover.
struct CalendarEventRow: View {
    let item: CalendarGridItem
    /// The day it is listed under; an event over several days shows only that day's part.
    let day: CalendarGridDay
    let isPast: Bool
    let isSelected: Bool
    let labels: CalendarGridLabels

    @Environment(\.ncTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.metrics.spacing.standard) {
            Text(time)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: Self.timeWidth, alignment: .leading)
            CalendarEventMarker(item: item)
            CalendarEventTitle(item: item, title: labels.title(item), isPast: isPast, showsTaskBox: false)
                .lineLimit(1)
            Spacer(minLength: theme.metrics.spacing.standard)
            if let location = item.location, !location.isEmpty {
                Text(location).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .foregroundStyle(isPast ? .secondary : .primary)
        .padding(.horizontal, theme.metrics.spacing.standard)
        .padding(.vertical, theme.metrics.spacing.tight)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: theme.metrics.radius.element)
                    .fill(theme.colors.primarySurface)
                    .strokeBorder(theme.colors.primary, lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
    }

    private static let timeWidth: CGFloat = 136

    private var time: String {
        guard !item.isAllDay else { return labels.times(item.range) }
        let starts = item.start >= day.start
        let ends = item.end <= day.end
        return switch (starts, ends) {
        case (true, true): labels.times(item.range)
        case (true, false): String(localized: "From \(labels.time(item.start))")
        case (false, true): String(localized: "Until \(labels.time(item.end))")
        case (false, false): String(localized: "All day")
        }
    }
}
