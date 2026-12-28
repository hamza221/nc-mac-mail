// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit

/// Which HTML a document reads and writes
/// ([ADR-0133](../../docs/decisions/0133-the-signature-editor-speaks-the-web-editors-html.md)).
nonisolated enum EditorDialect: Sendable {
    /// The composer's fixed tag set (ADR-0073): nothing in it can refer to a remote resource.
    case canonical
    /// What the web client's CKEditor keeps: tables, remote images, any font or colour value.
    /// For content that is stored and edited in both clients, which today is the signature.
    case web
}

/// An attribute kept as it was written.
nonisolated struct EditorAttribute: Hashable, Sendable {
    var name: String
    var value: String

    static func html(_ attributes: [EditorAttribute]) -> String {
        attributes.map { " \($0.name)=\"\(HTMLEntities.escapeAttribute($0.value))\"" }.joined()
    }
}

/// CSS as written, beside what it was drawn as. The written form is used again only while the
/// text still looks that way, so a change from the toolbar needs no knowledge of it.
nonisolated struct EditorRawValue: Hashable, Sendable {
    var css: String
    /// nil when the value could not be drawn.
    var rendered: String?
}

nonisolated struct EditorInlineStyle: Hashable, Sendable {
    var color: EditorRawValue?
    var background: EditorRawValue?
    var family: EditorRawValue?
    var size: EditorRawValue?
}

/// A link with the attributes the web editor keeps on it.
nonisolated struct EditorLink: Hashable, Sendable {
    var href: String
    var attributes: [EditorAttribute] = []
}

extension NSAttributedString.Key {
    /// ``EditorInlineStyle``, on every run whose CSS has more to say than its attributes.
    static let editorStyle = NSAttributedString.Key("NCMEditorStyle")
    /// ``EditorLink``, beside `.link`.
    static let editorLink = NSAttributedString.Key("NCMEditorLink")
    /// Inline elements without an attribute of their own, outermost first: `["small", "code"]`.
    static let editorTags = NSAttributedString.Key("NCMEditorTags")
    /// Marks the attachment character that stands for an `<hr>`.
    static let editorRule = NSAttributedString.Key("NCMEditorRule")
}

// MARK: - Tables

/// A table's markup, held by the text blocks its cells' paragraphs share. AppKit lays the
/// table out and keeps typing inside a cell; the shape itself is not editable, as on the web.
nonisolated final class EditorTable: NSTextTable {
    struct Cell {
        var tag: String
        var attributes: [EditorAttribute]
        var column: Int
    }

    struct Row {
        /// `thead`, `tbody` or `tfoot`.
        var section: String
        var attributes: [EditorAttribute]
        var cells: [Cell] = []
    }

    var attributes: [EditorAttribute] = []
    var rows: [Row] = []
}

extension NSParagraphStyle {
    /// The cells the paragraph sits in, outermost first.
    var tableCells: [NSTextTableBlock] {
        textBlocks.compactMap { block in
            guard let cell = block as? NSTextTableBlock, cell.table is EditorTable else { return nil }
            return cell
        }
    }
}

// MARK: - Values

/// Reading and drawing the CSS the web editor keeps.
enum WebCSS {
    static let tableAttributes: Set<String> = [
        "style", "width", "height", "align", "valign", "bgcolor", "border", "cellpadding", "cellspacing", "colspan",
        "rowspan", "dir",
    ]

