// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit

/// HTML → attributed string for ``EditorDialect/web``: everything the web client's editor
/// keeps, as that editor reads it. `WebMarkupTests` holds its recorded answers.
///
/// Like ``HTMLImporter`` this never goes near WebKit and never fetches; a remote image is
/// remembered and drawn as a box.
struct WebMarkupImporter {
    static func attributedString(fromHTML html: String, baseFont: NSFont) -> NSAttributedString {
        var importer = WebMarkupImporter(metrics: EditorFontMetrics(baseFont: baseFont))
        for token in HTMLScanner.tokens(of: html) {
            switch token {
            case .text(let text): importer.appendText(HTMLEntities.decode(text))
            case .startTag(let tag): importer.open(tag)
            case .endTag(let name): importer.close(name)
            case .comment: break
            }
        }
        return importer.finish()
    }

    /// Whether the import drops something a reader would see and the web editor keeps, or
    /// that neither can show.
    static func losesContent(_ html: String) -> Bool {
        var quotes = 0
        for token in HTMLScanner.tokens(of: html) {
            switch token {
            case .startTag(let tag):
                if unsupported.contains(tag.name) { return true }
                if tag.name == "blockquote" { quotes += 1 }
                if quotes > 1 { return true }
            case .endTag("blockquote"): quotes = max(0, quotes - 1)
            default: break
            }
        }
        return false
    }

    private static let unsupported: Set<String> = [
        "style", "svg", "video", "audio", "picture", "iframe", "object", "embed", "form", "input", "button", "select",
        "textarea", "canvas", "math",
    ]
    private static let hidden: Set<String> = ["style", "script", "title", "textarea", "select", "svg", "math"]
    private static let void: Set<String> = [
        "br", "img", "hr", "meta", "link", "input", "col", "wbr", "embed", "source", "area", "base",
    ]
    private static let plainInline: Set<String> = [
        "small", "code", "mark", "kbd", "samp", "var", "cite", "q", "abbr", "big", "tt", "dfn", "time",
    ]
    private static let containers: Set<String> = [
        "div", "section", "article", "header", "footer", "main", "aside", "nav", "address", "center", "pre", "dl", "dt",
        "dd", "caption", "figcaption",
    ]

    // MARK: - State

    /// What an element hands down to its content.
    private struct Inherited {
        var bold = false
        var italic = false
        var underline = false
        var strikethrough = false
        var script = 0
        var link: EditorLink?
        var tags: [String] = []
        var color: String?
        var background: String?
        var family: String?
        var size: String?
        var alignment: NSTextAlignment?
        var direction: NSWritingDirection?
    }

    private struct Block {
        var block: EditorBlock
        var alignment: NSTextAlignment?
        var direction: NSWritingDirection?
        var cells: [NSTextBlock]
        var content = NSMutableAttributedString()
    }

    private struct OpenTable {
        let table = EditorTable()
        var section = "tbody"
        var rowAttributes: [EditorAttribute] = []
        var occupied: Set<[Int]> = []
        var cell: OpenCell?
    }

    private struct OpenCell {
        let block: NSTextTableBlock
        /// How many blocks were done when the cell opened; none since means it is empty.
        let firstBlock: Int
        let lists: [EditorListKind]
        let quoteDepth: Int
    }

    private let metrics: EditorFontMetrics
    private var blocks: [Block] = []
    private var current: Block?
    private var elements: [(name: String, outer: Inherited)] = []
    private var inherited = Inherited()
    private var lists: [EditorListKind] = []
    private var quoteDepth = 0
    private var tables: [OpenTable] = []
    private var hiddenDepth = 0
    private var figure: (alignment: EditorImageAlignment?, width: Int?)?
    /// A `</p>` inside a list item: whatever follows starts a new line of the same item.
    private var breaksItem = false

    private init(metrics: EditorFontMetrics) {
        self.metrics = metrics
    }

    // MARK: - Tags

