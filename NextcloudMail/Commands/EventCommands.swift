// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import SwiftUI

/// What the keys do while an event is open in the editor, wherever that is: the web client's
/// Ctrl-Enter, Ctrl-D and Ctrl-Delete.
enum EventCommand: String, CaseIterable, Identifiable {
    case save
    case duplicate
    case delete

    var id: String { "event.\(rawValue)" }

    var title: String {
        switch self {
        case .save: String(localized: "Save Event")
        case .duplicate: String(localized: "Duplicate Event")
        case .delete: String(localized: "Delete Event…")
        }
    }

    var shortcut: NCKeyboardShortcut {
        switch self {
        case .save: NCKeyboardShortcut(.return)
        case .duplicate: NCKeyboardShortcut("d")
        case .delete: NCKeyboardShortcut(.delete)
        }
    }

    func isEnabled(_ center: EventEditorCenter?) -> Bool {
        guard let model = center?.session?.model else { return false }
        return switch self {
        case .save: model.canEdit
        case .duplicate: !model.isNew
        case .delete: !model.isNew && model.canEdit
        }
    }

    /// - Parameter responder: what has the keyboard.
    func perform(_ center: EventEditorCenter?, responder: NSResponder? = NSApp.keyWindow?.firstResponder) {
        // In a text `⌘⌫` deletes to the start of the line, and a menu gets the key before the text.
        if self == .delete, let text = responder as? NSTextView, text.isEditable {
            text.deleteToBeginningOfLine(nil)
            return
        }
        guard isEnabled(center), let center, let model = center.session?.model else { return }
        switch self {
        case .save: model.saveOrAsk()
        case .duplicate: center.duplicate()
        case .delete: model.askToDelete()
        }
    }
}

/// The event's items at the end of the third menu.
struct EventMenuItems: View {
    let shell: CalendarShell

    var body: some View {
        ForEach(EventCommand.allCases) { command in
            Button(command.title) { command.perform(shell.eventEditor) }
                .keyboardShortcut(command.shortcut.keyEquivalent, modifiers: command.shortcut.modifiers)
                .disabled(!command.isEnabled(shell.eventEditor))
        }
    }
}
