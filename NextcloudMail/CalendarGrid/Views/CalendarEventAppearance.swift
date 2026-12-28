// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// Sizes the design system has no opinion on: the pitch of the grid itself.
///
/// Constants rather than theme values, because hit testing and layout share them and both are
/// computed outside the view tree. Everything between these lines comes from `theme.metrics`.
nonisolated enum CalendarGridMetrics {
    /// One row of the time axis: the height of one line of event text.
    static let slotHeight: CGFloat = 20
    /// One bar or month line.
    static let laneHeight: CGFloat = 19
    static let hourGutter: CGFloat = 56
    static let compactHourGutter: CGFloat = 44
    static let weekNumberGutter: CGFloat = 32
    static let dayNumberHeight: CGFloat = 26
    static let minimumMonthRow: CGFloat = 90
    static let minimumYearMonth = CGSize(width: 210, height: 190)
    static let maximumYearColumns = 4
    /// What all-day areas show before "+N more".
    static let allDayLanes = 5
    static let compactAllDayLanes = 3
    /// An event is never drawn lower than one line of text.
    static let minimumEventHeight: CGFloat = 16
    static let barWidth: CGFloat = 4
    static let markerSize: CGFloat = 8
}

/// The colour of an event's bar, outline and marker.
///
/// A calendar's colour is whatever the user picked, pale yellow included. With Increase Contrast
/// it moves toward black or white until it can be seen against the page; otherwise it is left
/// as the web client shows it.
nonisolated struct CalendarEventInk: ShapeStyle, Hashable {
    let color: NCRGB

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        guard environment.colorSchemeContrast == .increased else { return color.color.resolve(in: environment) }
        return Self.legible(color, onDark: environment.colorScheme == .dark).color.resolve(in: environment)
    }

    static func legible(_ color: NCRGB, onDark: Bool) -> NCRGB {
        let page: NCRGB = onDark ? .black : .white
        let target: NCRGB = onDark ? .white : .black
        var result = color
        var amount = 0.0
        while !NCContrast.meets(NCContrast.aaNonText, result, page), amount < 1 {
            amount += 0.1
            result = color.mixed(with: target, amount: amount)
        }
        return result
    }
}

/// The background of an event drawn as a block or a bar.
///
/// Opaque, page colour first and the tint on top, so events that overlap never show through
/// each other.
struct CalendarEventBackground: View {
    let item: CalendarGridItem
    let isPast: Bool
    let isSelected: Bool
    /// Rounded except where the event continues.
    let shape: UnevenRoundedRectangle

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.ncTheme) private var theme

    var body: some View {
        let ink = CalendarEventInk(color: item.color)
        shape
            .fill(.background)
            .overlay {
                if !item.isOutlined { shape.fill(item.color.color.opacity(tint)) }
            }
            .overlay {
                if item.isTentative { CalendarEventStripes().fill(item.color.color.opacity(0.25)).clipShape(shape) }
            }
            .overlay(alignment: .leading) { bar(ink).clipShape(shape) }
            .overlay {
                if item.isOutlined || contrast == .increased {
                    shape.strokeBorder(
                        ink, style: StrokeStyle(lineWidth: 1, dash: item.answer == .proposed ? [4, 3] : []))
                }
            }
            .overlay {
                if isSelected { shape.strokeBorder(theme.colors.primary, lineWidth: 2) }
            }
    }

    private var tint: Double {
        // The web's 0.35 and 0.15; selection has to stand out from both.
        let base = isPast ? 0.15 : 0.35
        let selected = isSelected ? base + 0.15 : base
        return contrast == .increased ? selected / 2 : selected
    }

    @ViewBuilder private func bar(_ ink: CalendarEventInk) -> some View {
        if item.answer == .proposed {
            // The dashed outline is the whole cue; a solid bar would read as a settled event.
            EmptyView()
        } else if item.isFree {
            Rectangle().fill(.background)
                .overlay { Rectangle().strokeBorder(ink, lineWidth: 1) }
                .frame(width: CalendarGridMetrics.barWidth)
        } else {
            Rectangle().fill(ink).frame(width: CalendarGridMetrics.barWidth)
        }
    }
}

/// Diagonal hatching: "maybe" on an event, "this hour does not exist" on the axis.
nonisolated struct CalendarEventStripes: Shape {
    var spacing: CGFloat = 10
    var thickness: CGFloat = 2

    func path(in rect: CGRect) -> Path {
        var path = Path()
        // At 45° a stripe is √2 times as wide along the edge as across.
        let width = thickness * 2.0.squareRoot()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            path.addLine(to: CGPoint(x: x + rect.height + width, y: rect.minY))
            path.addLine(to: CGPoint(x: x + width, y: rect.maxY))
            path.closeSubpath()
            x += spacing * 2.0.squareRoot()
        }
        return path
    }
}

/// The marker of an event drawn as a line of text: a month's timed events, lists, popovers.
struct CalendarEventMarker: View {
    let item: CalendarGridItem

    var body: some View {
        let ink = CalendarEventInk(color: item.color)
        Group {
            if case .task(let isCompleted) = item.kind {
                (isCompleted ? MailSymbol.taskCompleted : .taskOpen).tabImage
                    .resizable().scaledToFit().foregroundStyle(ink)
            } else if item.isOutlined {
                Circle().strokeBorder(
                    ink, style: StrokeStyle(lineWidth: 1.5, dash: item.answer == .proposed ? [2, 2] : []))
            } else if item.isFree {
                RoundedRectangle(cornerRadius: 1).strokeBorder(ink, lineWidth: 1)
                    .frame(width: CalendarGridMetrics.barWidth)
            } else {
                Circle().fill(ink)
            }
        }
        .frame(width: CalendarGridMetrics.markerSize, height: CalendarGridMetrics.markerSize)
        .accessibilityHidden(true)
    }
}

/// The glyphs and title of an event, shared by every way of drawing one.
struct CalendarEventTitle: View {
    let item: CalendarGridItem
    let title: String
    let isPast: Bool
    /// Off where ``CalendarEventMarker`` already draws the task's box.
    var showsTaskBox = true

    @Environment(\.ncTheme) private var theme

    var body: some View {
        // One text with the glyphs in it, not a stack: in a narrow event the title wraps under
        // the glyphs instead of being squeezed beside them. Without glyphs it stays a plain
        // text, because an interpolated one costs several times as much to lay out.
        let title = Text(title).strikethrough(item.isStruckThrough)
        let glyphs = glyphs.map { Text($0.tabImage).font(.caption2) }
        Group {
            switch glyphs.count {
            case 0: title
            case 1: Text("\(glyphs[0]) \(title)")
            case 2: Text("\(glyphs[0]) \(glyphs[1]) \(title)")
            // Four is not reached: tasks have no attendees.
            default: Text("\(glyphs[0]) \(glyphs[1]) \(glyphs[2]) \(title)")
            }
        }
        .fontWeight(isPast ? .regular : theme.typography.element)
    }

    private var glyphs: [MailSymbol] {
        var glyphs: [MailSymbol] = []
        if showsTaskBox, case .task(let isCompleted) = item.kind {
            glyphs.append(isCompleted ? .taskCompleted : .taskOpen)
        }
        // One sign for both: what to do about it is in the words.
        if item.needsDecision || item.answer == .allDeclined { glyphs.append(.warning) }
        if item.isTentative { glyphs.append(.eventTentative) }
        if item.hasAttendees, item.kind == .event { glyphs.append(.eventAttendees) }
        return glyphs
    }
}
