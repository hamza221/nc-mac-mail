// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import SwiftUI

/// View picker, previous, today, next, then the unscheduled tasks, the legend and the search field.
///
/// Every identifier starts with ``CalendarWindowBridge/toolbarPrefix``, or the item would be put
/// away with mail's.
struct CalendarToolbar: ToolbarContent {
    let shell: CalendarShell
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
        if let booking = shell.booking, booking.offersAnything {
            ToolbarItem(id: "calendar.new") { BookingNewMenu(center: booking, view: view) }
        }
        if !shell.tasks.tasks.isEmpty {
            ToolbarItem(id: "calendar.tasks") { tasksButton }
        }
        ToolbarItem(id: "calendar.legend") { CalendarLegendButton() }
        ToolbarItem(id: "calendar.search") { CalendarSearchField(view: view) }
    }

    private var tasksButton: some View {
        let isShown = view.isShowingTasks && view.search == nil
        let title = isShown ? String(localized: "Hide Unscheduled Tasks") : String(localized: "Show Unscheduled Tasks")
        return Button {
            view.isShowingTasks = !isShown
            // The two share the place beside the grid.
            view.searchText = ""
        } label: {
            MailSymbol.task.view(label: .content(title))
        }
        .help(Text(verbatim: title))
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

/// What the event styles mean.
private struct CalendarLegendButton: View {
    @State private var isOpen = false
    @Environment(\.ncTheme) private var theme

    var body: some View {
        Button {
            isOpen = true
        } label: {
            MailSymbol.info.view(label: .text("What the Styles Mean"))
        }
        .help("What the Styles Mean")
        .popover(isPresented: $isOpen) {
            CalendarGridLegend().padding(theme.metrics.spacing.loose)
        }
    }
}

/// The calendar's own search field.
///
/// Not `searchable`: the main window has mail's already, and a window shows one.
private struct CalendarSearchField: NSViewRepresentable {
    let view: CalendarViewState

    private static let width: CGFloat = 180

    func makeCoordinator() -> Coordinator { Coordinator(view: view) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = String(localized: "Search events")
        field.setAccessibilityLabel(String(localized: "Search events"))
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        context.coordinator.requests = view.searchRequests
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != view.searchText { field.stringValue = view.searchText }
        guard context.coordinator.requests != view.searchRequests else { return }
        context.coordinator.requests = view.searchRequests
        field.window?.makeFirstResponder(field)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSearchField, context: Context) -> CGSize? {
        CGSize(width: Self.width, height: nsView.intrinsicContentSize.height)
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        private let view: CalendarViewState
        var requests = 0

        init(view: CalendarViewState) {
            self.view = view
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            view.searchText = field.stringValue
        }

        /// Escape clears the field and gives the keyboard back to the grid. Return only leaves it.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.cancelOperation(_:)):
                control.stringValue = ""
                view.searchText = ""
            case #selector(NSResponder.insertNewline(_:)): break
            default: return false
            }
            view.focusGrid()
            return true
        }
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
