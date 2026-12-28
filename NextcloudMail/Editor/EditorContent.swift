// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit

/// What a paragraph *is*, carried as one custom attribute on every character of it.
///
/// Block identity is explicit rather than inferred from fonts and indents, so "is this a
/// heading" has a single answer for the serialiser, the toolbar state and remove-format
/// ([ADR-0073](../../docs/decisions/0073-editor-canonical-html.md)).
nonisolated struct EditorBlock: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case paragraph
        /// 1–3, or 1–6 in the web dialect; the canonical serialiser clamps the rest back to a
        /// paragraph.
        case heading(Int)
        case listItem(EditorListKind)
    }

    var kind: Kind = .paragraph
    /// Inside a `<blockquote>`. Orthogonal to the kind, so a quoted heading survives.
    var isQuoted = false
    /// How many lists a list item is nested in. Only the web dialect nests; the canonical one
    /// flattens.
    var listDepth = 0

    static let paragraph = EditorBlock()
}

nonisolated enum EditorListKind: Hashable, Sendable {
    case unordered
    case ordered
}

/// An inline image. `src` keeps the original `data:` URL byte-for-byte: the image is decoded
/// for display but never re-encoded, because a PNG round-tripped through `NSImage` is not
/// the same bytes and the round trip must be.
nonisolated struct EditorImage: Hashable, Sendable {
    var src: String
    var width: Int?
    /// Set only on an image that stands alone in its paragraph does it reach the HTML, as a
    /// `<figure>`; next to text the image is inline and, as on the web, unaligned.
    var alignment: EditorImageAlignment?
    /// `alt`, and in the web dialect `title`, `height` and inert `style`, by name.
    var attributes: [EditorAttribute] = []

    /// The description: nil when there is none, empty when the image is decorative.
    var alt: String? {
        get { attributes.first { $0.name == "alt" }?.value }
        set {
            attributes.removeAll { $0.name == "alt" }
            if let newValue { attributes.insert(EditorAttribute(name: "alt", value: newValue), at: 0) }
        }
    }
}

/// The three image styles the web composer offers (nextcloud/mail#13509). The raw value is
/// CKEditor's class on the `<figure>`: it is what reopening a draft reads the alignment
/// from, in either client, so it stays next to the inline styles that mail clients honour.
nonisolated enum EditorImageAlignment: String, CaseIterable, Hashable, Sendable {
    case left = "image-style-block-align-left"
    case center = "image-style-align-center"
    case right = "image-style-block-align-right"

    /// The web's image toolbar tooltips, as menu items.
    var title: String {
        switch self {
        case .left: String(localized: "Left Aligned Image")
        case .center: String(localized: "Centred Image")
        case .right: String(localized: "Right Aligned Image")
        }
    }

    /// How the image's paragraph draws in the editor.
    var textAlignment: NSTextAlignment {
        switch self {
        case .left: .left
        case .center: .center
        case .right: .right
        }
    }

    /// The figure's inline style, byte for byte what the web's `ImageDowncastPlugin` writes.
    var figureStyle: String {
        "margin-left:\(marginLeft);margin-right:\(marginRight);text-align:\(cssTextAlign);"
    }

    /// The img's inline style: auto margins only move a block element, and this is what
    /// keeps the alignment in clients that drop `<figure>`.
    var imageStyle: String {
        "display:block;margin-left:\(marginLeft);margin-right:\(marginRight);"
    }

    init?(_ alignment: NSTextAlignment) {
        switch alignment {
        case .left: self = .left
        case .center: self = .center
        case .right: self = .right
        default: return nil
        }
    }

    private var marginLeft: String { self == .left ? "0" : "auto" }
    private var marginRight: String { self == .right ? "0" : "auto" }

    private var cssTextAlign: String {
        switch self {
        case .left: "left"
        case .center: "center"
        case .right: "right"
        }
    }
}

extension NSAttributedString.Key {
    /// Value: ``EditorBlock``.
    nonisolated static let editorBlock = NSAttributedString.Key("NCMEditorBlock")
    /// Value: ``EditorImage``, on the attachment character it describes.
    static let editorImage = NSAttributedString.Key("NCMEditorImage")
}

