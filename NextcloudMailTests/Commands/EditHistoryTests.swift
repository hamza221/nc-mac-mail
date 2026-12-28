// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Testing

@testable import NextcloudMail

/// Edit ▸ Undo and Redo: whose history they act on, and when they are offered.
/// What has the focus, for a closure that outlives one line.
@MainActor
private final class Focus {
    var manager: UndoManager?
}

@Suite("Edit history")
@MainActor
struct EditHistoryTests {
    private final class Counter {
        var value = 0
    }

    /// A stack with one action on it that changes `counter` when undone.
    private func stack(_ counter: Counter) -> UndoManager {
        let manager = UndoManager()
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        manager.registerUndo(withTarget: counter) { counter in
            MainActor.assumeIsolated { counter.value += 1 }
        }
        manager.endUndoGrouping()
        return manager
    }

    private func window(with view: NSView = NSView()) -> NSWindow {
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return window
    }

    @Test("mail actions are undone from the list's window only, and never while text has the focus")
    func target() throws {
        let mail = UndoManager()
        let list = window()
        #expect(TypingUndo.target(in: list, listWindow: list, mail: mail) === mail)
        #expect(TypingUndo.target(in: window(), listWindow: list, mail: mail) == nil)
        #expect(TypingUndo.target(in: nil, listWindow: nil, mail: mail) == nil)

        let text = NSTextView(frame: .init(x: 0, y: 0, width: 200, height: 100))
        text.allowsUndo = true
        let writing = window(with: text)
        #expect(writing.makeFirstResponder(text))
        let typing = try #require(TypingUndo.target(in: writing, listWindow: writing, mail: mail))
        #expect(typing !== mail)
    }

    @Test("Undo is offered while the focused stack has something on it, and leaves the other alone")
    func availability() {
        let typed = Counter()
        let archived = Counter()
        let typing = stack(typed)
        let mail = stack(archived)
        let focus = Focus()
        focus.manager = typing
        let center = NotificationCenter()
        let history = EditHistory(center: center) { focus.manager }
        #expect(history.canUndo)

        history.undo()
        #expect(typed.value == 1)
        #expect(history.canUndo == false)
        // Nothing left to undo in the text, and ⌘Z again.
        history.undo()
        #expect(archived.value == 0)

        focus.manager = mail
        center.post(name: NSApplication.didUpdateNotification, object: nil)
        #expect(history.canUndo)
        focus.manager = nil
        center.post(name: NSApplication.didUpdateNotification, object: nil)
        #expect(history.canUndo == false)
    }
}
