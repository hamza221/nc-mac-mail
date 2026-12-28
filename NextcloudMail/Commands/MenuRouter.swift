// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI

/// A key of the third menu, as mail or as the calendar means it.
nonisolated enum MenuCommand: Hashable, Sendable {
    case mail(TriageAction)
    case calendar(CalendarCommand)

    @MainActor var shortcut: NCKeyboardShortcut? {
        switch self {
        case .mail(let action): action.shortcut
        case .calendar(let command): command.shortcut
        }
    }

    var isCalendar: Bool { if case .calendar = self { true } else { false } }
}

/// Decides, at the moment a menu item fires, what it does.
///
/// `J` is Junk in mail and the next week in the calendar. The menu changes with the window, but
/// an item can be older than what the window shows (``CalendarCommandCenter/refreshMenus()``), and
/// the wrong one would junk a message nobody sees. So an item never acts by itself: it asks
/// ``resolve(_:showingCalendar:)`` what its key means now.
@MainActor
struct MenuRouter {
    let context: TriageContext
    let shell: CalendarShell

    var calendar: CalendarViewState? { shell.commands.calendar }

    /// Mail is on screen. It is not while the calendar covers it, even when Settings or a composer
    /// is the key window.
    var isMailVisible: Bool { context.navigation?.isShowingCalendar != true }

    /// What pressing `command`'s key means. Nil: nothing here.
    static func resolve(_ command: MenuCommand, showingCalendar: Bool) -> MenuCommand? {
        guard command.isCalendar != showingCalendar else { return command }
        guard let key = command.shortcut else { return nil }
        let others: [MenuCommand] =
            showingCalendar ? CalendarCommand.allCases.map { .calendar($0) } : TriageAction.allCases.map { .mail($0) }
        return others.first { $0.shortcut == key }
    }

    func isEnabled(_ command: MenuCommand) -> Bool {
        switch command {
        case .mail(let action):
            guard calendar == nil && isMailVisible && context.isEnabled(action) else { return false }
            switch action {
            case .compose, .refresh, .printMessage, .search, .searchAllMail: return true
            default: return context.listTakesKeys
            }
        case .calendar(let command): return calendar.map(command.isEnabled) ?? false
        }
    }

    /// `⌘Z` belongs to what the window shows: the calendar's own changes, or mail's
    /// ([ADR-0206](../../docs/decisions/0206-a-drag-asks-only-when-others-notice.md)).
    var canUndo: Bool { calendar == nil ? isMailVisible && context.actions.canUndo : shell.history.canUndo }
    var canRedo: Bool { calendar == nil ? isMailVisible && context.actions.canRedo : shell.history.canRedo }

    func undo() {
        guard canUndo else { return }
        if calendar == nil { context.actions.undo() } else { shell.history.undo() }
    }

    func redo() {
        guard canRedo else { return }
        if calendar == nil { context.actions.redo() } else { shell.history.redo() }
    }

    func perform(_ pressed: MenuCommand) {
        guard let command = Self.resolve(pressed, showingCalendar: calendar != nil), isEnabled(command) else { return }
        switch command {
        case .mail(let action): Task { await context.perform(action) }
        case .calendar(let command): if let calendar { command.perform(in: calendar) }
        }
    }
}