    private mutating func open(_ tag: HTMLStartTag) {
        if Self.hidden.contains(tag.name) {
            if !tag.isSelfClosing { hiddenDepth += 1 }
            return
        }
        guard hiddenDepth == 0 else { return }
        // These end the cell before them when its end tag was left out.
        if tag.name == "td" || tag.name == "th" || tag.name == "tr" { closeCell() }
        if !Self.void.contains(tag.name) {
            elements.append((tag.name, inherited))
            inherit(from: tag)
        }
        switch tag.name {
        case "p": beginBlock(.paragraph)
        case "h1", "h2", "h3", "h4", "h5", "h6": beginBlock(.heading(Int(tag.name.dropFirst()) ?? 1))
        case "li":
            closeBlock()
            startBlock(.listItem(lists.last ?? .unordered))
        case "ul", "ol":
            closeBlock()
            lists.append(tag.name == "ol" ? .ordered : .unordered)
        case "blockquote":
            closeBlock()
            quoteDepth += 1
        case "figure":
            let classes = (tag["class"] ?? "").split(whereSeparator: \.isWhitespace)
            let width = tag["style"].flatMap { style in
                WebCSS.declarations(in: style).last { $0.name == "width" && $0.value.hasSuffix("px") }?.value
            }
            figure = (
                EditorImageAlignment.allCases.first { classes.contains(Substring($0.rawValue)) }, WebCSS.pixels(width)
            )
            closeBlock()
            inherited.alignment = figure?.alignment?.textAlignment
        case "br": appendRaw("\u{2028}")
        case "hr": appendRule()
        case "img": appendImage(tag)
        case "table":
            closeBlock()
            let open = OpenTable()
            open.table.attributes = WebCSS.attributes(of: tag, allowed: WebCSS.tableAttributes)
            open.table.collapsesBorders = true
            tables.append(open)
        case "thead", "tbody", "tfoot":
            if !tables.isEmpty { tables[tables.count - 1].section = tag.name }
        case "tr":
            if !tables.isEmpty { beginRow(WebCSS.attributes(of: tag, allowed: WebCSS.tableAttributes)) }
        case "td", "th": openCell(tag)
        case "strong", "b": inherited.bold = true
        case "em", "i": inherited.italic = true
        case "u", "ins": inherited.underline = true
        case "s", "strike", "del": inherited.strikethrough = true
        case "sub": inherited.script = -1
        case "sup": inherited.script = 1
        case "a": inherited.link = Self.link(tag)
        case "font":
            if let color = tag["color"], WebCSS.isInert(color) { inherited.color = color }
            if let face = tag["face"], WebCSS.isInert(face) { inherited.family = face }
            if let size = tag["size"].flatMap(WebCSS.fontSize(ofFontTag:)) { inherited.size = size }
        case let name where Self.plainInline.contains(name): inherited.tags.append(name)
        case let name where Self.containers.contains(name): closeBlock()
        default: break
        }
    }

    private mutating func close(_ name: String) {
        if Self.hidden.contains(name) {
            hiddenDepth = max(0, hiddenDepth - 1)
            return
        }
        guard hiddenDepth == 0 else { return }
        switch name {
        case "p", "h1", "h2", "h3", "h4", "h5", "h6":
            if isInItem { breaksItem = true } else { closeBlock() }
        case "li": closeBlock()
        case "ul", "ol":
            closeBlock()
            if !lists.isEmpty { lists.removeLast() }
        case "blockquote":
            closeBlock()
            quoteDepth = max(0, quoteDepth - 1)
        case "figure":
            closeBlock()
            figure = nil
        case "td", "th", "tr": closeCell()
        case "table": closeTable()
        case let name where Self.containers.contains(name): closeBlock()
        default: break
        }
        guard let index = elements.lastIndex(where: { $0.name == name }) else { return }
        inherited = elements[index].outer
        elements.removeSubrange(index...)
    }

