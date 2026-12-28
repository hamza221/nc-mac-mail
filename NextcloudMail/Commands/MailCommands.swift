// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI

/// Every shortcut, in the menu bar, with its key beside it.
///
/// This is the only place a triage key is bound. A shortcut that lives in a
/// `.keyboardShortcut` modifier on a button is undiscoverable — nothing lists it, and the
/// only way to learn it is to be told — so the toolbar buttons carry the key in their
/// tooltips and the binding lives here
/// ([ux-spec.md](../../docs/product/ux-spec.md#keyboard)).
///
/// Attach it in the `App`'s scene body:
///
/// ```swift
/// WindowGroup { RootSplitView() … }
///     .commands { MailCommands(context: session.triage, shell: session.calendar) }
/// ```
///
/// The third menu follows the window: Message while mail shows, Calendar while a calendar does.
/// There is one item per key, and ``MenuRouter`` decides what it does when it fires
/// ([ADR-0202](../../docs/decisions/0202-a-key-follows-what-the-window-shows.md)).
struct MailCommands: Commands {
    let context: TriageContext
    let shell: CalendarShell

    private var router: MenuRouter { MenuRouter(context: context, shell: shell) }

    var body: some Commands {
        // Replacing rather than adding: the standard Edit ▸ Undo drives
        // `@Environment(\.undoManager)`, which a plain `WindowGroup` leaves nil, so the
        // system item would be permanently grey while `MessageActions` held a perfectly good
        // stack (ADR-0051).
        CommandGroup(replacing: .undoRedo) {
            UndoMenuItems(router: router)
        }

        // ⌘N replaces File ▸ New Window: a second main window is not something this app
        // offers, and ⌘N is New Message in every Mac mail client.
        //
        // The composer's items sit in the same group: macOS shows nothing placed in
        // `.saveItem` in an app without documents, so there Send and Save Draft had no menu
        // item and no key. All three are live only while a composer window is key.
        CommandGroup(replacing: .newItem) {
            NewMessageMenuItem(context: context)
            NewCalendarWindowMenuItem(shell: shell)
            Divider()
            CalendarFileMenuItems(shell: shell)
            Divider()
            ComposerMenuItems(commands: [.saveDraft])
            Divider()
            ComposerMenuItems(commands: [.send, .sendNow])
        }

        CommandGroup(replacing: .printItem) {
            item(.printMessage)
        }

        // Before the group rather than replacing it: Enter Full Screen is in there too.
        CommandGroup(before: .sidebar) {
            Button(ShortcutCommand.toggleSidebar.title) {
                NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
            }
            .commandShortcut(.toggleSidebar)
            Divider()
            ZoomMenuItems()
            Divider()
        }

        CommandGroup(replacing: .help) {
            KeyboardShortcutsHelpButton()
        }

        // View, above the toolbar's and the sidebar's own items.
        CommandGroup(before: .toolbar) {
            CalendarViewMenuItems(context: context, shell: shell)
            Divider()
        }

        CommandMenu(router.calendar == nil ? Text("Message") : Text("Calendar")) {
            ContextMenuItems(router: router)
            Divider()
            CalendarMenuManagementItems(shell: shell)
            EventMenuItems(shell: shell)
        }

        CommandMenu(String(localized: "Format")) {
            ComposerMenuItems(commands: [.heading1, .heading2, .heading3])
            Divider()
            ComposerImageAlignmentItems()
        }

        if context.search != nil {
            CommandGroup(after: .textEditing) {
                item(.search)
                item(.searchAllMail)
            }
        }
    }

    private func item(_ action: TriageAction) -> some View {
        MenuCommandItem(router: router, command: .mail(action), title: action.title)
    }
}

/// The third menu's items, for mail or for the calendar in front.
private struct ContextMenuItems: View {
    let router: MenuRouter

    var body: some View {
        if let calendar = router.calendar {
            command(.newEvent, calendar)
            Divider()
            command(.today, calendar)
            command(.previous, calendar)
            command(.next, calendar)
            Divider()
            command(.day, calendar)
            command(.week, calendar)
            command(.month, calendar)
            command(.year, calendar)
            command(.list, calendar)
            command(.yearList, calendar)
        } else {
            item(.compose)
            Divider()
            item(.archive)
            item(.junk)
            item(.delete)
            item(.move)
            Divider()
            item(.star)
            item(.unread)
            item(.important)
            Divider()
            TriageMoreItems(context: context, bindsKeys: true)
                .disabled(!context.listTakesKeys || !router.isMailVisible)
            Divider()
            item(.markAllRead)
            item(.refresh)
            Divider()
            item(.previousMessage)
            item(.nextMessage)
        }
    }

    private var context: TriageContext { router.context }

    private func item(_ action: TriageAction) -> some View {
        MenuCommandItem(router: router, command: .mail(action), title: context.title(of: action))
    }

    private func command(_ command: CalendarCommand, _ calendar: CalendarViewState) -> some View {
        MenuCommandItem(router: router, command: .calendar(command), title: command.title(in: calendar.mode))
    }
}

/// One item and its key. What it does is the router's to say, when it is chosen.
private struct MenuCommandItem: View {
    let router: MenuRouter
    let command: MenuCommand
    let title: String

    var body: some View {
        if let shortcut = command.shortcut {
            button.keyboardShortcut(shortcut.keyEquivalent, modifiers: shortcut.modifiers)
        } else {
            button
        }
    }

    private var button: some View {
        Button(title) { router.perform(command) }
            .disabled(!router.isEnabled(command))
    }
}

/// View ▸ Calendar (Mail while the calendar shows) and Show Agenda, for the main window.
private struct CalendarViewMenuItems: View {
    let context: TriageContext
    let shell: CalendarShell

    var body: some View {
        let isShowingCalendar = context.navigation?.isShowingCalendar == true
        Button(isShowingCalendar ? "Mail" : "Calendar") { toggleCalendar() }
            .keyboardShortcut(
                CalendarCommand.toggleShortcut.keyEquivalent, modifiers: CalendarCommand.toggleShortcut.modifiers
            )
            .disabled(!canToggle)
        Button(shell.isAgendaOpen ? "Hide Agenda" : "Show Agenda") { shell.setAgendaOpen(!shell.isAgendaOpen) }
            .disabled(isShowingCalendar || !shell.commands.isMainWindowKey || !shell.isInMail)
    }

    private var canToggle: Bool {
        guard let navigation = context.navigation, shell.commands.isMainWindowKey else { return false }
        // Always a way back, also when the last calendar is gone.
        return navigation.isShowingCalendar || shell.catalog.hasCalendars
    }

    private func toggleCalendar() {
        guard canToggle, let navigation = context.navigation else { return }
        shell.toggleCalendar(navigation)
    }
}

/// File ▸ New Calendar Window, on the day the calendar in front shows.
private struct NewCalendarWindowMenuItem: View {
    let shell: CalendarShell
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New Calendar Window") { openWindow(value: shell.newWindow()) }
            .disabled(!shell.catalog.hasCalendars)
    }
}
