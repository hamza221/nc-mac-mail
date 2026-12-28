// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI
import UniformTypeIdentifiers

/// Everything a view of the grid needs besides its events.
struct CalendarGridContext {
    let configuration: CalendarGridConfiguration
    let dates: CalendarGridDates
    let labels: CalendarGridLabels
    let editor: CalendarGridEditor
    let now: Date
    let selection: CalendarGridSelection?
    /// What the caller wants on screen, whenever it changes.
    let reveal: DateInterval?
    let dropTypes: [UTType]
    let interaction: CalendarGridInteraction

    var calendar: Calendar { configuration.calendar }

    var selectedRange: CalendarGridRange? {
        if case .range(let range) = selection { range } else { nil }
    }

    func isSelected(_ item: CalendarGridItem) -> Bool { selection == .item(item.id) }

    /// All-day items end at midnight, so today's are not past until tomorrow.
    func isPast(_ item: CalendarGridItem) -> Bool { item.end <= now }
}

/// Clicks, drags, drops and the resize pointer, for any surface that can say what is under a
/// point.
struct CalendarGridPointer<Surface: CalendarGridSurface>: ViewModifier {
    let context: CalendarGridContext
    let width: CGFloat
    /// Asked at every event rather than passed as a value: the time axis scrolls without this
    /// view being updated.
    let surface: () -> Surface
    /// A double-click on an empty day shows it instead of creating: the year view.
    var opensDays = false
    var pointerDragged: (CGPoint) -> Void = { _ in }

    @Environment(\.layoutDirection) private var layoutDirection
    @GestureState private var isPressed = false

    private var interaction: CalendarGridInteraction { context.interaction }

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isPressed) { _, pressed, _ in pressed = true }
                    .onChanged { value in
                        interaction.pointerMoved(
                            to: leading(value.location), from: leading(value.startLocation), on: surface())
                        if interaction.isDragging { pointerDragged(leading(value.location)) }
                    }
                    .onEnded { value in finish(interaction.pointerReleased(at: value.time)) }
            )
            // The system can take a gesture away without ending it, for instance when a sheet
            // opens under the pointer. Nothing may stay half dragged.
            .onChange(of: isPressed) { _, pressed in
                if !pressed { _ = interaction.pointerReleased(at: .distantPast) }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): interaction.hover(surface().hit(at: leading(point)))
                case .ended: interaction.hover(nil)
                }
            }
            .modifier(HoverFeedback(interaction: interaction, labels: context.labels))
            .modifier(CalendarGridDrop(context: context, leading: leading, surface: surface))
    }

    /// Gestures measure from the left; surfaces from the leading edge.
    private func leading(_ point: CGPoint) -> CGPoint {
        layoutDirection == .rightToLeft ? CGPoint(x: width - point.x, y: point.y) : point
    }

    private func finish(_ outcome: CalendarGridInteraction.Outcome) {
        switch outcome {
        case .none: break
        case .click(.single(let hit)):
            switch hit {
            case .item(let item, _): interaction.select(.item(item.id))
            case .slot(let slot): interaction.select(.range(context.editor.range(at: slot)))
            case .nothing: interaction.select(nil)
            }
        case .click(.double(let hit)):
            switch hit {
            case .item(let item, _): interaction.send(.open(item.id))
            case .slot(let slot) where opensDays: interaction.send(.showDay(slot.day))
            case .slot(let slot):
                let range = context.editor.defaultRange(at: slot)
                interaction.select(.range(range))
                interaction.send(.create(range))
            case .nothing: break
            }
        case .drag(let drag):
            let range = drag.range(context.editor)
            switch drag.action {
            case .create:
                interaction.select(.range(range))
                interaction.send(.create(range))
            case .move(let item):
                interaction.select(.item(item.id))
                if range != item.range { interaction.send(.move(item.id, to: range)) }
            case .resize(let item, _):
                interaction.select(.item(item.id))
                if range != item.range { interaction.send(.resize(item.id, to: range)) }
            }
        }
    }
}