    /// Declarations in order, without any that could fetch or run something.
    static func declarations(in style: String) -> [(name: String, value: String)] {
        style.split(separator: ";").compactMap { declaration in
            guard let colon = declaration.firstIndex(of: ":") else { return nil }
            let name = declaration[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = declaration[declaration.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !value.isEmpty, isInert(value) else { return nil }
            return (name, value)
        }
    }

    static func isInert(_ value: String) -> Bool {
        let text = value.lowercased()
        return !["url(", "image-set(", "expression(", "javascript:", "@import", "\\", "/*"].contains(
            where: text.contains)
    }

    /// The tag's attributes named in `allowed`, by name, with `style` reduced to inert
    /// declarations.
    static func attributes(
        of tag: HTMLStartTag, allowed: Set<String>, droppingStyles: Set<String> = []
    )
        -> [EditorAttribute]
    {
        tag.attributes.compactMap { attribute in
            guard allowed.contains(attribute.name), let value = attribute.value else { return nil }
            guard attribute.name == "style" else { return EditorAttribute(name: attribute.name, value: value) }
            let style = declarations(in: value).filter { !droppingStyles.contains($0.name) }
                .map { "\($0.name):\($0.value)" }.joined(separator: ";")
            return style.isEmpty ? nil : EditorAttribute(name: "style", value: style)
        }
        .sorted { $0.name < $1.name }
    }

    /// Any scheme but the ones that run something, as the web editor keeps `sip:` and `www.…`.
    static func isSafeLink(_ href: String) -> Bool {
        let compact = href.lowercased().filter { !$0.isWhitespace && !$0.isNewline && $0.asciiValue != 0 }
        return !compact.isEmpty && !["javascript:", "vbscript:", "data:", "file:"].contains(where: compact.hasPrefix)
    }

    static func pixels(_ value: String?) -> Int? {
        guard var text = value?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        if text.hasSuffix("px") { text.removeLast(2) }
        guard let number = Double(text), (1...10_000).contains(number) else { return nil }
        return Int(number.rounded())
    }

    static func color(_ css: String) -> NSColor? {
        if let color = EditorColor.color(fromCSS: css) { return color }
        // A translucent colour draws opaque; the written value is what goes out.
        let text = css.lowercased()
        guard text.hasPrefix("rgba(") || text.hasPrefix("hsla(") || text.contains("/") || text.hasPrefix("#"),
            let open = text.firstIndex(of: "("), text.hasSuffix(")")
        else { return nil }
        let parts = text[text.index(after: open)...].dropLast()
            .split(whereSeparator: { $0 == "," || $0 == "/" || $0 == " " })
        guard parts.count == 4 else { return nil }
        return EditorColor.color(fromCSS: "\(text.prefix(3))(\(parts.prefix(3).joined(separator: ",")))")
    }

    /// CSS sizes in points, one px to a point as everywhere in the editor.
    static func fontSize(_ css: String, base: CGFloat) -> CGFloat? {
        let text = css.lowercased().trimmingCharacters(in: .whitespaces)
        let keywords: [String: CGFloat] = [
            "xx-small": 0.6, "x-small": 0.75, "small": 0.89, "medium": 1, "large": 1.2, "x-large": 1.5, "xx-large": 2,
            "smaller": 0.83, "larger": 1.2,
        ]
        let size: CGFloat
        if let factor = keywords[text] {
            size = base * factor
        } else {
            let units: [(suffix: String, scale: CGFloat)] = [
                ("px", 1), ("pt", 4 / 3), ("rem", base), ("em", base), ("%", base / 100),
            ]
            guard let unit = units.first(where: { text.hasSuffix($0.suffix) }),
                let number = Double(text.dropLast(unit.suffix.count).trimmingCharacters(in: .whitespaces))
            else { return nil }
            size = CGFloat(number) * unit.scale
        }
        return (4...200).contains(size) ? size.rounded() : nil
    }

    /// The first family of the list this Mac has.
    static func family(_ css: String, on font: NSFont) -> NSFont? {
        let generic = ["serif": "Times New Roman", "monospace": "Menlo", "cursive": "Snell Roundhand"]
        for name in css.split(separator: ",") {
            let family = name.trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
            let target = generic[family.lowercased()] ?? family
            guard NSFontManager.shared.availableMembers(ofFontFamily: target)?.isEmpty == false else { continue }
            return NSFontManager.shared.convert(font, toFamily: target)
        }
        return nil
    }

    /// `<font size>`, as CKEditor turns it into CSS.
    static func fontSize(ofFontTag size: String) -> String? {
        let names = ["x-small", "small", "medium", "large", "x-large", "xx-large", "xxx-large"]
        guard let index = Int(size), names.indices.contains(index - 1) else { return nil }
        return names[index - 1]
    }
}

// MARK: - Stand-ins the editor draws

enum WebMarkupArt {
    /// A remote image is never fetched here: nothing outside the database draws in this app,
    /// and fetching would tell the sender's server about it. The box keeps its place.
    static func remoteImage(alt: String?, width: Int?, height: Int?) -> NSImage {
        let label = alt.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Remote image")
        let size = CGSize(width: CGFloat(min(width ?? 120, 1_000)), height: CGFloat(min(height ?? 32, 1_000)))
        return NSImage(size: size, flipped: false) { rect in
            NSColor.quaternaryLabelColor.setFill()
            rect.fill()
            NSColor.tertiaryLabelColor.setStroke()
            NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingTail
            let text = NSAttributedString(
                string: label,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: style,
                ])
            let height = min(text.size().height, rect.height)
            text.draw(in: CGRect(x: 2, y: rect.midY - height / 2, width: max(0, rect.width - 4), height: height))
            return true
        }
    }

    /// The same box with the image's new description in it; nil for an image drawn as itself.
    static func redrawn(_ attachment: NSTextAttachment, for image: EditorImage) -> NSTextAttachment? {
        guard image.src.range(of: "data:", options: [.anchored, .caseInsensitive]) == nil,
            let size = attachment.naturalSize
        else { return nil }
        let redrawn = NSTextAttachment()
        redrawn.image = remoteImage(alt: image.alt, width: Int(size.width), height: Int(size.height))
        redrawn.bounds = attachment.bounds
        return redrawn
    }

    static func rule() -> NSImage {
        NSImage(size: CGSize(width: 440, height: 9), flipped: false) { rect in
            NSColor.separatorColor.setFill()
            CGRect(x: rect.minX, y: rect.midY, width: rect.width, height: 1).fill()
            return true
        }
    }
}

/// Draws list markers, which TextKit 1 leaves to the text and TextKit 2 draws itself.
nonisolated final class ListMarkerLayoutManager: NSLayoutManager {
    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, storage.length > 0 else { return }
        let string = storage.string as NSString
        let shown = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        var location = string.paragraphRange(for: NSRange(location: shown.location, length: 0)).location
        while location < min(NSMaxRange(shown), storage.length) {
            let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
            if let block = storage.attribute(.editorBlock, at: location, effectiveRange: nil) as? EditorBlock,
                case .listItem(let kind) = block.kind
            {
                let marker = kind == .unordered ? "•" : "\(Self.ordinal(at: location, block: block, in: storage))."
                draw(marker, before: location, in: storage, origin: origin)
            }
            location = NSMaxRange(paragraph)
        }
    }

