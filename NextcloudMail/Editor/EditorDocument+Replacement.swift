// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit

/// Reading a part of the document as text and replacing it with text, for results that come
/// from outside the editor (ADR-0255). What comes in is characters: it is never read as
/// markup, starts no trigger and becomes no link.
extension EditorDocument {
    /// The characters a result may not carry: an image placeholder, and controls other than
    /// tab and line break.
    private static let dropped = CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\t\n"))
        .union(CharacterSet(charactersIn: "\u{FFFC}"))
    private static let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFC}"))

    /// The selected text, or all of it when nothing is selected, without the blank space and
    /// images at either end; nil when that leaves nothing.
    var textRangeToRewrite: NSRange? {
        let selected = textView?.selectedRange() ?? NSRange(location: 0, length: 0)
        let whole = NSRange(location: 0, length: storage.length)
        let range = selected.length > 0 ? NSIntersectionRange(selected, whole) : whole
        let string = storage.string as NSString
        let first = string.rangeOfCharacter(from: Self.edges.inverted, range: range)
        guard first.location != NSNotFound else { return nil }
        let last = string.rangeOfCharacter(from: Self.edges.inverted, options: .backwards, range: range)
        return NSRange(location: first.location, length: NSMaxRange(last) - first.location)
    }

    /// The characters in a range, images left out.
    func text(in range: NSRange) -> String {
        (storage.string as NSString).substring(with: range)
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
    }

    /// Where `text` is now: at `range` when it did not move, else at its only occurrence. Nil
    /// when it was edited, or when it is there more than once and either could be meant.
    func locate(_ text: String, near range: NSRange) -> NSRange? {
        // `storage` is not observed; reading the revision makes the answer follow the text.
        _ = revision
        if NSMaxRange(range) <= storage.length, self.text(in: range) == text { return range }
        let string = storage.string as NSString
        let found = string.range(of: text, options: .literal)
        guard found.location != NSNotFound else { return nil }
        let rest = NSRange(location: found.location + 1, length: string.length - found.location - 1)
        guard string.range(of: text, options: .literal, range: rest).location == NSNotFound else { return nil }
        return found
    }

    /// Whether replacing the range with text loses a link, an image or inline formatting.
    func hasInlineFormatting(in range: NSRange) -> Bool {
        var found = false
        storage.enumerateAttributes(in: range) { attributes, _, stop in
            let block = attributes[.editorBlock] as? EditorBlock ?? .paragraph
            let keys: [NSAttributedString.Key] = [
                .underlineStyle, .strikethroughStyle, .superscript, .link, .backgroundColor, .editorImage, .attachment,
            ]
            let font = attributes[.font] as? NSFont
            if keys.contains(where: { attributes[$0] != nil }) || EditorColor.chosenTextColor(in: attributes) != nil
                || (font != nil && font != metrics.font(for: block))
            {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// Replaces a range with plain text, as one undoable step, and selects what was put there.
    /// Everything outside the range keeps its characters and its formatting; the new text
    /// takes the paragraph kinds it replaces.
    ///
    /// - Returns: false when nothing was changed.
    @discardableResult
    func replaceText(in range: NSRange, with text: String, actionName: String) -> Bool {
        guard let textView, NSMaxRange(range) <= storage.length else { return false }
        let clean = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
            .components(separatedBy: Self.dropped).joined()
        let lines = clean.components(separatedBy: "\n")
        let paragraphs = paragraphAttributes(in: range)
        let fragment = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let attributes = Self.attributes(
                forLine: index, of: lines.count, replacing: paragraphs, fallback: baseAttributes())
            fragment.append(NSAttributedString(string: line, attributes: attributes))
            // A separator belongs to the paragraph it ends.
            if index < lines.count - 1 { fragment.append(NSAttributedString(string: "\n", attributes: attributes)) }
        }
        cancelTrigger()
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: range, replacementString: fragment.string) else { return false }
        storage.replaceCharacters(in: range, with: fragment)
        textView.didChangeText()
        textView.undoManager?.setActionName(actionName)
        textView.setSelectedRange(NSRange(location: range.location, length: fragment.length))
        refreshSelectionState()
        return true
    }

    /// The block attributes, without inline formatting, of each paragraph a range touches.
    private func paragraphAttributes(in range: NSRange) -> [[NSAttributedString.Key: Any]] {
        let string = storage.string as NSString
        var result: [[NSAttributedString.Key: Any]] = []
        var location = range.location
        repeat {
            let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
            // The empty paragraph after a final separator has no characters to ask.
            let attributes =
                paragraph.length > 0
                ? storage.attributes(at: paragraph.location, effectiveRange: nil) : textView?.typingAttributes ?? [:]
            let block = attributes[.editorBlock] as? EditorBlock ?? .paragraph
            result.append([
                .font: metrics.font(for: block),
                .editorBlock: block,
                .paragraphStyle: EditorPresentation.paragraphStyle(
                    for: block, merging: attributes[.paragraphStyle] as? NSParagraphStyle),
            ])
            guard paragraph.length > 0 else { break }
            location = NSMaxRange(paragraph)
        } while location < NSMaxRange(range)
        return result
    }

    /// Line for line when the counts match. Otherwise the first and last line stay with the
    /// text they join, and those between follow the paragraphs replaced if these were all
    /// alike, such as one list.
    private static func attributes(
        forLine index: Int, of count: Int, replacing paragraphs: [[NSAttributedString.Key: Any]],
        fallback: [NSAttributedString.Key: Any]
    ) -> [NSAttributedString.Key: Any] {
        guard let first = paragraphs.first, let last = paragraphs.last else { return fallback }
        if count == paragraphs.count { return paragraphs[index] }
        if index == 0 { return first }
        if index == count - 1 { return last }
        let blocks = Set(paragraphs.compactMap { $0[.editorBlock] as? EditorBlock })
        return blocks.count == 1 ? first : fallback
    }
}
