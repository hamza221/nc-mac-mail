// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// One line of the shortcut list.
struct KeyboardShortcutRow: Identifiable, Equatable, Sendable {
    let id: String
    /// The glyphs, as a key cap prints them: `⌘⇧F`.
    let keys: String
    let action: String
    /// How the key is spoken, because `⌘⇧F` reads as approximately nothing.
    let spoken: String

    /// The whole line as VoiceOver reads it, in one stop.
    var accessibilityLabel: String { "\(action), \(spoken)" }

    /// Everything the window lists: every action this app binds, then the keys the platform
    /// binds for it.
    ///
    /// The second group is not decoration. `↑`, `↓`, `⇧`-click and `Space` are in
    /// [ux-spec.md](../../docs/product/ux-spec.md#keyboard)'s table and they work, but they
    /// are `List`'s and the WebView's rather than ours, so they have no menu item to be
    /// discovered from and this is the only place they are written down
    /// ([ADR-0049](../../docs/decisions/0049-the-arrow-keys-stay-with-the-list.md)). Undo, Redo
    /// and Back to the List are ours, but their keys cannot be changed.
    static var all: [KeyboardShortcutRow] {
        let bound = ShortcutCommand.all.compactMap { command in
            ShortcutStore.shared.shortcut(for: command).map { shortcut in
                KeyboardShortcutRow(
                    id: command.id,
                    keys: NCKeyboardShortcutGlyphs.string(for: shortcut),
                    action: command.title,
                    spoken: shortcut.spoken
                )
            }
        }
        let calendar = CalendarCommand.allCases.compactMap { command in
            command.shortcut.map { shortcut in
                KeyboardShortcutRow(
                    id: command.id,
                    keys: NCKeyboardShortcutGlyphs.string(for: shortcut),
                    action: String(localized: "In the calendar: \(command.title(in: nil))"),
                    spoken: shortcut.spoken
                )
            }
        }
        let toggle = KeyboardShortcutRow(
            id: "calendar.toggle",
            keys: NCKeyboardShortcutGlyphs.string(for: CalendarCommand.toggleShortcut),
            action: String(localized: "Calendar, and back to mail"),
            spoken: CalendarCommand.toggleShortcut.spoken
        )
        let event = EventCommand.allCases.map { command in
            KeyboardShortcutRow(
                id: command.id,
                keys: NCKeyboardShortcutGlyphs.string(for: command.shortcut),
                action: String(localized: "In an open event: \(command.title)"),
                spoken: command.shortcut.spoken
            )
        }
        return bound + [toggle] + calendar + event + platform
    }

    static let platform: [KeyboardShortcutRow] = [
        KeyboardShortcutRow(
            id: "list.up",
            keys: "\u{2191}  \u{2193}",
            action: String(localized: "Move the selection in the list"),
            spoken: String(localized: "Up arrow, down arrow")
        ),
        KeyboardShortcutRow(
            id: "list.extend",
            keys: "\u{21E7}",
            action: String(localized: "Extend the selection when clicking"),
            spoken: String(localized: "Shift")
        ),
        KeyboardShortcutRow(
            id: "body.scroll",
            keys: "\u{2423}",
            action: String(localized: "Scroll the message body"),
            spoken: String(localized: "Space")
        ),
        KeyboardShortcutRow(
            id: "undo",
            keys: "\u{2318}Z",
            action: String(localized: "Undo the last action"),
            spoken: NCKeyboardShortcut("z").spoken
        ),
        KeyboardShortcutRow(
            id: "redo",
            keys: "\u{21E7}\u{2318}Z",
            action: String(localized: "Redo the last undone action"),
            spoken: NCKeyboardShortcut("z", modifiers: [.command, .shift]).spoken
        ),
        KeyboardShortcutRow(
            id: "list.back",
            keys: "\u{2318}[",
            action: String(localized: "Back to the list (list layout only)"),
            spoken: NCKeyboardShortcut("[").spoken
        ),
    ]
}

/// The window behind Help ▸ Keyboard Shortcuts.
///
/// Add it to the `App`'s scene body beside `WindowGroup`. It is a `Window` rather than a
/// `WindowGroup` because a second copy of a reference card is never what anyone wanted.
struct KeyboardShortcutsWindow: Scene {
    static let id = "keyboard-shortcuts"

    var body: some Scene {
        Window(String(localized: "Keyboard Shortcuts"), id: Self.id) {
            KeyboardShortcutsView()
        }
        .windowResizability(.contentSize)
        // Links are `SystemAppDelegate`'s; see the main `WindowGroup` in `NextcloudMailApp`.
        .handlesExternalEvents(matching: [])
    }
}

struct KeyboardShortcutsView: View {
    @Environment(\.ncTheme) private var theme

    var body: some View {
        ScrollView {
            rows
        }
        .frame(width: Self.width, height: 560)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            ForEach(KeyboardShortcutRow.all) { row in
                HStack(alignment: .firstTextBaseline, spacing: theme.metrics.spacing.standard) {
                    Text(row.keys)
                        .font(.body.monospaced())
                        .frame(width: Self.keyColumnWidth, alignment: .leading)
                    Text(row.action)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: row.accessibilityLabel))
                .accessibilityAddTraits(.isStaticText)
            }
        }
        .padding(theme.metrics.spacing.comfortable)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let keyColumnWidth = 72.0
    private static let width = 360.0
}

/// Help ▸ Keyboard Shortcuts. A `View` rather than a bare `Button` in `MailCommands` so that
/// it can read `openWindow` from the environment, which a `Commands` body cannot.
struct KeyboardShortcutsHelpButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(String(localized: "Keyboard Shortcuts")) {
            openWindow(id: KeyboardShortcutsWindow.id)
        }
    }
}
