// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

extension NCKeyboardShortcut {
    /// The keys in words: "Shift Command Return".
    ///
    /// `NCKeyboardShortcutGlyphs.accessibilityDescription` spells the modifiers out but ends
    /// in the key's glyph, and VoiceOver passes over `⌫` and most punctuation in silence.
    var spoken: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append(String(localized: "Control")) }
        if modifiers.contains(.option) { parts.append(String(localized: "Option")) }
        if modifiers.contains(.shift) { parts.append(String(localized: "Shift")) }
        if modifiers.contains(.command) { parts.append(String(localized: "Command")) }
        parts.append(Self.spokenName(of: character))
        return parts.joined(separator: " ")
    }

    private static func spokenName(of key: Character) -> String {
        switch key {
        case KeyEquivalent.return.character: String(localized: "Return")
        case KeyEquivalent.tab.character: String(localized: "Tab")
        case KeyEquivalent.space.character: String(localized: "Space")
        case KeyEquivalent.delete.character: String(localized: "Delete")
        case KeyEquivalent.deleteForward.character: String(localized: "Forward delete")
        case KeyEquivalent.escape.character: String(localized: "Escape")
        case KeyEquivalent.upArrow.character: String(localized: "Up arrow")
        case KeyEquivalent.downArrow.character: String(localized: "Down arrow")
        case KeyEquivalent.leftArrow.character: String(localized: "Left arrow")
        case KeyEquivalent.rightArrow.character: String(localized: "Right arrow")
        case KeyEquivalent.home.character: String(localized: "Home")
        case KeyEquivalent.end.character: String(localized: "End")
        case KeyEquivalent.pageUp.character: String(localized: "Page up")
        case KeyEquivalent.pageDown.character: String(localized: "Page down")
        case "+": String(localized: "Plus")
        case "-": String(localized: "Minus")
        case "=": String(localized: "Equals")
        case "[": String(localized: "Left bracket")
        case "]": String(localized: "Right bracket")
        case ",": String(localized: "Comma")
        case ".": String(localized: "Period")
        case ";": String(localized: "Semicolon")
        case ":": String(localized: "Colon")
        case "/": String(localized: "Slash")
        case "\\": String(localized: "Backslash")
        case "'": String(localized: "Apostrophe")
        case "`": String(localized: "Grave accent")
        default: String(key).uppercased()
        }
    }
}