/// The tooltip of the event under the pointer, and the resize pointer over its ends. Its own
/// modifier, so that only it observes the hover.
private struct HoverFeedback: ViewModifier {
    let interaction: CalendarGridInteraction
    let labels: CalendarGridLabels

    func body(content: Content) -> some View {
        content
            .pointerStyle(style)
            .help(interaction.isDragging ? "" : interaction.hoveredItem.map(labels.summary) ?? "")
    }

    private var style: PointerStyle? {
        switch interaction.hoveredEnd {
        case nil: nil
        case .top: .frameResize(position: .top)
        case .bottom: .frameResize(position: .bottom)
        case .leading: .frameResize(position: .leading)
        case .trailing: .frameResize(position: .trailing)
        }
    }
}

/// Drops from outside the grid: a task, a message, a file. The grid only knows the types the
/// caller accepts, and hands the providers over unread.
private struct CalendarGridDrop<Surface: CalendarGridSurface>: ViewModifier {
    let context: CalendarGridContext
    let leading: (CGPoint) -> CGPoint
    let surface: () -> Surface

    func body(content: Content) -> some View {
        if context.dropTypes.isEmpty {
            content
        } else {
            content.onDrop(
                of: context.dropTypes, delegate: Delegate(context: context, leading: leading, surface: surface))
        }
    }

    private struct Delegate: DropDelegate {
        let context: CalendarGridContext
        let leading: (CGPoint) -> CGPoint
        let surface: () -> Surface

        func dropUpdated(info: DropInfo) -> DropProposal? {
            let range = range(at: info.location)
            context.interaction.dropHovers(over: range)
            return DropProposal(operation: range == nil ? .forbidden : .copy)
        }

        func dropExited(info: DropInfo) { context.interaction.dropHovers(over: nil) }

        func performDrop(info: DropInfo) -> Bool {
            context.interaction.dropHovers(over: nil)
            guard let range = range(at: info.location) else { return false }
            let providers = info.itemProviders(for: context.dropTypes)
            guard !providers.isEmpty else { return false }
            context.interaction.send(.drop(providers, at: range))
            return true
        }

        private func range(at point: CGPoint) -> CalendarGridRange? {
            surface().nearestSlot(to: leading(point)).map(context.editor.defaultRange)
        }
    }
}

/// "+N more", and the popover with the whole day.
struct CalendarMoreButton: View {
    let count: Int
    let day: CalendarGridDay
    let items: [CalendarGridItem]
    let context: CalendarGridContext

    @State private var isOpen = false
    @Environment(\.ncTheme) private var theme

    var body: some View {
        Button {
            isOpen = true
        } label: {
            Text(context.labels.more(count))
                .font(.caption.weight(theme.typography.element))
                .lineLimit(1)
                .padding(.horizontal, theme.metrics.spacing.tight)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel(context.labels.spokenMore(count, on: day.start))
        .popover(isPresented: $isOpen) {
            CalendarDayPopover(day: day, items: items, context: context) { isOpen = false }
        }
    }
}

/// Every event of one day.
struct CalendarDayPopover: View {
    let day: CalendarGridDay
    let items: [CalendarGridItem]
    let context: CalendarGridContext
    let close: () -> Void

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            Text(context.labels.listDay(day.start))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, theme.metrics.spacing.standard)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        Button {
                            close()
                            context.interaction.select(.item(item.id))
                            context.interaction.send(.open(item.id))
                        } label: {
                            CalendarEventRow(
                                item: item, day: day, isPast: context.isPast(item),
                                isSelected: context.isSelected(item), labels: context.labels)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(context.labels.spoken(item))
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: Self.maximumHeight)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(theme.metrics.spacing.standard)
        .frame(width: Self.width)
    }

    private static let width: CGFloat = 380
    private static let maximumHeight: CGFloat = 360
}