    private func draw(_ marker: String, before location: Int, in storage: NSTextStorage, origin: NSPoint) {
        let glyph = glyphIndexForCharacter(at: location)
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let position = self.location(forGlyphAt: glyph)
        let font = storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 13)
        let text = NSAttributedString(string: marker, attributes: [.font: font, .foregroundColor: NSColor.textColor])
        let baseline = origin.y + line.minY + position.y
        text.draw(
            at: NSPoint(x: origin.x + line.minX + position.x - text.size().width - 6, y: baseline - font.ascender))
    }

    /// The item's number: the items of its list before it, deeper ones skipped.
    static func ordinal(at location: Int, block: EditorBlock, in storage: NSAttributedString) -> Int {
        let string = storage.string as NSString
        let cells = blocks(at: location, in: storage)
        var ordinal = 1
        var start = location
        while start > 0 {
            start = string.paragraphRange(for: NSRange(location: start - 1, length: 0)).location
            guard let other = storage.attribute(.editorBlock, at: start, effectiveRange: nil) as? EditorBlock,
                case .listItem(let kind) = other.kind, other.isQuoted == block.isQuoted,
                other.listDepth >= block.listDepth, blocks(at: start, in: storage) == cells
            else { break }
            if other.listDepth > block.listDepth { continue }
            guard .listItem(kind) == block.kind else { break }
            ordinal += 1
        }
        return ordinal
    }

    private static func blocks(at location: Int, in storage: NSAttributedString) -> [ObjectIdentifier] {
        let style = storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
        return (style?.textBlocks ?? []).map(ObjectIdentifier.init)
    }
}
