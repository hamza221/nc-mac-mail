// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The full calendar's content: the grid, and beside it what was found or what has no date yet.
/// The state it draws is the window's, so menu, toolbar and sidebar act on the same one
/// ([ux-spec.md](../../../docs/product/ux-spec.md#working-in-the-calendar-ws-52)).
struct CalendarBrowser: View {
    let shell: CalendarShell
    @Bindable var view: CalendarViewState
    var now: Date?
    /// Back to mail, where there is a mail to go back to.
    var showMail: (() -> Void)?

    @State private var source: CalendarEventsSource
    @State private var search: EventSearch

    init(shell: CalendarShell, view: CalendarViewState, now: Date? = nil, showMail: (() -> Void)? = nil) {
        self.shell = shell
        self.view = view
        self.now = now
        self.showMail = showMail
        _source = State(initialValue: shell.makeSource())
        _search = State(initialValue: shell.makeSearch())
    }

    var body: some View {
        if shell.catalog.isLoaded, !shell.catalog.hasCalendars {
            ContentUnavailableView {
                Label {
                    Text("No calendars")
                } icon: {
                    MailSymbol.calendar.view(size: .large, label: .decorative)
                }
            } description: {
                Text("Calendars of your Nextcloud accounts appear here.")
            } actions: {
                if let showMail { Button("Back to Mail", action: showMail) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 0) {
                CalendarSurface(
                    shell: shell, source: source, mode: view.mode, date: view.date, now: now,
                    selection: $view.selection, full: view, onIntent: handle
                )
                .frame(maxWidth: .infinity)
                if view.search != nil {
                    Divider()
                    EventSearchPanel(shell: shell, view: view, search: search)
                } else if view.isShowingTasks, !shell.tasks.tasks.isEmpty {
                    Divider()
                    UnscheduledTasksPanel(shell: shell) { view.isShowingTasks = false }
                }
            }
            .onChange(of: query, initial: true) { _, new in search.show(new) { shell.clock.now } }
        }
    }

    private var query: EventSearch.Query? {
        view.search.map {
            EventSearch.Query(terms: $0, logins: shell.catalog.logins, zone: shell.clock.timeZone)
        }
    }

    /// Where to go. Everything about events is the surface's.
    private func handle(_ intent: CalendarGridIntent) {
        switch intent {
        case .showDay(let date):
            view.show(shell.clock.day(of: date))
            view.show(.day)
        case .showWeek(let date):
            view.show(shell.clock.day(of: date))
            view.show(.week)
        case .reveal(let date): view.show(shell.clock.day(of: date))
        case .create, .open, .move, .resize, .drop: break
        }
    }
}
