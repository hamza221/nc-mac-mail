// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI
import UniformTypeIdentifiers

/// The calendar: day, week, month, year, lists, and the compact day of the agenda panel.
///
/// Values in, intents out ([ADR-0145](../../docs/decisions/0145-the-calendar-grid-is-ours.md)).
/// The caller owns the date, the events and the selection; the grid owns layout, gestures, the
/// keyboard and VoiceOver. What it does on screen is in
/// [ux-spec.md](../../docs/product/ux-spec.md#calendar-grid-ws-48).
///
/// ```swift
/// CalendarGridView(mode: .week, date: date, items: items, selection: $selection) { intent in … }
/// ```
///
/// Ask ``CalendarGridDates/interval(for:containing:)`` which events a view needs.
struct CalendarGridView: View {
    let mode: CalendarGridMode
    let date: Date
    let items: [CalendarGridItem]
    let configuration: CalendarGridConfiguration
    /// Types that can be dropped from outside. Empty: nothing can.
    let dropTypes: [UTType]
    /// A fixed "now", for previews, screenshots and tests. Nil follows the clock.
    let fixedNow: Date?
    /// Every new value gives the grid the keyboard. Nil, as beside mail: it waits for a click.
    let focusRequest: Int?
    /// A time to scroll to when it changes, in the views that have hours. The user can scroll away.
    let reveal: DateInterval?
    @Binding var selection: CalendarGridSelection?
    let onIntent: (CalendarGridIntent) -> Void

    @State private var interaction = CalendarGridInteraction()
    @State private var cursor: CalendarGridCursor?
    @FocusState private var isFocused: Bool
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection

    init(
        mode: CalendarGridMode,
        date: Date,
        items: [CalendarGridItem],
        configuration: CalendarGridConfiguration = CalendarGridConfiguration(),
        dropTypes: [UTType] = [],
        now: Date? = nil,
        focusRequest: Int? = nil,
        reveal: DateInterval? = nil,
        selection: Binding<CalendarGridSelection?>,
        onIntent: @escaping (CalendarGridIntent) -> Void
    ) {
        self.mode = mode
        self.date = date
        self.items = items
        self.configuration = configuration
        self.dropTypes = dropTypes
        fixedNow = now
        self.focusRequest = focusRequest
        self.reveal = reveal
        _selection = selection
        self.onIntent = onIntent
    }

