// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI
import Testing

@testable import NextcloudMail

@Suite("Spoken shortcuts")
@MainActor
struct SpokenShortcutTests {
    @Test(
        "keys that print as a symbol are spoken as words",
        arguments: [
            (NCKeyboardShortcut(.delete, modifiers: []), "Delete"),
            (NCKeyboardShortcut(.leftArrow, modifiers: []), "Left arrow"),
            (NCKeyboardShortcut(.return), "Command Return"),
            (NCKeyboardShortcut("+"), "Command Plus"),
            (NCKeyboardShortcut("-"), "Command Minus"),
            (NCKeyboardShortcut("["), "Command Left bracket"),
            (
                NCKeyboardShortcut("k", modifiers: [.command, .shift, .option, .control]),
                "Control Option Shift Command K"
            ),
        ])
    func spokenNames(_ shortcut: NCKeyboardShortcut, _ spoken: String) {
        #expect(shortcut.spoken == spoken)
    }

    @Test("Help lists Redo and Back to the list, and no line is spoken as a symbol")
    func helpRows() throws {
        let rows = KeyboardShortcutRow.all
        let redo = try #require(rows.first { $0.keys == "⇧⌘Z" })
        #expect(redo.accessibilityLabel == "Redo the last undone action, Shift Command Z")
        let back = try #require(rows.first { $0.keys == "⌘[" })
        #expect(back.accessibilityLabel == "Back to the list (list layout only), Command Left bracket")
        #expect(Set(rows.map(\.id)).count == rows.count)
        for row in rows {
            #expect(row.spoken.allSatisfy { $0.isASCII }, "\(row.action)")
        }
    }
}
