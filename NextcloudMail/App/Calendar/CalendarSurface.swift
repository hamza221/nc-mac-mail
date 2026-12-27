// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NextcloudUI
import SwiftUI

/// The grid with real events: the full view and the agenda panel both draw this.
///
/// It keeps its ``CalendarEventsSource`` on what is on screen and does everything the grid asks for
/// that concerns events: opening one in the quick editor, changing its time, taking a drop. Where to
/// go next is the caller's (`onIntent`).
struct CalendarSurface: View {
    let shell: CalendarShell
    let source: CalendarEventsSource
    let mode: CalendarGridMode
    let date: Date
    /// The open message's invitation, which no calendar has yet.
    var proposal: CalendarGridItem?
    /// A fixed "now" for pictures and tests.
    var now: Date?
    /// A time to scroll to when it changes.
    var reveal: DateInterval?
    @Binding var selection: CalendarGridSelection?
    /// The full view this is in: its search, and the keyboard. Nil beside mail.
    var full: CalendarViewState?
    let onIntent: (CalendarGridIntent) -> Void

    @State private var changes: CalendarChanges
    /// What was opened, in the editor or as a summary, and whether a click opened it. Closing one
    /// that was clicked clears the selection, so that a second click opens it again.
    @State private var opened: (id: CalendarGridItem.ID, byClick: Bool)?
    /// What the pointer just did to an event, so that the selection it leaves opens nothing, and the
    /// second half of a double-click does not open a page twice.
    @State private var handled: (id: CalendarGridItem.ID, at: Date)?
    /// The event whose conflict is being decided.
    @State private var deciding: Int64?
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @Environment(\.ncTheme) private var theme

    init(
        shell: CalendarShell, source: CalendarEventsSource, mode: CalendarGridMode, date: Date,
        proposal: CalendarGridItem? = nil, now: Date? = nil, reveal: DateInterval? = nil,
        selection: Binding<CalendarGridSelection?>,
        full: CalendarViewState? = nil, onIntent: @escaping (CalendarGridIntent) -> Void
    ) {
        self.shell = shell
        self.source = source
        self.mode = mode
        self.date = date
        self.proposal = proposal
        self.now = now
        self.reveal = reveal
        _selection = selection
        self.full = full
        self.onIntent = onIntent
        _changes = State(initialValue: CalendarChanges(shell: shell, isBesideMail: full == nil))
    }

    private var configuration: CalendarGridConfiguration { shell.display.configuration(shell.clock.calendar) }

    private var query: CalendarEventsQuery {
        var options = shell.display.events
        options.search = full?.search
        return CalendarEventsQuery(
            interval: CalendarGridDates(configuration).interval(for: mode, containing: date),
            timeZone: shell.clock.timeZone, logins: shell.catalog.logins, options: options)
    }

    private var items: [CalendarGridItem] {
        var items = changes.placed(source.snapshot.items)
        let waiting = Set(shell.conflicts.items.compactMap(\.objectId))
        if !waiting.isEmpty {
            for index in items.indices {
                guard let entry = source.snapshot.entries[items[index].id] else { continue }
                items[index].needsDecision = waiting.contains(entry.event.objectId)
            }
        }
        return items + [proposal, newItem].compactMap(\.self)
    }

    /// Which quick editor is this surface's.
    private var place: EventEditorPlace { full.map { .calendar(ObjectIdentifier($0)) } ?? .agenda }

    private var session: EventEditorCenter.Session? { shell.eventEditor?.quickSession(at: place) }

