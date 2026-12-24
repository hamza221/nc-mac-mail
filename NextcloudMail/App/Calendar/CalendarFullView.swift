// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The full calendar's content: the grid, read-only until WS-52 puts `CalendarBrowser` in its
/// place. The state it draws is the window's, so menu, toolbar and sidebar act on the same one.
struct CalendarFullView: View {
    let shell: CalendarShell
    @Bindable var view: CalendarViewState
    var now: Date?
    /// Back to mail, where there is a mail to go back to.
    var showMail: (() -> Void)?

    @State private var source: CalendarEventsSource

    init(shell: CalendarShell, view: CalendarViewState, now: Date? = nil, showMail: (() -> Void)? = nil) {
        self.shell = shell
        self.view = view
        self.now = now
        self.showMail = showMail
        _source = State(initialValue: shell.makeSource())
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
            CalendarSurface(
                shell: shell, source: source, mode: view.mode, date: view.date,
                place: .calendar(ObjectIdentifier(view)), now: now, selection: $view.selection, onIntent: handle)
        }
    }

    private func handle(_ intent: CalendarGridIntent) {
        switch intent {
        case .showDay(let date):
            view.show(shell.clock.day(of: date))
            view.show(.day)
        case .showWeek(let date):
            view.show(shell.clock.day(of: date))
            view.show(.week)
        case .reveal(let date): view.show(shell.clock.day(of: date))
        case .create: view.newEvent?()
        // WS-52. Nothing sends these before: no item can be moved and nothing can be dropped.
        case .open, .move, .resize, .drop: break
        }
    }
}

/// View picker, previous, today, next.
///
/// Every identifier starts with ``CalendarWindowBridge/toolbarPrefix``, or the item would be put
/// away with mail's.
struct CalendarToolbar: ToolbarContent {
    let view: CalendarViewState

    var body: some ToolbarContent {
        ToolbarItem(id: "calendar.view") {
            Picker("View", selection: Binding(get: { view.mode }, set: { view.show($0) })) {
                ForEach(CalendarViewState.modes, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
        }
        ToolbarItem(id: "calendar.previous") { button(.previousPage, .previous) }
        ToolbarItem(id: "calendar.today") {
            Button(CalendarCommand.today.title(in: view.mode)) { view.showToday() }
                .help(help(.today))
        }
        ToolbarItem(id: "calendar.next") { button(.nextPage, .next) }
    }

    private func button(_ symbol: MailSymbol, _ command: CalendarCommand) -> some View {
        Button {
            command.perform(in: view)
        } label: {
            symbol.view(label: .content(command.title(in: view.mode)))
        }
        .help(help(command))
    }

    private func help(_ command: CalendarCommand) -> String {
        let title = command.title(in: view.mode)
        return command.shortcut.map { "\(title) (\(NCKeyboardShortcutGlyphs.string(for: $0)))" } ?? title
    }
}

/// The button between mail and the full calendar, in the toolbar above the sidebar, where it is in
/// the same place in every layout and on both sides.
struct CalendarButton: View {
    let shell: CalendarShell
    let navigation: NavigationState

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let title = navigation.isShowingCalendar ? String(localized: "Mail") : String(localized: "Calendar")
        Button {
            if NSEvent.modifierFlags.contains(.option) {
                openWindow(value: shell.newWindow())
            } else {
                shell.toggleCalendar(navigation)
            }
        } label: {
            (navigation.isShowingCalendar ? MailSymbol.mail : .calendar).view(label: .content(title))
        }
        .help("\(title) (\(NCKeyboardShortcutGlyphs.string(for: CalendarCommand.toggleShortcut)))")
        .accessibilityHint(Text("With the Option key, opens the calendar in a new window"))
    }
}