    /// Text styling applies to whatever is inside, wherever it was written. The web editor
    /// drops it from everything but `span`; the text still looks as its author meant.
    private mutating func inherit(from tag: HTMLStartTag) {
        if let direction = tag["dir"]?.lowercased() {
            inherited.direction = direction == "rtl" ? .rightToLeft : direction == "ltr" ? .leftToRight : nil
        }
        if tag.name != "table", let align = tag["align"] ?? (tag.name == "center" ? "center" : nil) {
            inherited.alignment = Self.alignment(align) ?? inherited.alignment
        }
        guard let style = tag["style"], tag.name != "figure" else { return }
        let paintsText = tag.name == "span" || tag.name == "a" || Self.plainInline.contains(tag.name)
        for (name, value) in WebCSS.declarations(in: style) {
            switch name {
            // A link's own colour stays on the link, where the web editor keeps it.
            case "color": if tag.name != "a" { inherited.color = value }
            case "background-color": if paintsText, tag.name != "a" { inherited.background = value }
            case "font-family": inherited.family = value
            case "font-size": inherited.size = value
            case "text-align": inherited.alignment = Self.alignment(value) ?? inherited.alignment
            case "font-weight": inherited.bold = value == "bold" || (Int(value) ?? 400) >= 600
            case "font-style": inherited.italic = value == "italic" || value == "oblique"
            case "text-decoration":
                if tag.name != "a" {
                    if value.contains("underline") { inherited.underline = true }
                    if value.contains("line-through") { inherited.strikethrough = true }
                }
            default: break
            }
        }
    }

    private static func alignment(_ value: String) -> NSTextAlignment? {
        switch value.lowercased() {
        case "left": .left
        case "center": .center
        case "right": .right
        case "justify": .justified
        default: nil
        }
    }

    private static func link(_ tag: HTMLStartTag) -> EditorLink? {
        guard let href = tag["href"], WebCSS.isSafeLink(href) else { return nil }
        return EditorLink(
            href: href, attributes: WebCSS.attributes(of: tag, allowed: ["class", "style", "title", "id", "name"]))
    }

    // MARK: - Tables

    private mutating func beginRow(_ attributes: [EditorAttribute]) {
        let index = tables.count - 1
        tables[index].table.rows.append(EditorTable.Row(section: tables[index].section, attributes: attributes))
    }

    private mutating func openCell(_ tag: HTMLStartTag) {
        guard !tables.isEmpty else { return }
        closeBlock()
        let index = tables.count - 1
        if tables[index].table.rows.isEmpty { beginRow([]) }
        let table = tables[index].table
        let row = table.rows.count - 1
        var column = 0
        while tables[index].occupied.contains([row, column]) { column += 1 }
        let columns = min(max(tag["colspan"].flatMap(Int.init) ?? 1, 1), 100)
        let rows = min(max(tag["rowspan"].flatMap(Int.init) ?? 1, 1), 100)
        for r in row..<(row + rows) {
            for c in column..<(column + columns) { tables[index].occupied.insert([r, c]) }
        }
        table.numberOfColumns = max(table.numberOfColumns, column + columns)

        let block = NSTextTableBlock(
            table: table, startingRow: row, rowSpan: rows, startingColumn: column, columnSpan: columns)
        // Always outlined: a layout table without lines is hard to type into.
        block.setBorderColor(.separatorColor)
        block.setWidth(1, type: .absoluteValueType, for: .border)
        block.setWidth(3, type: .absoluteValueType, for: .padding)
        let style = WebCSS.declarations(in: tag["style"] ?? "")
        let background =
            style.last { $0.name == "background-color" || $0.name == "background" }?.value ?? tag["bgcolor"]
        if let color = background.flatMap(WebCSS.color) { block.backgroundColor = color }
        if let width = WebCSS.pixels(style.last { $0.name == "width" }?.value ?? tag["width"]) {
            block.setContentWidth(CGFloat(width), type: .absoluteValueType)
        }
        table.rows[row].cells.append(
            EditorTable.Cell(
                tag: tag.name, attributes: WebCSS.attributes(of: tag, allowed: WebCSS.tableAttributes), column: column))
        tables[index].cell = OpenCell(block: block, firstBlock: blocks.count, lists: lists, quoteDepth: quoteDepth)
        lists = []
        quoteDepth = 0
        if tag.name == "th" { inherited.bold = true }
    }

    private mutating func closeCell() {
        guard let cell = tables.last?.cell else { return }
        closeBlock()
        if blocks.count == cell.firstBlock {
            startBlock(.paragraph)
            closeBlock()
        }
        tables[tables.count - 1].cell = nil
        lists = cell.lists
        quoteDepth = cell.quoteDepth
        guard let index = elements.lastIndex(where: { $0.name == "td" || $0.name == "th" }) else { return }
        inherited = elements[index].outer
        elements.removeSubrange(index...)
    }