    /// The new event in the editor, here or in the panel above this day.
    private var newItem: CalendarGridItem? {
        let panel = place == .agenda ? shell.eventEditor?.quickSession(at: .panel) : nil
        return (session ?? panel).flatMap { $0.model.isNew ? $0.model.gridItem : nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            CalendarGridView(
                mode: mode, date: date, items: items, configuration: configuration,
                dropTypes: CalendarChanges.dropTypes(hasEditor: shell.canCreateEvents), now: now,
                focusRequest: full?.gridFocusRequests, reveal: reveal, selection: $selection, onIntent: handle
            )
            .overlayPreferenceValue(CalendarGridSelectionAnchor.self) { anchor in
                GeometryReader { proxy in popover(at: anchor.map { proxy[$0] }, in: proxy.size) }
                    .allowsHitTesting(false)
            }
            .modifier(
                CalendarChangeDialogs(
                    changes: changes, labels: CalendarGridLabels(calendar: shell.clock.calendar, locale: locale)))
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
        .onChange(of: query, initial: true) { _, new in source.show(new) }
        .onDisappear { source.stop() }
        .onChange(of: selection) { _, new in selectionChanged(new) }
        // The popover points at what is selected.
        .onChange(of: session?.id, initial: true) { _, id in
            if id != nil, let newItem { selection = .item(newItem.id) }
            // Not when another event is on its way: what is selected then is already that one.
            if id == nil, openedItem == nil, shell.eventEditor?.isOpening != true { closed() }
        }
        .onChange(of: source.snapshot) { _, new in changes.mirrorChanged(new.items) }
        .sheet(isPresented: Binding(get: { deciding != nil }, set: { if !$0 { deciding = nil } })) {
            CalendarConflictSheet(conflicts: shell.conflicts, clock: shell.clock, objectId: deciding)
        }
    }

    // MARK: - Intents

    private func handle(_ intent: CalendarGridIntent) {
        switch intent {
        case .open(let id): open(id, byClick: false)
        case .create(let range): shell.editor?.open(.new(EventSeed(at: range)), at: place)
        case .move(let id, let range): change(id, to: range, isResize: false)
        case .resize(let id, let range): change(id, to: range, isResize: true)
        case .drop(let providers, let range): Task { await changes.drop(providers, at: range) }
        case .showDay, .showWeek, .reveal: onIntent(intent)
        }
    }

    private func change(_ id: CalendarGridItem.ID, to range: CalendarGridRange, isResize: Bool) {
        handled = (id, .now)
        guard let entry = source.snapshot.entries[id], let item = source.snapshot.items.first(where: { $0.id == id })
        else { return }
        Task { await changes.change(entry, item: item, to: range, isResize: isResize) }
    }

    /// - Parameter byClick: a single click. Return and a double-click are not.
    private func open(_ id: CalendarGridItem.ID, byClick: Bool) {
        // The new event is open already: its editor selected it.
        guard id != newItem?.id else { return }
        if let handled, handled.id == id, Date.now.timeIntervalSince(handled.at) < NSEvent.doubleClickInterval {
            return
        }
        if let entry = source.snapshot.entries[id], !needsDecision(entry) {
            if let openPage = shell.taskPage(of: entry, open: { openURL($0) }) {
                handled = (id, .now)
                openPage()
                // Or a second click on the same task would change nothing, and open nothing.
                if byClick { selection = nil }
                return
            }
            if hasEditor(entry) {
                shell.editor?.open(
                    .existing(objectId: entry.event.objectId, recurrenceID: entry.event.recurrenceID), at: place)
            }
        }
        opened = (id, byClick)
    }

    private func needsDecision(_ entry: CalendarEventEntry) -> Bool {
        shell.conflicts.item(objectId: entry.event.objectId) != nil
    }

    private func hasEditor(_ entry: CalendarEventEntry) -> Bool { !entry.isTask && shell.editor != nil }

    /// A click selects an event and opens it. Moving the selection with the keyboard
    /// does not: a popover that takes the focus would end the walk at its first step.
    private func selectionChanged(_ new: CalendarGridSelection?) {
        guard case .item(let id) = new else {
            if let opened, session?.model.isNew == false, shell.eventEditor?.requestClose() == false {
                // It asks about unsaved changes, and points at its event while it does.
                selection = .item(opened.id)
            } else {
                opened = nil
            }
            return
        }
        if NSApp.currentEvent?.type != .keyDown { open(id, byClick: true) } else if opened?.id != id { opened = nil }
    }

    private func closed() {
        guard let closed = opened else { return }
        opened = nil
        if closed.byClick, selection == .item(closed.id) { selection = nil }
    }

    // MARK: - The popover

    private func popover(at frame: CGRect?, in size: CGSize) -> some View {
        // An event inside "+N more" has no place of its own in the grid.
        let frame = frame ?? CGRect(x: size.width / 2, y: size.height / 3, width: 1, height: 1)
        // The anchor is measured from the left, and an offset goes from the leading edge.
        let leading = layoutDirection == .rightToLeft ? size.width - frame.maxX : frame.minX
        return EventPopover(
            isPresented: isPopoverShown, edge: mode == .compactDay ? .leading : .trailing,
            isSticky: session?.model.isEditing == true,
            mayClose: { session == nil || shell.eventEditor?.requestClose() != false }
        ) {
            if let center = shell.eventEditor, let session {
                QuickEventEditor(center: center, model: session.model).frame(width: QuickEventEditor.popoverWidth)
            } else if let item = openedItem {
                let entry = source.snapshot.entries[item.id]
                CalendarEventSummary(
                    item: item, entry: entry, calendar: shell.clock.calendar, login: login(of: item),
                    shell: shell, links: entry.map { shell.links(for: $0) { openURL($0) } } ?? [],
                    conflict: conflict(of: entry))
            }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: leading, y: frame.minY)
        .accessibilityHidden(true)
    }

    private func conflict(of entry: CalendarEventEntry?) -> (String, () -> Void)? {
        guard let id = entry?.event.objectId, let waiting = shell.conflicts.item(objectId: id) else { return nil }
        return (
            CalendarConflictText(waiting.conflict).explanation,
            {
                opened = nil
                deciding = id
            }
        )
    }

    /// What is opened and has no editor: a task, a card, the open message's invitation, and an event
    /// whose change waits for a decision.
    private var openedItem: CalendarGridItem? {
        guard let opened else { return nil }
        if let entry = source.snapshot.entries[opened.id], hasEditor(entry), !needsDecision(entry) { return nil }
        return items.first { $0.id == opened.id }
    }

    private var isPopoverShown: Binding<Bool> {
        Binding {
            session != nil || openedItem != nil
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