extension NSAttributedString {
    /// The alignment of the image at `location` when it is a block image — the only
    /// content of a plain (not heading, not list) paragraph — and so serialises as an
    /// aligned `<figure>`. nil for an unaligned image, an inline one, or no image.
    func figureAlignment(at location: Int) -> EditorImageAlignment? {
        guard location >= 0, location < length,
            let image = attribute(.editorImage, at: location, effectiveRange: nil) as? EditorImage,
            let alignment = image.alignment,
            (attribute(.editorBlock, at: location, effectiveRange: nil) as? EditorBlock ?? .paragraph).kind
                == .paragraph
        else { return nil }
        let text = string as NSString
        let paragraph = text.substring(with: text.paragraphRange(for: NSRange(location: location, length: 0)))
        return paragraph == "\u{FFFC}" || paragraph == "\u{FFFC}\n" ? alignment : nil
    }
}

/// The fonts the fixed tag set implies, derived from one base font.
///
/// A heading carries its size in the element, so a run whose font is exactly the heading's
/// derived font emits no inline tags — the comparison happens here and only here.
struct EditorFontMetrics {
    let baseFont: NSFont

    /// The size the account settings will eventually feed in (WS-39); until then, the one
    /// the message view also uses for plain bodies.
    static let defaultBaseFont = NSFont.systemFont(ofSize: 13)

    /// CSS's default h1–h6 ratios, rounded to whole points so the px round trip is exact.
    private static let headingFactors: [CGFloat] = [2.0, 1.5, 1.17, 1.0, 0.83, 0.67]

    init(baseFont: NSFont = EditorFontMetrics.defaultBaseFont) {
        self.baseFont = baseFont
    }

    /// The font a run is expected to have in the given block when no inline tag applies.
    func font(for block: EditorBlock) -> NSFont {
        guard case .heading(let level) = block.kind, (1...6).contains(level) else { return baseFont }
        let size = (baseFont.pointSize * Self.headingFactors[level - 1]).rounded()
        let sized = NSFontManager.shared.convert(baseFont, toSize: size)
        return NSFontManager.shared.convert(sized, toHaveTrait: .boldFontMask)
    }
}

/// Gives text without a colour the system text colour, which follows light and dark mode.
///
/// AppKit draws a run with no `.foregroundColor` in black whatever the appearance. Filling
/// it in as the storage processes an edit covers typing, imports, pastes and a removed
/// colour alike. `NSColor.textColor` is a catalog colour, so it never serialises.
final class DefaultTextColor: NSObject, NSTextStorageDelegate {
    func textStorage(
        _ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange, changeInLength delta: Int
    ) {
        textStorage.enumerateAttribute(.foregroundColor, in: editedRange) { color, range, _ in
            if color == nil { textStorage.addAttribute(.foregroundColor, value: NSColor.textColor, range: range) }
        }
    }
}

