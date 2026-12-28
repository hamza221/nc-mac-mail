// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import Observation
import SwiftUI

/// Why a key cannot be given to a command.
enum ShortcutRejection: Equatable {
    case taken(by: String)
    case reserved
    case needsCommandOrControl
    case unsupportedKey

    var message: String {
        switch self {
        case .taken(let title):
            String(format: String(localized: "This shortcut is already used by “%@”."), title)
        case .reserved:
            String(localized: "This shortcut is reserved by the app or by macOS.")
        case .needsCommandOrControl:
            String(localized: "This key needs ⌘ or ⌃ here, because it already does something without them.")
        case .unsupportedKey:
            String(localized: "This key cannot be used in a shortcut.")
        }
    }
}

/// The key each command has: the user's choice, or else the default.
///
/// Per Mac, in `UserDefaults`, and only the differences from the defaults: a default that
/// changes in a later version reaches everyone who did not choose a key of their own. Views
/// and menus read it while drawing, so a change shows at once in the menu bar, in the
/// tooltips and in Help.
@Observable
final class ShortcutStore {
    /// One for the process, because the menu bar is. A test host gets one that neither reads
    /// nor writes the developer's own choices.
    static let shared = ShortcutStore(defaults: NextcloudMailApp.isHostingTests ? nil : .standard)

    static let defaultsKey = "shortcuts.custom"

