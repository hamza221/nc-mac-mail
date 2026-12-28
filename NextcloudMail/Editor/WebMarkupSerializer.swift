// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit

/// Attributed string → HTML for ``EditorDialect/web``, in the shape the web editor writes:
/// paragraphs carry `margin:0`, because each line of a signature is a paragraph and mail
/// clients would otherwise put a blank line between every two.
struct WebMarkupSerializer {
    static func html(from text: NSAttributedString, baseFont: NSFont) -> String {
        let serializer = WebMarkupSerializer(text: text, metrics: EditorFontMetrics(baseFont: baseFont))
        var paragraphs = serializer.split()
        // The line the importer puts after a table, still untouched.
        if let last = paragraphs.last, paragraphs.count > 1, last.range.length == 0, last.cells.isEmpty,
            last.block == .paragraph, paragraphs[paragraphs.count - 2].cells.isEmpty == false
        {
            paragraphs.removeLast()
        }
        return serializer.content(paragraphs[...], depth: 0)
    }

    private struct Paragraph {
        var range: NSRange
        var block: EditorBlock
        var style: NSParagraphStyle?
        var cells: [NSTextTableBlock]
    }

    private let text: NSAttributedString
    private let metrics: EditorFontMetrics

    private func split() -> [Paragraph] {
        let string = text.string as NSString
        var paragraphs: [Paragraph] = []
        var location = 0
        while true {
            let newline = string.range(
                of: "\n", options: [], range: NSRange(location: location, length: string.length - location))
            let end = newline.location == NSNotFound ? string.length : newline.location
            // An empty paragraph's attributes live on its separator.
            let attributes = location < string.length ? text.attributes(at: location, effectiveRange: nil) : [:]
            let style = attributes[.paragraphStyle] as? NSParagraphStyle
            paragraphs.append(
                Paragraph(
                    range: NSRange(location: location, length: end - location),
                    block: attributes[.editorBlock] as? EditorBlock ?? .paragraph, style: style,
                    cells: style?.tableCells ?? []))
            if newline.location == NSNotFound { return paragraphs }
            location = newline.location + 1
        }
    }

    // MARK: - Structure

    /// Paragraphs that share the first `depth` cells: tables one level down, and the rest.
    private func content(_ paragraphs: ArraySlice<Paragraph>, depth: Int) -> String {
        var out = ""
        var index = paragraphs.startIndex
        while index < paragraphs.endIndex {
            let table = paragraphs[index].cells.count > depth ? paragraphs[index].cells[depth].table : nil
            var end = index + 1
            while end < paragraphs.endIndex,
                (paragraphs[end].cells.count > depth ? paragraphs[end].cells[depth].table : nil) === table
            {
                end += 1
            }
            if let table = table as? EditorTable {
                out += html(of: table, paragraphs[index..<end], depth: depth)
            } else {
                out += flow(paragraphs[index..<end])
            }
            index = end
        }
        return out
    }

    private func html(of table: EditorTable, _ paragraphs: ArraySlice<Paragraph>, depth: Int) -> String {
        var contents: [[Int]: [Paragraph]] = [:]
        for paragraph in paragraphs {
            let cell = paragraph.cells[depth]
            contents[[cell.startingRow, cell.startingColumn], default: []].append(paragraph)
        }
        var out = "<table\(EditorAttribute.html(table.attributes))>"
        var section: String?
        for (index, row) in table.rows.enumerated() {
            // Deleting all of a row's text with the row selected takes the row away.
            guard row.cells.contains(where: { contents[[index, $0.column]] != nil }) else { continue }
            if section != row.section {
                if let section { out += "</\(section)>" }
                out += "<\(row.section)>"
                section = row.section
            }
            out += "<tr\(EditorAttribute.html(row.attributes))>"
            for cell in row.cells {
                let inner = contents[[index, cell.column]].map { content($0[...], depth: depth + 1) }
                out += "<\(cell.tag)\(EditorAttribute.html(cell.attributes))>"
                out += (inner ?? Self.emptyParagraph) + "</\(cell.tag)>"
            }
            out += "</tr>"
        }
        if let section { out += "</\(section)>" }
        return out + "</table>"
    }

    private static let emptyParagraph = "<p style=\"margin:0;\">&nbsp;</p>"

