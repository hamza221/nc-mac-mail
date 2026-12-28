// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// Every command whose key the user can change, across the menus that hold them.
///
/// Settings ▸ Shortcuts, the shortcut list in Help and ``ShortcutStore`` all work on this one
/// list, so a command cannot be bound without also being listed and configurable
/// ([ADR-0159](../../docs/decisions/0159-shortcuts-are-configurable-and-unique.md)).
enum ShortcutCommand: Hashable, Identifiable {
    case triage(TriageAction)
    case composer(ComposerCommand)
    case zoom(ZoomCommand)
    case toggleSidebar

    struct Section: Identifiable {
        let title: String
        let commands: [ShortcutCommand]
        var id: String { title }
    }

    static var sections: [Section] {
        let general: [TriageAction] = [.search, .searchAllMail, .refresh, .printMessage]
        // Quick Action is a submenu, and a submenu holds no key.
        let messages = TriageAction.allCases.filter { $0 != .quickAction && !general.contains($0) }
        return [
            Section(
                title: String(localized: "General"),
                commands: [.composer(.newMessage), .toggleSidebar] + ZoomCommand.allCases.map(Self.zoom)
                    + general.map(Self.triage)),
            Section(title: String(localized: "Messages"), commands: messages.map(Self.triage)),
            Section(
                title: String(localized: "Composer"),
                commands: ComposerCommand.allCases.filter { $0 != .newMessage }.map(Self.composer)),
        ]
    }

    static var all: [ShortcutCommand] { sections.flatMap(\.commands) }

    /// Stored in the user's preferences, so an existing one must never change.
    var id: String {
        switch self {
        case .triage(let action): action.id
        case .composer(let command): command.id
        case .zoom(let command): command.id
        case .toggleSidebar: "toggleSidebar"
        }
    }

    var title: String {
        switch self {
        // Two items share a name because one menu item holds one key; the menu tells them apart.
        case .triage(.compose): String(localized: "New Message (Message menu)")
        case .composer(.newMessage): String(localized: "New Message (File menu)")
        case .triage(let action): action.title
        case .composer(let command): command.title
        case .zoom(let command): command.title
        case .toggleSidebar: String(localized: "Toggle Sidebar")
        }
    }

    var defaultShortcut: NCKeyboardShortcut? {
        switch self {
        case .triage(let action): action.defaultShortcut
        case .composer(let command): command.defaultShortcut
        case .zoom(let command): command.defaultShortcut
        // The key Finder, Mail and Notes use.
        case .toggleSidebar: NCKeyboardShortcut("s", modifiers: [.control, .command])
        }
    }

    /// Whether the command works while text is being typed, where a bare letter is text. The
    /// zoom commands do: the caret may be in the search field beside the message.
    var isUsedWhileTyping: Bool {
        switch self {
        case .composer, .zoom: true
        case .triage, .toggleSidebar: false
        }
    }
}

extension View {
    /// Binds the key a command has now, if it has one.
    ///
    /// For menu bar items only: the same key on a button elsewhere would be a second binding.
    func commandShortcut(_ command: ShortcutCommand?) -> some View {
        keyboardShortcut(
            command.flatMap(ShortcutStore.shared.shortcut(for:)).map {
                KeyboardShortcut($0.keyEquivalent, modifiers: $0.modifiers)
            })
    }
}