    private mutating func closeTable() {
        closeCell()
        closeBlock()
        if !tables.isEmpty { tables.removeLast() }
    }

    // MARK: - Blocks

    private var isInItem: Bool {
        guard let kind = current?.block.kind, case .listItem = kind else { return false }
        return true
    }

    /// A paragraph or heading; inside a list item, a line of the item.
    private mutating func beginBlock(_ kind: EditorBlock.Kind) {
        if isInItem {
            breakItemIfNeeded(force: true)
            return
        }
        closeBlock()
        startBlock(kind)
    }

    private mutating func breakItemIfNeeded(force: Bool = false) {
        guard breaksItem || force else { return }
        breaksItem = false
        if let content = current?.content, content.length > 0 {
            content.append(NSAttributedString(string: "\u{2028}", attributes: attributes()))
        }
    }

    private mutating func startBlock(_ kind: EditorBlock.Kind) {
        var block = EditorBlock(kind: kind, isQuoted: quoteDepth > 0)
        if case .listItem = kind { block.listDepth = max(0, lists.count - 1) }
        current = Block(
            block: block, alignment: inherited.alignment, direction: inherited.direction,
            cells: tables.compactMap { $0.cell?.block })
    }

    private mutating func closeBlock() {
        breaksItem = false
        guard let block = current else { return }
        current = nil
        while block.content.string.hasSuffix(" ") {
            block.content.deleteCharacters(in: NSRange(location: block.content.length - 1, length: 1))
        }
        // The web editor's empty line.
        if block.content.string == "\u{00A0}" { block.content.setAttributedString(NSAttributedString()) }
        blocks.append(block)
    }

    private mutating func ensureBlock() {
        if current == nil { startBlock(lists.last.map { .listItem($0) } ?? .paragraph) }
    }

    // MARK: - Content

    /// Runs of white space are one space, and none at the start of a line, as a browser shows
    /// them; indentation in the source of a table must not end up in its cells.
    private mutating func appendText(_ decoded: String) {
        guard hiddenDepth == 0 else { return }
        var text = ""
        var last = breaksItem ? nil : current?.content.string.last
        for character in decoded {
            guard character == " " || HTMLImporter.isLineWhitespace(character) || character == "\u{0C}" else {
                text.append(character)
                last = character
                continue
            }
            if let last, last != " ", last != "\u{2028}" {
                text.append(" ")
            } else if last == nil {
                continue
            }
            last = " "
        }
        // White space straight in a table belongs to no cell.
        if current == nil, text.trimmingCharacters(in: .whitespaces).isEmpty { return }
        appendRaw(text)
    }

    private mutating func appendRaw(_ text: String) {
        guard !text.isEmpty else { return }
        ensureBlock()
        breakItemIfNeeded()
        current?.content.append(NSAttributedString(string: text, attributes: attributes()))
    }

    private mutating func appendRule() {
        let cell = isInItem
        closeBlock()
        if cell { lists = [] }
        startBlock(.paragraph)
        let attachment = NSTextAttachment()
        attachment.image = WebMarkupArt.rule()
        let rule = NSMutableAttributedString(attachment: attachment)
        rule.addAttributes(attributes(), range: NSRange(location: 0, length: rule.length))
        rule.addAttribute(.editorRule, value: true, range: NSRange(location: 0, length: rule.length))
        current?.content.append(rule)
        closeBlock()
    }

