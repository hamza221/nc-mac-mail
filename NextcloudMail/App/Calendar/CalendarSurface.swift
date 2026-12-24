// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import SwiftUI

/// The grid with real events: the full view and the agenda panel both draw this.
///
/// It keeps its ``CalendarEventsSource`` on what is on screen, shows the summary of an event that
/// is opened, and says which series are not complete. WS-52 adds what the grid's other intents do.
struct CalendarSurface: View {
    let shell: CalendarShell
    let source: CalendarEventsSource
    let mode: CalendarGridMode
    let date: Date
    /// The open message's invitation, which no calendar has yet.
    var proposal: CalendarGridItem?
    /// A fixed "now" for pictures and tests.
    var now: Date?
    @Binding var selection: CalendarGridSelection?
    /// Everything but opening an event.
    let onIntent: (CalendarGridIntent) -> Void

    /// The event whose summary is open, and whether a click opened it. Closing one that was
    /// clicked clears the selection, so that a second click opens it again.
    @State private var opened: (id: CalendarGridItem.ID, byClick: Bool)?
    @Environment(\.layoutDirection) private var layoutDirection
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
        source.snapshot.items + (proposal.map { [$0] } ?? [])
    }

    var body: some View {
        VStack(spacing: 0) {
            CalendarGridView(
                mode: mode, date: date, items: items, configuration: configuration,
                dropTypes: MessageDrop.types(shell), now: now, selection: $selection
            ) { intent in
                switch intent {
                case .open(let id): opened = (id, false)
                case .drop(let providers, let range) where MessageDrop.accept(providers, at: range, in: shell): break
                default: onIntent(intent)
                }
            }
            .overlayPreferenceValue(CalendarGridSelectionAnchor.self) { anchor in
                GeometryReader { proxy in summary(at: anchor.map { proxy[$0] }, in: proxy.size) }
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
    }

    /// A click selects an event and asks for its summary. Moving the selection with the keyboard
    /// does not: a popover that takes the focus would end the walk at its first step.
    private func selectionChanged(_ new: CalendarGridSelection?) {
        guard case .item(let id) = new else {
            opened = nil
            return
        }
        if NSApp.currentEvent?.type != .keyDown { opened = (id, true) } else if opened?.id != id { opened = nil }
    }

    private func summary(at frame: CGRect?, in size: CGSize) -> some View {
        // An event inside "+N more" has no place of its own in the grid.
        let frame = frame ?? CGRect(x: size.width / 2, y: size.height / 3, width: 1, height: 1)
        // The anchor is measured from the left, and an offset goes from the leading edge.
        let leading = layoutDirection == .rightToLeft ? size.width - frame.maxX : frame.minX
        return EventPopover(isPresented: isSummaryShown, edge: mode == .compactDay ? .leading : .trailing) {
            if let item = openedItem {
                CalendarEventSummary(
                    item: item, entry: source.snapshot.entries[item.id], calendar: shell.clock.calendar,
                    login: login(of: item), shell: shell)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: leading, y: frame.minY)
        .accessibilityHidden(true)
    }

    private var openedItem: CalendarGridItem? {
        opened.flatMap { opened in items.first { $0.id == opened.id } }
    }

    private var isSummaryShown: Binding<Bool> {
        Binding {
            openedItem != nil
        } set: { isShown in
            guard !isShown, let closed = opened else { return }
            opened = nil
            if closed.byClick, selection == .item(closed.id) { selection = nil }
        }
    }

    /// Which login's calendar an event is in, when there is more than one to mix up.
    private func login(of item: CalendarGridItem) -> String? {
        guard shell.catalog.logins.count > 1, let entry = source.snapshot.entries[item.id] else { return nil }
        return CalendarListSections.titles(of: shell.catalog.logins)[entry.calendar.loginId]
    }
}