/// Colour ↔ canonical `#rrggbb`, in sRGB.
///
/// Only colours the user set serialise. System colours are catalog colours — they are the
/// view's appearance, not document content — and a catalog colour returns nil here.
nonisolated enum EditorColor {
    static func css(from color: NSColor) -> String? {
        guard color.type != .catalog, let srgb = color.usingColorSpace(.sRGB) else { return nil }
        let r = Int((srgb.redComponent * 255).rounded())
        let g = Int((srgb.greenComponent * 255).rounded())
        let b = Int((srgb.blueComponent * 255).rounded())
        return String(format: "#%02x%02x%02x", r, g, b)
    }

    /// The text colour the content sets, nil for the default from ``DefaultTextColor``.
    static func chosenTextColor(in attributes: [NSAttributedString.Key: Any]) -> NSColor? {
        guard let color = attributes[.foregroundColor] as? NSColor, css(from: color) != nil else { return nil }
        return color
    }

    /// Hex, `rgb()`, `hsl()` and a few names: the shapes mail HTML actually contains. Opaque
    /// colours only; a translucent one has no canonical spelling to come back as.
    static func color(fromCSS value: String) -> NSColor? {
        let text = value.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasPrefix("#") {
            let hex = String(text.dropFirst())
            let digits: [Character]
            switch hex.count {
            case 3: digits = hex.flatMap { [$0, $0] }
            case 6: digits = Array(hex)
            default: return nil
            }
            var components: [CGFloat] = []
            for pair in stride(from: 0, to: 6, by: 2) {
                guard let byte = UInt8(String(digits[pair...pair + 1]), radix: 16) else { return nil }
                components.append(CGFloat(byte) / 255)
            }
            return NSColor(srgbRed: components[0], green: components[1], blue: components[2], alpha: 1)
        }
        guard text.hasSuffix(")"), let open = text.firstIndex(of: "(") else { return named[text] }
        // `rgb(1, 2, 3)`, `rgb(1 2 3 / 1)` and `rgba(1, 2, 3, 1)` alike.
        let parts = text[text.index(after: open)...].dropLast()
            .split(whereSeparator: { $0 == "," || $0 == "/" || $0 == " " }).map(String.init)
        guard parts.count == 3 || (parts.count == 4 && Double(parts[3]) == 1) else { return nil }
        switch text[..<open] {
        case "rgb", "rgba":
            let numbers = parts.prefix(3).compactMap { Int($0) }
            guard numbers.count == 3, numbers.allSatisfy({ (0...255).contains($0) }) else { return nil }
            return NSColor(
                srgbRed: CGFloat(numbers[0]) / 255,
                green: CGFloat(numbers[1]) / 255,
                blue: CGFloat(numbers[2]) / 255,
                alpha: 1)
        case "hsl", "hsla":
            // CKEditor's colour picker wrote these until Mail 6.
            guard let hue = Double(parts[0].replacingOccurrences(of: "deg", with: "")),
                let saturation = percentage(parts[1]), let lightness = percentage(parts[2])
            else { return nil }
            return color(hue: hue, saturation: saturation, lightness: lightness)
        default:
            return nil
        }
    }

    private static let named: [String: NSColor] = [
        "black": NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
        "white": NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        "red": NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1),
        "green": NSColor(srgbRed: 0, green: 128 / 255, blue: 0, alpha: 1),
        "blue": NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1),
        "gray": NSColor(srgbRed: 128 / 255, green: 128 / 255, blue: 128 / 255, alpha: 1),
        "grey": NSColor(srgbRed: 128 / 255, green: 128 / 255, blue: 128 / 255, alpha: 1),
    ]

    private static func percentage(_ text: String) -> Double? {
        guard text.hasSuffix("%"), let value = Double(text.dropLast()), (0...100).contains(value) else { return nil }
        return value / 100
    }

    private static func color(hue: Double, saturation: Double, lightness: Double) -> NSColor {
        let turn = hue.truncatingRemainder(dividingBy: 360)
        let degrees = turn < 0 ? turn + 360 : turn
        let amplitude = saturation * min(lightness, 1 - lightness)
        func channel(_ offset: Double) -> CGFloat {
            let k = (offset + degrees / 30).truncatingRemainder(dividingBy: 12)
            return CGFloat(lightness - amplitude * max(-1, min(k - 3, 9 - k, 1)))
        }
        return NSColor(srgbRed: channel(0), green: channel(8), blue: channel(4), alpha: 1)
    }
}

/// Layout constants for how blocks *draw* in the editor. Presentation only: none of these
/// numbers reach the serialised HTML, which reads ``EditorBlock`` instead.
nonisolated enum EditorPresentation {
    static let quoteIndent: CGFloat = 20
    static let listIndent: CGFloat = 28

    /// The paragraph style a block draws with, keeping whatever alignment and writing
    /// direction the existing style carries — those two are content, not presentation.
    static func paragraphStyle(for block: EditorBlock, merging existing: NSParagraphStyle?) -> NSParagraphStyle {
        // NSMutableParagraphStyle's mutableCopy of a style is always an NSMutableParagraphStyle.
        let style = NSMutableParagraphStyle()
        if let existing {
            style.alignment = existing.alignment
            style.baseWritingDirection = existing.baseWritingDirection
            // The table cell the paragraph is in is where it is, not how it looks.
            style.textBlocks = existing.textBlocks
        }
        style.textLists = []
        style.headIndent = 0
        style.firstLineHeadIndent = 0
        if case .listItem(let kind) = block.kind {
            let marker: NSTextList.MarkerFormat = kind == .ordered ? .decimal : .disc
            style.textLists = [NSTextList(markerFormat: marker, options: 0)]
            style.headIndent = listIndent * CGFloat(block.listDepth + 1)
            style.firstLineHeadIndent = style.headIndent
        }
        if block.isQuoted {
            style.headIndent += quoteIndent
            style.firstLineHeadIndent += quoteIndent
        }
        return style
    }
}