    private mutating func appendImage(_ tag: HTMLStartTag) {
        guard let src = tag["src"]?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        let isData = src.lowercased().hasPrefix("data:image/")
        guard isData || src.lowercased().hasPrefix("https://") || src.lowercased().hasPrefix("http://") else { return }
        ensureBlock()
        breakItemIfNeeded()

        let style = WebCSS.declarations(in: tag["style"] ?? "")
        let styled = style.last { $0.name == "width" && $0.value.hasSuffix("px") }?.value
        let resized = figure?.width ?? WebCSS.pixels(styled)
        let width = resized ?? WebCSS.pixels(tag["width"])
        // The figure's alignment writes display and margins itself; a height beside a new
        // width would stretch the image.
        var dropped: Set<String> = ["width", "height"]
        if figure != nil { dropped.formUnion(["display", "margin", "margin-left", "margin-right"]) }
        var allowed: Set<String> = ["style", "title"]
        if resized == nil { allowed.insert("height") }
        var image = EditorImage(
            src: src, width: width, alignment: figure?.alignment,
            attributes: WebCSS.attributes(of: tag, allowed: allowed, droppingStyles: dropped))
        image.alt = tag.alt

        let attachment = NSTextAttachment()
        let height = resized == nil ? WebCSS.pixels(tag["height"]) : nil
        if isData, let decoded = HTMLImporter.decodeDataURL(src) {
            attachment.image = decoded
            if let width, decoded.size.width > 0 {
                let natural = CGFloat(width) * decoded.size.height / decoded.size.width
                attachment.bounds = CGRect(
                    x: 0, y: 0, width: CGFloat(width), height: height.map { CGFloat($0) } ?? natural)
            }
        } else {
            attachment.image = WebMarkupArt.remoteImage(alt: image.alt, width: width, height: height)
        }
        let string = NSMutableAttributedString(attachment: attachment)
        var attributes = attributes()
        attributes[.editorImage] = image
        string.addAttributes(attributes, range: NSRange(location: 0, length: string.length))
        current?.content.append(string)
    }

    private func attributes() -> [NSAttributedString.Key: Any] {
        let block = current?.block ?? .paragraph
        var font = metrics.font(for: block)
        var raw = EditorInlineStyle()
        var result: [NSAttributedString.Key: Any] = [.editorBlock: block]
        if let css = inherited.family {
            if let converted = WebCSS.family(css, on: font) { font = converted }
            raw.family = EditorRawValue(css: css, rendered: font.familyName)
        }
        if let css = inherited.size {
            if let size = WebCSS.fontSize(css, base: metrics.baseFont.pointSize) {
                font = NSFontManager.shared.convert(font, toSize: size)
            }
            raw.size = EditorRawValue(css: css, rendered: String(Int(font.pointSize.rounded())))
        }
        if let css = inherited.color {
            let color = WebCSS.color(css)
            if let color { result[.foregroundColor] = color }
            raw.color = EditorRawValue(
                css: css.replacingOccurrences(of: ", ", with: ","), rendered: color.flatMap(EditorColor.css))
        }
        if let css = inherited.background {
            let color = WebCSS.color(css)
            if let color { result[.backgroundColor] = color }
            raw.background = EditorRawValue(
                css: css.replacingOccurrences(of: ", ", with: ","), rendered: color.flatMap(EditorColor.css))
        }
        if inherited.bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if inherited.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        result[.font] = font
        if raw != EditorInlineStyle() { result[.editorStyle] = raw }
        if inherited.underline { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if inherited.strikethrough { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if inherited.script != 0 { result[.superscript] = inherited.script }
        if !inherited.tags.isEmpty { result[.editorTags] = inherited.tags }
        if let link = inherited.link {
            result[.editorLink] = link
            result[.link] = URL(string: link.href) ?? link.href as Any
        }
        return result
    }

    // MARK: - Assembly

    private mutating func finish() -> NSAttributedString {
        while !tables.isEmpty { closeTable() }
        closeBlock()
        // Without a paragraph after it, the caret could never leave a table at the end.
        if blocks.last?.cells.isEmpty == false { startBlock(.paragraph); closeBlock() }

        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            let start = result.length
            result.append(block.content)
            if index < blocks.count - 1 {
                result.append(
                    NSAttributedString(
                        string: "\n",
                        attributes: [.font: metrics.font(for: block.block), .editorBlock: block.block]))
            }
            let style = NSMutableParagraphStyle()
            style.setParagraphStyle(EditorPresentation.paragraphStyle(for: block.block, merging: nil))
            if let alignment = block.alignment { style.alignment = alignment }
            if let direction = block.direction { style.baseWritingDirection = direction }
            style.textBlocks = block.cells
            result.addAttribute(
                .paragraphStyle, value: style, range: NSRange(location: start, length: result.length - start))
        }
        return result
    }
}
