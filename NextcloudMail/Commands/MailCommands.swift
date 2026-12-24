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
///     .commands { MailCommands(context: session.triage) }
/// ```
struct MailCommands: Commands {
    let context: TriageContext

    var body: some Commands {
        // Replacing rather than adding: the standard Edit ▸ Undo drives
        // `@Environment(\.undoManager)`, which a plain `WindowGroup` leaves nil, so the
        // system item would be permanently grey while `MessageActions` held a perfectly good
        // stack (ADR-0051).
        //
        // Never disabled: focus moving into a text field does not re-evaluate this body, and a
        // greyed item would swallow ⌘Z there.
        CommandGroup(replacing: .undoRedo) {
            Button(String(localized: "Undo")) {
                if let typing = TypingUndo.manager(for: NSApp.keyWindow?.firstResponder) {
                    if typing.canUndo { typing.undo() }
                } else {
                    context.actions.undo()
                }
            }
            .keyboardShortcut("z")
            Button(String(localized: "Redo")) {
                if let typing = TypingUndo.manager(for: NSApp.keyWindow?.firstResponder) {
                    if typing.canRedo { typing.redo() }
                } else {
                    context.actions.redo()
                }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
        }

        // ⌘N replaces File ▸ New Window: a second main window is not something this app
        // offers, and ⌘N is New Message in every Mac mail client.
        //
        // The composer's items sit in the same group: macOS shows nothing placed in
        // `.saveItem` in an app without documents, so there Send and Save Draft had no menu
        // item and no key. All three are live only while a composer window is key.
        CommandGroup(replacing: .newItem) {
            NewMessageMenuItem(context: context)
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
        }

        CommandGroup(replacing: .help) {
            KeyboardShortcutsHelpButton()
        }

        CommandMenu(String(localized: "Message")) {
            MessageMenuItems(context: context)
        }

        CommandMenu(String(localized: "Format")) {
            ComposerMenuItems(commands: [.heading1, .heading2, .heading3])
            Divider()
            ComposerImageAlignmentItems()
        }

        // Only when something can answer them. `.searchable` binds `⌘F` itself, so offering a
        // second binding here while WS-11's field is on screen would leave one of the two
        // dead and no way to tell which.
        if context.search != nil {
            CommandGroup(after: .textEditing) {
                item(.search)
                item(.searchAllMail)
            }
        }
    }

    private func item(_ action: TriageAction) -> some View {
        MailMenuItem(context: context, action: action)
    }
}

/// The Message menu.
///
/// Everything that acts on the list's selection is disabled while the keys belong to something
/// else. The user can choose `⌘⌫` for Delete, and in a composer that has to clear the line
/// rather than delete the message selected in the window behind it: AppKit offers a ⌘ or ⌃ key
/// to the menu bar before the text view, and passes it on only when its item is disabled.
private struct MessageMenuItems: View {
    let context: TriageContext

    var body: some View {
        let isBlocked = !context.listTakesKeys
        item(.compose)
        Divider()
        Group {
            item(.archive)
            item(.junk, title: context.junkTitle)
            item(.delete)
            item(.move)
            Divider()
            item(.star)
            item(.unread)
            item(.important)
            Divider()
            TriageMoreItems(context: context, bindsKeys: true)
            Divider()
            item(.markAllRead)
        }
        .disabled(isBlocked)
        item(.refresh)
        Divider()
        Group {
            item(.previousMessage)
            item(.nextMessage)
        }
        .disabled(isBlocked)
    }

    private func item(_ action: TriageAction, title: String? = nil) -> some View {
        MailMenuItem(context: context, action: action, title: title)
    }
}

/// A menu bar item for an action, with its key.
private struct MailMenuItem: View {
    let context: TriageContext
    let action: TriageAction
    var title: String?

    var body: some View {
        Button(title ?? action.title) {
            Task { await context.perform(action) }
        }
        .commandShortcut(.triage(action))
        .disabled(!context.isEnabled(action))
    }
}

/// Which undo stack `⌘Z` means while text is being edited.
enum TypingUndo {
    /// The focused editor's or field's own manager; nil when the focus is not in editable
    /// text, which leaves `⌘Z` to the last mail action. Text with nothing left to undo still
    /// answers, so that typing `⌘Z` in a message never brings back an archived one.
    static func manager(for responder: NSResponder?) -> UndoManager? {
        guard let text = responder as? NSTextView, text.isEditable else { return nil }
        return text.undoManager
    }
}
