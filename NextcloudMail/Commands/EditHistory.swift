// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Observation
import SwiftUI

/// Which undo stack Edit ▸ Undo and Redo mean, and whether it has anything on it.
///
/// The focused text's own while someone types; the mail actions' in the window with the
/// message list; none anywhere else, so that ⌘Z in a composer never brings back a message
/// archived in the window behind it.
@Observable
final class EditHistory {
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var managerID: ObjectIdentifier?

    @ObservationIgnored private let target: @MainActor () -> UndoManager?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    /// - Parameters:
    ///   - center: a test passes its own.
    ///   - target: the stack the commands act on now; see ``TypingUndo/target(in:listWindow:mail:)``.
    init(center: NotificationCenter = .default, target: @escaping @MainActor () -> UndoManager?) {
        self.target = target
        // Focus moves without telling SwiftUI, so this also asks again after every event the
        // app has handled. The undo managers' own notifications are for the actions that
        // finish between two events, as a mail action does.
        let names: [Notification.Name] = [
            NSApplication.didUpdateNotification, NSWindow.didBecomeKeyNotification,
            .NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
    }

    func undo() {
        if let manager = target(), manager.canUndo { manager.undo() }
        refresh()
    }

    func redo() {
        if let manager = target(), manager.canRedo { manager.redo() }
        refresh()
    }

    /// Recheck focus at the moment a key fires, even if the menu has not redrawn yet.
    var currentManager: UndoManager? { target() }

    private func refresh() {
        let manager = target()
        let id = manager.map(ObjectIdentifier.init)
        if managerID != id { managerID = id }
        let canUndo = manager?.canUndo ?? false
        // Not `canRedo`: reading that one posts a checkpoint, on which a text view may end the
        // run of typing it is collecting into one undo step.
        let canRedo = (manager?.redoCount ?? 0) > 0
        if self.canUndo != canUndo { self.canUndo = canUndo }
        if self.canRedo != canRedo { self.canRedo = canRedo }
    }
}

/// Edit ▸ Undo and Redo. A `View`, so that a change of focus redraws two items and not the
/// menu bar.
struct UndoMenuItems: View {
    let router: MenuRouter

    private var history: EditHistory { router.context.editHistory }

    /// Editable text takes priority even when a calendar covers the mail window.
    private enum Target { case typing, calendar, mail, none }

    private func target(_ manager: ObjectIdentifier?) -> Target {
        if let manager, manager != ObjectIdentifier(router.context.actions.undoManager) { return .typing }
        if router.calendar != nil { return .calendar }
        return manager != nil && router.isMailVisible ? .mail : .none
    }

    private var currentTarget: Target { target(history.currentManager.map(ObjectIdentifier.init)) }

    var body: some View {
        let focused = target(history.managerID)
        Button(String(localized: "Undo")) {
            switch currentTarget {
            case .typing: history.undo()
            case .calendar, .mail: router.undo()
            case .none: break
            }
        }
        .keyboardShortcut("z")
        .disabled(focused == .none || !(focused == .calendar ? router.canUndo : history.canUndo))
        Button(String(localized: "Redo")) {
            switch currentTarget {
            case .typing: history.redo()
            case .calendar, .mail: router.redo()
            case .none: break
            }
        }
        .keyboardShortcut("z", modifiers: [.command, .shift])
        .disabled(focused == .none || !(focused == .calendar ? router.canRedo : history.canRedo))
    }
}

/// Which undo stack `⌘Z` means while text is being edited.
enum TypingUndo {
    /// The focused editor's or field's own manager; nil when the focus is not in editable
    /// text. Text with nothing left to undo still answers, so that typing `⌘Z` in a message
    /// never brings back an archived one.
    static func manager(for responder: NSResponder?) -> UndoManager? {
        guard let text = responder as? NSTextView, text.isEditable else { return nil }
        return text.undoManager
    }

    /// The typing's stack, or else the mail actions' when `window` is the message list's or a
    /// sheet on it.
    static func target(in window: NSWindow?, listWindow: NSWindow?, mail: UndoManager) -> UndoManager? {
        guard let window else { return nil }
        if let typing = manager(for: window.firstResponder) { return typing }
        return (window.sheetParent ?? window) === listWindow ? mail : nil
    }
}