    var body: some View {
        Group {
            if let fixedNow {
                content(now: fixedNow)
            } else {
                // Moves the now line, and today at midnight.
                TimelineView(.everyMinute) { content(now: $0.date) }
            }
        }
        .background(.background)
        .focusable()
        .focused($isFocused)
        // The cursor and the selection's outline are the focus indicator; a ring around the
        // whole grid would say nothing about where the arrows go from.
        .focusEffectDisabled()
        // A turn later: the window takes the keyboard from what this covers in the same update.
        .task(id: focusRequest) { if focusRequest != nil { isFocused = true } }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], phases: [.down, .repeat], action: arrow)
        .onKeyPress(keys: [.tab], phases: [.down, .repeat]) { press in
            step(by: press.modifiers.contains(.shift) ? -1 : 1)
        }
        // Shift-Tab arrives as its own character.
        .onKeyPress(characters: CharacterSet(charactersIn: "\u{19}"), phases: [.down, .repeat]) { _ in step(by: -1) }
        .onKeyPress(.return, action: activate)
        .onKeyPress(.escape, action: escape)
    }

    private func content(now: Date) -> some View {
        interaction.send = onIntent
        interaction.select = { new in
            isFocused = true
            cursor = nil
            if selection != new { selection = new }
        }
        let dates = CalendarGridDates(configuration)
        // Once here, or every day and week would go through everything the caller has.
        let interval = dates.interval(for: mode, containing: date)
        let items = items.filter {
            $0.start < interval.end && ($0.end > interval.start || $0.start >= interval.start)
        }
        let context = CalendarGridContext(
            configuration: configuration, dates: dates,
            labels: CalendarGridLabels(calendar: configuration.calendar, locale: locale),
            editor: editor, now: now, selection: selection, reveal: reveal, dropTypes: dropTypes,
            interaction: interaction)
        return Group {
            switch mode {
            case .day, .week, .compactDay:
                TimeGridView(
                    days: dates.columns(for: mode, containing: date), items: items, isCompact: mode == .compactDay,
                    context: context)
            case .month:
                MonthGridView(
                    weeks: dates.monthWeeks(containing: date), month: dates.interval(for: .list, containing: date),
                    items: items, context: context)
            case .year:
                YearGridView(months: dates.months(inYearOf: date), items: items, context: context)
            case .list, .yearList:
                ListGridView(
                    interval: interval, date: date, items: items, context: context)
            }
        }
    }

    private var editor: CalendarGridEditor {
        CalendarGridEditor(calendar: configuration.calendar, step: configuration.density.minutes)
    }

    // MARK: Keyboard

    private var isDayOnly: Bool { mode == .month || mode == .year }

    private var orderedItems: [CalendarGridItem] {
        let dates = CalendarGridDates(configuration)
        return CalendarGridOrder.items(
            items, in: dates.interval(for: mode, containing: date), calendar: configuration.calendar)
    }

    private func arrow(_ press: KeyPress) -> KeyPress.Result {
        // ⌘ and ⌥ with an arrow belong to menus and to whoever contains the grid.
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        if mode.isList {
            switch press.key {
            case .upArrow: return step(by: -1)
            case .downArrow: return step(by: 1)
            default: return .ignored
            }
        }
        let isRightToLeft = layoutDirection == .rightToLeft
        let direction: CalendarGridCursor.Direction =
            switch press.key {
            case .upArrow: .up
            case .downArrow: .down
            case .leftArrow: isRightToLeft ? .forward : .backward
            default: isRightToLeft ? .backward : .forward
            }
        moveCursor(direction, extending: press.modifiers.contains(.shift))
        return .handled
    }

    private func moveCursor(_ direction: CalendarGridCursor.Direction, extending: Bool) {
        let dates = CalendarGridDates(configuration)
        let new: CalendarGridCursor
        if let current = currentCursor {
            new = current.moved(
                direction, extending: extending, dayOnly: isDayOnly, step: editor.step, dates: dates)
        } else {
            new = startingCursor(dates)
        }
        let range = editor.created(from: new.anchor, to: new.head)
        selection = .range(range)
        cursor = new
        if !dates.interval(for: mode, containing: date).contains(new.head.day, before: true) {
            onIntent(.reveal(new.head.day))
        }
        AccessibilityNotification.Announcement(
            CalendarGridLabels(calendar: configuration.calendar, locale: locale).spoken(range)
        ).post()
    }

    /// The cursor the selection stands for. Kept apart from the selection because a range does
    /// not say which end is being extended.
    private var currentCursor: CalendarGridCursor? {
        switch selection {
        case nil: return nil
        case .range(let range):
            if let cursor, editor.created(from: cursor.anchor, to: cursor.head) == range { return cursor }
            return CalendarGridCursor(
                range: range, dayOnly: isDayOnly, step: editor.step, calendar: configuration.calendar)
        case .item(let id):
            guard let item = items.first(where: { $0.id == id }) else { return nil }
            var start = item.range
            start.end = start.start
            // Bars live in the all-day area, whatever their own times.
            start.isAllDay = !TimeGridLayout.isOnTimeAxis(item)
            return CalendarGridCursor(
                range: start, dayOnly: isDayOnly, step: editor.step, calendar: configuration.calendar)
        }
    }

    private func startingCursor(_ dates: CalendarGridDates) -> CalendarGridCursor {
        let now = fixedNow ?? .now
        let interval = dates.interval(for: mode, containing: date)
        let isShowingNow = interval.contains(now, before: true)
        let day = CalendarGridDay(containing: isShowingNow ? now : date, calendar: configuration.calendar)
        let minute = isShowingNow ? CalendarGridClock(calendar: configuration.calendar).minute(of: now, in: day) : 540
        let step = Double(editor.step)
        return CalendarGridCursor(
            at: CalendarGridSlot(day: day.start, minute: isDayOnly ? nil : (minute / step).rounded(.down) * step))
    }

    /// Next or previous event. At either end the key is not ours, so focus moves on.
    private func step(by offset: Int) -> KeyPress.Result {
        let items = orderedItems
        guard !items.isEmpty else { return .ignored }
        let index: Int
        if case .item(let id) = selection, let current = items.firstIndex(where: { $0.id == id }) {
            index = current + offset
        } else {
            index = offset > 0 ? 0 : items.count - 1
        }
        guard items.indices.contains(index) else { return .ignored }
        selection = .item(items[index].id)
        AccessibilityNotification.Announcement(
            CalendarGridLabels(calendar: configuration.calendar, locale: locale).spoken(items[index])
        ).post()
        return .handled
    }

    private func activate() -> KeyPress.Result {
        switch selection {
        case nil: return .ignored
        case .item(let id): onIntent(.open(id))
        case .range(let range):
            let day = CalendarGridDay(containing: range.start, calendar: configuration.calendar)
            if mode == .year, range.end <= day.end {
                onIntent(.showDay(day.start))
            } else {
                onIntent(.create(range))
            }
        }
        return .handled
    }

    private func escape() -> KeyPress.Result {
        if interaction.cancelDrag() { return .handled }
        guard selection != nil else { return .ignored }
        selection = nil
        cursor = nil
        return .handled
    }
}

extension DateInterval {
    /// `contains` counts the end, which for days is already the next one.
    fileprivate nonisolated func contains(_ date: Date, before end: Bool) -> Bool {
        contains(date) && date < self.end
    }
}
