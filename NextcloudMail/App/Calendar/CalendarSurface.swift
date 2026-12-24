// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import SwiftUI

/// The grid with real events: the full view and the agenda panel both draw this.
///
/// It keeps its ``CalendarEventsSource`` on what is on screen, puts the quick event editor on an
/// event that is opened, and says which series are not complete. WS-52 adds what the grid's other
/// intents do.
struct CalendarSurface: View {
    let shell: CalendarShell
    let source: CalendarEventsSource
    let mode: CalendarGridMode
    let date: Date
    /// Which quick editor is this surface's.
    let place: EventEditorPlace
    /// The open message's invitation, which no calendar has yet.
    var proposal: CalendarGridItem?
    /// A fixed "now" for pictures and tests.
    var now: Date?
    @Binding var selection: CalendarGridSelection?
    /// Everything but opening an event.
    let onIntent: (CalendarGridIntent) -> Void

    /// What was opened, and whether a click opened it. Closing one that was clicked clears the
    /// selection, so that a second click opens it again.
    @State private var opened: (id: CalendarGridItem.ID, byClick: Bool)?
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    private var configuration: CalendarGridConfiguration {
        CalendarGridConfiguration(calendar: shell.clock.calendar)
    }

    private var query: CalendarEventsQuery {
        CalendarEventsQuery(
            interval: CalendarGridDates(configuration).interval(for: mode, containing: date),
            timeZone: shell.clock.timeZone, logins: shell.catalog.logins)
    }

    private var items: [CalendarGridItem] {
        source.snapshot.items + [proposal, newItem].compactMap(\.self)
    }

    private var session: EventEditorCenter.Session? { shell.eventEditor?.quickSession(at: place) }

    /// The new event in the editor, here or in the panel above this day.
    private var newItem: CalendarGridItem? {
        let panel = place == .agenda ? shell.eventEditor?.quickSession(at: .panel) : nil
        return (session ?? panel).flatMap { $0.model.isNew ? $0.model.gridItem : nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            CalendarGridView(
                mode: mode, date: date, items: items, configuration: configuration, now: now, selection: $selection
            ) { intent in
                if case .open(let id) = intent { open(id, byClick: false) } else { onIntent(intent) }
            }
            .overlayPreferenceValue(CalendarGridSelectionAnchor.self) { anchor in
                GeometryReader { proxy in popover(at: anchor.map { proxy[$0] }, in: proxy.size) }
                    .allowsHitTesting(false)
            }
            if let notice = CalendarSeriesNotice.text(for: source.snapshot.notices) {
                Divider()
                Label {
                    Text(notice)
                } icon: {
                    MailSymbol.warning.view(size: .small, label: .decorative)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(theme.metrics.spacing.tight)
            }
        }
        // The full view replaces what had the keyboard; the panel only comes beside it.
        .onChange(of: query, initial: true) { _, new in source.show(new) }
        .onDisappear { source.stop() }
        .onChange(of: selection) { _, new in selectionChanged(new) }
        // The popover points at what is selected.
        .onChange(of: session?.id, initial: true) { _, id in
            if id != nil, let newItem { selection = .item(newItem.id) }
            if id == nil, let opened, source.snapshot.entries[opened.id]?.event.details.kind == .event { closed() }
        }
    }

    private func open(_ id: CalendarGridItem.ID, byClick: Bool) {
        opened = (id, byClick)
        guard let entry = source.snapshot.entries[id], entry.event.details.kind == .event else { return }
        shell.eventEditor?.open(
            .existing(objectId: entry.event.objectId, recurrenceID: entry.event.recurrenceID), at: place)
    }

    /// A click selects an event and asks for its summary. Moving the selection with the keyboard
    /// does not: a popover that takes the focus would end the walk at its first step.
    private func selectionChanged(_ new: CalendarGridSelection?) {
        guard case .item(let id) = new else {
            opened = nil
            return
        }
        // The new event is selected by its editor.
        guard id != newItem?.id else { return }
        if NSApp.currentEvent?.type != .keyDown { open(id, byClick: true) } else if opened?.id != id { opened = nil }
    }

    private func closed() {
        guard let closed = opened else { return }
        opened = nil
        if closed.byClick, selection == .item(closed.id) { selection = nil }
    }

    private func popover(at frame: CGRect?, in size: CGSize) -> some View {
        // An event inside "+N more" has no place of its own in the grid.
        let frame = frame ?? CGRect(x: size.width / 2, y: size.height / 3, width: 1, height: 1)
        // The anchor is measured from the left, and an offset goes from the leading edge.
        let leading = layoutDirection == .rightToLeft ? size.width - frame.maxX : frame.minX
        let edge: HorizontalEdge = mode == .compactDay ? .leading : .trailing
        return EventPopover(
            isPresented: isPopoverShown, edge: edge, isSticky: session?.model.isEditing == true,
            mayClose: { session == nil || shell.eventEditor?.requestClose() != false }
        ) {
            if let center = shell.eventEditor, let session {
                QuickEventEditor(center: center, model: session.model).frame(width: QuickEventEditor.popoverWidth)
            } else if let item = readOnlyItem {
                let text = EventEditorText(calendar: shell.clock.calendar, locale: locale)
                EventViewer(
                    facts: EventFacts(
                        item: item, entry: source.snapshot.entries[item.id], login: login(of: item), text: text),
                    text: text
                )
                .frame(width: QuickEventEditor.popoverWidth - 2 * theme.metrics.spacing.comfortable)
                .padding(theme.metrics.spacing.comfortable)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: leading, y: frame.minY)
        .accessibilityHidden(true)
    }

    /// A task, or the open message's invitation: there is no editor for them.
    private var readOnlyItem: CalendarGridItem? {
        guard let opened, source.snapshot.entries[opened.id]?.event.details.kind != .event else { return nil }
        return items.first { $0.id == opened.id }
    }

    private var isPopoverShown: Binding<Bool> {
        Binding {
            session != nil || readOnlyItem != nil
        } set: { isShown in
            if !isShown { closed() }
        }
    }

    /// Which login's calendar an event is in, when there is more than one to mix up.
    private func login(of item: CalendarGridItem) -> String? {
        guard shell.catalog.logins.count > 1, let entry = source.snapshot.entries[item.id] else { return nil }
        return CalendarListSections.titles(of: shell.catalog.logins)[entry.calendar.loginId]
    }
}