    private func flow(_ paragraphs: ArraySlice<Paragraph>) -> String {
        var out = ""
        var lists: [EditorListKind] = []
        var isQuoted = false

        func closeLists(to count: Int) {
            while lists.count > count { out += lists.removeLast() == .ordered ? "</li></ol>" : "</li></ul>" }
        }

        for paragraph in paragraphs {
            if paragraph.block.isQuoted != isQuoted {
                closeLists(to: 0)
                out += isQuoted ? "</blockquote>" : "<blockquote>"
                isQuoted.toggle()
            }
            guard case .listItem(let kind) = paragraph.block.kind else {
                closeLists(to: 0)
                out += element(for: paragraph)
                continue
            }
            // A list can only be one level deeper than the item it hangs off.
            let depth = min(paragraph.block.listDepth, lists.count)
            closeLists(to: depth + 1)
            if lists.count == depth + 1 {
                if lists.last == kind { out += "</li>" } else { closeLists(to: depth) }
            }
            if lists.count == depth {
                out += kind == .ordered ? "<ol>" : "<ul>"
                lists.append(kind)
            }
            out += "<li\(attributes(of: paragraph, margin: false))>" + inline(paragraph.range, in: paragraph)
        }
        closeLists(to: 0)
        return out + (isQuoted ? "</blockquote>" : "")
    }

    private func element(for paragraph: Paragraph) -> String {
        if paragraph.range.length == 1, let alignment = text.figureAlignment(at: paragraph.range.location),
            let image = text.attribute(.editorImage, at: paragraph.range.location, effectiveRange: nil) as? EditorImage
        {
            return figure(image, alignment: alignment, at: paragraph)
        }
        var out = ""
        var start = paragraph.range.location
        // A rule is a block of its own, whatever was typed beside it.
        text.enumerateAttribute(.editorRule, in: paragraph.range) { value, range, _ in
            guard value != nil else { return }
            if range.location > start {
                out += line(NSRange(location: start, length: range.location - start), in: paragraph)
            }
            let characters = (text.string as NSString).substring(with: range)
            out += String(repeating: "<hr>", count: characters.filter { $0 == "\u{FFFC}" }.count)
            let typed = characters.replacingOccurrences(of: "\u{FFFC}", with: "")
            if !typed.isEmpty {
                out += "<p style=\"margin:0;\">\(Self.escape(typed, startsLine: true, endsLine: true))</p>"
            }
            start = NSMaxRange(range)
        }
        if start < NSMaxRange(paragraph.range) || out.isEmpty {
            out += line(NSRange(location: start, length: NSMaxRange(paragraph.range) - start), in: paragraph)
        }
        return out
    }

    private func line(_ range: NSRange, in paragraph: Paragraph) -> String {
        let tag: String
        if case .heading(let level) = paragraph.block.kind, (1...6).contains(level) {
            tag = "h\(level)"
        } else {
            tag = "p"
        }
        let content = inline(range, in: paragraph)
        return
            "<\(tag)\(attributes(of: paragraph, margin: tag == "p"))>\(content.isEmpty ? "&nbsp;" : content)</\(tag)>"
    }

    private func attributes(of paragraph: Paragraph, margin: Bool) -> String {
        var style = margin ? "margin:0;" : ""
        switch paragraph.style?.alignment {
        case .left: style += "text-align:left;"
        case .center: style += "text-align:center;"
        case .right: style += "text-align:right;"
        case .justified: style += "text-align:justify;"
        default: break
        }
        var out = style.isEmpty ? "" : " style=\"\(style)\""
        switch paragraph.style?.baseWritingDirection {
        case .rightToLeft: out += " dir=\"rtl\""
        case .leftToRight: out += " dir=\"ltr\""
        default: break
        }
        return out
    }

    // MARK: - Images

    private func figure(_ image: EditorImage, alignment: EditorImageAlignment, at paragraph: Paragraph) -> String {
        let link = wrappers(at: paragraph.range.location, in: paragraph).first { $0.close == "</a>" }
        return "<figure class=\"image \(alignment.rawValue)\" style=\"\(alignment.figureStyle)\">"
            + (link?.open ?? "") + Self.tag(for: image, style: alignment.imageStyle) + (link?.close ?? "") + "</figure>"
    }

    private static func tag(for image: EditorImage, style: String = "") -> String {
        var attributes = image.attributes
        if !style.isEmpty {
            let own = attributes.first { $0.name == "style" }.map(\.value) ?? ""
            attributes.removeAll { $0.name == "style" }
            attributes.insert(EditorAttribute(name: "style", value: style + own), at: 0)
        }
        attributes.append(EditorAttribute(name: "src", value: image.src))
        if let width = image.width { attributes.append(EditorAttribute(name: "width", value: String(width))) }
        return "<img\(EditorAttribute.html(attributes))>"
    }

    // MARK: - Inline runs

    private struct Wrapper: Equatable {
        var open: String
        var close: String

        init(_ tag: String, _ attributes: String = "") {
            open = "<\(tag)\(attributes)>"
            close = "</\(tag)>"
        }
    }