    /// By command id. A nil value is a command whose key the user removed.
    private var custom: [String: NCKeyboardShortcut?]
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        guard let stored = defaults?.dictionary(forKey: Self.defaultsKey) as? [String: String], !stored.isEmpty else {
            custom = [:]
            return
        }
        custom = ShortcutCommand.all.reduce(into: [:]) { result, command in
            guard let value = stored[command.id] else { return }
            if value.isEmpty {
                result.updateValue(nil, forKey: command.id)
            } else if let shortcut = Self.decode(value), Self.rejection(of: shortcut, for: command) == nil {
                // Older versions could assign keys now reserved by the calendar.
                result.updateValue(shortcut, forKey: command.id)
            }
        }
    }

    func shortcut(for command: ShortcutCommand) -> NCKeyboardShortcut? {
        if let chosen = custom[command.id] { return chosen }
        // A later version can bring a default the user already gave to something else. The
        // user's choice keeps the key.
        guard let shortcut = command.defaultShortcut, !custom.values.contains(shortcut) else { return nil }
        return shortcut
    }

    func isCustomized(_ command: ShortcutCommand) -> Bool { custom[command.id] != nil }

    var hasCustomizations: Bool { !custom.isEmpty }

    /// Gives `command` a key, or refuses and says why. Never takes a key from another command.
    func set(_ shortcut: NCKeyboardShortcut, for command: ShortcutCommand) -> ShortcutRejection? {
        if let rejection = Self.rejection(of: shortcut, for: command) { return rejection }
        if let owner = ShortcutCommand.all.first(where: { $0 != command && self.shortcut(for: $0) == shortcut }) {
            return .taken(by: owner.title)
        }
        if shortcut == command.defaultShortcut {
            custom.removeValue(forKey: command.id)
        } else {
            custom.updateValue(shortcut, forKey: command.id)
        }
        save()
        return nil
    }

    func clear(_ command: ShortcutCommand) {
        if command.defaultShortcut == nil {
            custom.removeValue(forKey: command.id)
        } else {
            custom.updateValue(nil, forKey: command.id)
        }
        save()
    }

    /// Back to the default, unless another command has that key by now.
    func reset(_ command: ShortcutCommand) -> ShortcutRejection? {
        if let shortcut = command.defaultShortcut { return set(shortcut, for: command) }
        clear(command)
        return nil
    }

    func resetAll() {
        custom = [:]
        save()
    }

    // MARK: - Rules

    /// Keys that already mean something in every window, and so are no one's to take.
    private static let reserved: Set<NCKeyboardShortcut> = [
        // The app and its windows
        NCKeyboardShortcut("q"), NCKeyboardShortcut(","), NCKeyboardShortcut("h"),
        NCKeyboardShortcut("h", modifiers: [.option, .command]),
        NCKeyboardShortcut("w"), NCKeyboardShortcut("w", modifiers: [.option, .command]),
        NCKeyboardShortcut("m"), NCKeyboardShortcut("m", modifiers: [.option, .command]),
        NCKeyboardShortcut("`"), NCKeyboardShortcut("f", modifiers: [.control, .command]),
        NCKeyboardShortcut("/", modifiers: [.shift, .command]),
        NCKeyboardShortcut("\\", modifiers: [.shift, .command]),
        // Editing
        NCKeyboardShortcut("z"), NCKeyboardShortcut("z", modifiers: [.shift, .command]),
        NCKeyboardShortcut("x"), NCKeyboardShortcut("c"), NCKeyboardShortcut("v"),
        NCKeyboardShortcut("v", modifiers: [.option, .shift, .command]), NCKeyboardShortcut("a"),
        // Back to the list, and switching between mail and the calendar
        NCKeyboardShortcut("["), CalendarCommand.toggleShortcut,
    ]

    /// Keys the list, the message body and keyboard navigation need for themselves (ADR-0049).
    private static let navigation: Set<Character> = Set(
        [
            KeyEquivalent.upArrow, .downArrow, .space, .tab, .return, .home, .end, .pageUp, .pageDown,
        ].map(\.character))

    private static let named: Set<Character> = navigation.union(
        [KeyEquivalent.leftArrow, .rightArrow, .delete, .deleteForward].map(\.character))

    private static func rejection(of shortcut: NCKeyboardShortcut, for command: ShortcutCommand) -> ShortcutRejection? {
        guard named.contains(shortcut.character) || isPrintable(shortcut.character) else { return .unsupportedKey }
        let needsModifier = command.isUsedWhileTyping || navigation.contains(shortcut.character)
        if needsModifier, shortcut.modifiers.isDisjoint(with: [.command, .control]) { return .needsCommandOrControl }
        // Mail and calendar can share letters, but these two commands stay live in both.
        if command == .toggleSidebar || command == .triage(.search),
            let owner = CalendarCommand.allCases.first(where: { $0.shortcut == shortcut })
        {
            return .taken(by: owner.title(in: nil))
        }
        return reserved.contains(shortcut) ? .reserved : nil
    }

    private static func isPrintable(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            // Function keys are private-use characters, and have no glyph to show.
            case .control, .privateUse, .unassigned, .spaceSeparator, .format, .nonspacingMark: false
            default: true
            }
        }
    }

    // MARK: - Storage

    private func save() {
        defaults?.set(custom.mapValues { $0.map(Self.encode) ?? "" }, forKey: Self.defaultsKey)
    }

    /// `16:a`: the modifiers' raw value, then the key.
    private static func encode(_ shortcut: NCKeyboardShortcut) -> String {
        "\(shortcut.modifiers.rawValue):\(shortcut.character)"
    }

    private static func decode(_ text: String) -> NCKeyboardShortcut? {
        let parts = text.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let modifiers = Int(parts[0]), parts[1].count == 1, let key = parts[1].first else {
            return nil
        }
        return NCKeyboardShortcut(key, modifiers: EventModifiers(rawValue: modifiers))
    }
}

extension NCKeyboardShortcut {
    /// The combination a key press stands for, or nil for a press that types nothing.
    init?(event: NSEvent) {
        let key: Character
        if let special = event.specialKey {
            // The keyboard's ⌫ sends U+007F; the menus' (`KeyEquivalent.delete`) is U+0008.
            key = special == .delete ? KeyEquivalent.delete.character : Character(special.unicodeScalar)
        } else {
            // The key without Shift or Option, which stay modifiers: ⇧1 is not "!". ⌘ stays
            // applied because some layouts change under it (Cyrillic types Latin letters).
            let command = event.modifierFlags.intersection(.command)
            guard let text = event.characters(byApplyingModifiers: command)?.lowercased(),
                text.count == 1, let character = text.first
            else { return nil }
            key = character
        }
        var modifiers: EventModifiers = []
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        self.init(key, modifiers: modifiers)
    }
}
