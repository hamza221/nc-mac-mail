// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit

/// The setting in force, in words, for controls that otherwise show it only when opened or
/// only as a colour or a glyph.
extension EditorSelectionState {
    var paragraphStyleTitle: String {
        if case .heading(let level) = blockKind { return String(localized: "Heading \(level)") }
        return String(localized: "Paragraph")
    }

    var fontFamilyTitle: String {
        fontFamily ?? String(localized: "Default")
    }

    var fontSizeTitle: String {
        fontSize.map(String.init) ?? String(localized: "Default")
    }

    var alignmentTitle: String {
        switch alignment {
        case .left: String(localized: "Align left")
        case .center: String(localized: "Align centre")
        case .right: String(localized: "Align right")
        case .justified: String(localized: "Justify")
        // Follows the writing direction; nothing was chosen.
        default: String(localized: "Default")
        }
    }

    /// Empty without a selected image.
    var imageDescriptionTitle: String {
        guard isImageSelected else { return "" }
        guard let imageAlt else { return String(localized: "No description") }
        return imageAlt.isEmpty ? String(localized: "Decorative image") : imageAlt
    }

    /// nil and system colours are how the editor looks, not something the user picked.
    static func title(of color: NSColor?) -> String {
        guard let color, color.type != .catalog else { return String(localized: "Default") }
        return color.accessibilityName
    }
}