    private func inline(_ range: NSRange, in paragraph: Paragraph) -> String {
        guard range.length > 0 else { return "" }
        var out = ""
        var open: [Wrapper] = []

        func transition(to wanted: [Wrapper]) {
            var common = 0
            while common < open.count, common < wanted.count, open[common] == wanted[common] { common += 1 }
            for wrapper in open[common...].reversed() { out += wrapper.close }
            for wrapper in wanted[common...] { out += wrapper.open }
            open = wanted
        }

        let string = text.string as NSString
        text.enumerateAttributes(in: range) { attributes, run, _ in
            let wrappers = wrappers(at: run.location, in: paragraph)
            if let image = attributes[.editorImage] as? EditorImage {
                // Only the link means anything around an image.
                transition(to: wrappers.filter { $0.close == "</a>" })
                out += Self.tag(for: image)
                return
            }
            let visible = string.substring(with: run).replacingOccurrences(of: "\u{FFFC}", with: "")
            guard !visible.isEmpty else { return }
            transition(to: wrappers)
            out += Self.escape(
                visible,
                startsLine: run.location == range.location
                    || string.character(at: run.location - 1) == 0x2028
                    || string.character(at: run.location - 1) == 0x20,
                endsLine: NSMaxRange(run) == NSMaxRange(range))
        }
        transition(to: [])
        return out
    }

    private func wrappers(at location: Int, in paragraph: Paragraph) -> [Wrapper] {
        let attributes = text.attributes(at: location, effectiveRange: nil)
        let expected = metrics.font(for: paragraph.block)
        var wrappers: [Wrapper] = []

        if let link = attributes[.link] {
            let href = (link as? URL)?.absoluteString ?? link as? String ?? ""
            // The written link, unless the toolbar put another in its place.
            let written = attributes[.editorLink] as? EditorLink
            let isWritten = written.map { (URL(string: $0.href)?.absoluteString ?? $0.href) == href } ?? false
            let kept = isWritten ? written?.attributes ?? [] : []
            let target = isWritten ? written?.href ?? href : href
            wrappers.append(Wrapper("a", EditorAttribute.html(kept + [EditorAttribute(name: "href", value: target)])))
        }
        for tag in attributes[.editorTags] as? [String] ?? [] { wrappers.append(Wrapper(tag)) }

        let style = style(attributes, expected: expected)
        if !style.isEmpty { wrappers.append(Wrapper("span", " style=\"\(HTMLEntities.escapeAttribute(style))\"")) }

        let font = attributes[.font] as? NSFont ?? expected
        let traits = font.fontDescriptor.symbolicTraits.subtracting(expected.fontDescriptor.symbolicTraits)
        if traits.contains(.bold) { wrappers.append(Wrapper("strong")) }
        if traits.contains(.italic) { wrappers.append(Wrapper("em")) }
        if (attributes[.underlineStyle] as? Int ?? 0) != 0 { wrappers.append(Wrapper("u")) }
        if (attributes[.strikethroughStyle] as? Int ?? 0) != 0 { wrappers.append(Wrapper("s")) }
        let script = attributes[.superscript] as? Int ?? 0
        if script != 0 { wrappers.append(Wrapper(script < 0 ? "sub" : "sup")) }
        return wrappers
    }

    private func style(_ attributes: [NSAttributedString.Key: Any], expected: NSFont) -> String {
        let raw = attributes[.editorStyle] as? EditorInlineStyle ?? EditorInlineStyle()
        let font = attributes[.font] as? NSFont ?? expected
        let color = (attributes[.foregroundColor] as? NSColor).flatMap(EditorColor.css)
        let background = (attributes[.backgroundColor] as? NSColor).flatMap(EditorColor.css)
        let size = String(Int(font.pointSize.rounded()))
        let isDefaultSize = size == String(Int(expected.pointSize.rounded()))

        /// The written value while the text still looks the way it was drawn.
        func value(_ written: EditorRawValue?, now: String?, fallback: String?) -> String? {
            if let written, written.rendered == now { return written.css }
            return fallback
        }

        var declarations: [String] = []
        if let value = value(raw.color, now: color, fallback: color) { declarations.append("color:\(value)") }
        if let value = value(raw.background, now: background, fallback: background) {
            declarations.append("background-color:\(value)")
        }
        let family = font.familyName
        if let value = value(raw.family, now: family, fallback: family == expected.familyName ? nil : family) {
            declarations.append("font-family:\(value)")
        }
        if let value = value(raw.size, now: size, fallback: isDefaultSize ? nil : "\(size)px") {
            declarations.append("font-size:\(value)")
        }
        return declarations.joined(separator: ";")
    }

    /// Spaces a browser would collapse, at the ends of a line or in a row, become `&nbsp;`.
    static func escape(_ text: String, startsLine: Bool, endsLine: Bool) -> String {
        var out = ""
        var afterSpace = startsLine
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\u{2028}": out += "<br>"
            case "\u{00A0}": out += "&nbsp;"
            case " ": out += afterSpace ? "&nbsp;" : " "
            default: out.append(character)
            }
            afterSpace = character == "\u{2028}" || (character == " " && !afterSpace)
        }
        if endsLine, out.hasSuffix(" ") { out = out.dropLast() + "&nbsp;" }
        return out
    }
}
