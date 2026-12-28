// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Observation
import UniformTypeIdentifiers

/// The editor's model: an `NSTextStorage` the text view renders, plus everything the
/// toolbar needs to reflect and mutate it.
///
/// `@Observable` over the storage rather than a `String` binding because the document *is*
/// attributed text; HTML and plain text are serialisations taken at the edges
/// ([ADR-0065](../../docs/decisions/0065-native-rich-text-editor.md)). The document owns no
/// mail types and makes no network request — it is designed to be upstreamed.
@Observable
final class EditorDocument {

    enum Mode: Equatable {
        case plain
        case rich
    }

    /// Plain is undo/redo only; rich is the full §6.5 toolbar. Switch through
    /// ``enableFormatting()`` / ``disableFormatting()`` so the strip happens exactly once.
    private(set) var mode: Mode
    private(set) var selection = EditorSelectionState()
    /// The active `@` / `!` / `/` session, nil when none. The emoji session never appears
    /// here: the system palette is its UI ([ADR-0074](../../docs/decisions/0074-editor-triggers.md)).
    var trigger: TriggerSession?
    /// Counts every change to the content, so a view can tell that something was edited and
    /// react to typing. ``selection`` cannot serve: it is unchanged by most keystrokes.
    private(set) var revision = 0
    /// Counts whole-content replacements, for the source view to reload on.
    private(set) var replacements = 0
    /// HTML typed in the source view and not folded into the storage yet. Serialising reads
    /// it, so saving or sending from the source view keeps what was typed.
    @ObservationIgnored private var sourceDraft: String?
    /// "The selected image is too large to embed", for the view to alert on.
    var imageError: String?
    /// The HTML source is on screen instead of the text, so there is no text to select or replace.
    var isShowingSource = false
    /// Where the description editor points while it is open, in the scroll view's space.
    var imageDescriptionAnchor: CGRect?

    /// Whether ``undo()`` and ``redo()`` have anything to act on. `UndoManager` is not
    /// observable, so these follow it through ``refreshUndoState()``.
    private(set) var canUndo = false
    private(set) var canRedo = false
    /// The text's own history. The window's is shared with the fields around the editor, whose
    /// edits would show up as ours, and which would lose theirs when the content is replaced.
    @ObservationIgnored let undoManager = UndoManager()

    @ObservationIgnored let storage = NSTextStorage()
    /// The storage holds its delegate weakly.
    @ObservationIgnored private let defaultTextColor = DefaultTextColor()
    @ObservationIgnored let metrics: EditorFontMetrics
    let dialect: EditorDialect
    @ObservationIgnored weak var textView: ComposerTextView?

    var baseFont: NSFont { metrics.baseFont }

    /// The web client refuses to embed images over 10 MB; parity keeps outgoing mail sane.
    static let maximumImageBytes = 10 * 1024 * 1024
    private static let embeddableImageTypes: [UTType] = [.png, .jpeg, .gif, .bmp, .webP]

    init(
        mode: Mode = .rich, dialect: EditorDialect = .canonical,
        baseFont: NSFont = EditorFontMetrics.defaultBaseFont
    ) {
        self.mode = mode
        self.dialect = dialect
        metrics = EditorFontMetrics(baseFont: baseFont)
        storage.delegate = defaultTextColor
    }

    // MARK: - Content in and out

    func html() -> String {
        switch dialect {
        case .canonical: HTMLSerializer.html(from: content, baseFont: baseFont)
        case .web: WebMarkupSerializer.html(from: content, baseFont: baseFont)
        }
    }

    func plainText() -> String {
        PlainTextSerializer.text(from: content)
    }

    func setHTML(_ html: String) {
        replaceContent(with: imported(html))
    }

    func setPlainText(_ text: String) {
        replaceContent(with: NSAttributedString(string: text, attributes: baseAttributes()))
    }

    private var content: NSAttributedString {
        sourceDraft.map(imported) ?? storage
    }

    /// HTML as this document's dialect reads it.
    func imported(_ html: String) -> NSAttributedString {
        switch dialect {
        case .canonical: HTMLImporter.attributedString(fromHTML: html, baseFont: baseFont)
        case .web: WebMarkupImporter.attributedString(fromHTML: html, baseFont: baseFont)
        }
    }

    /// Nothing in it, for a placeholder.
    var isEmpty: Bool {
        // `storage` is not observed; reading the revision makes the answer follow the text.
        _ = revision
        return storage.length == 0
    }

    private func replaceContent(with text: NSAttributedString) {
        sourceDraft = nil
        storage.setAttributedString(text)
        undoManager.removeAllActions()
        replacements += 1
        contentDidChange()
        refreshSelectionState()
    }

    /// The source view's text, on every keystroke.
    func sourceDidChange(to html: String) {
        sourceDraft = html
        // Owners that watch the storage to know when to save must hear of this edit too.
        storage.edited(.editedAttributes, range: NSRange(location: 0, length: 0), changeInLength: 0)
        contentDidChange()
    }

    func contentDidChange() {
        revision += 1
        refreshUndoState()
    }

    func refreshUndoState() {
        if canUndo != undoManager.canUndo { canUndo = undoManager.canUndo }
        // Not the manager's `canRedo`: reading that one posts a checkpoint, on which the text
        // view may end the run of typing it is collecting into one undo step.
        let hasRedo = undoManager.redoCount > 0
        if canRedo != hasRedo { canRedo = hasRedo }
    }

    func baseAttributes() -> [NSAttributedString.Key: Any] {
        [
            .font: baseFont,
            .editorBlock: EditorBlock.paragraph,
            .paragraphStyle: EditorPresentation.paragraphStyle(for: .paragraph, merging: nil),
        ]
    }

    // MARK: - Mode

    /// Anything "Turn off and remove formatting" would lose. The dialog only appears when
    /// this is true; an unformatted document switches silently.
    var hasFormatting: Bool {
        guard storage.length > 0 else { return false }
        var found = false
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, _, stop in
            if let block = attrs[.editorBlock] as? EditorBlock, block != .paragraph { found = true }
            for key: NSAttributedString.Key in [
                .underlineStyle, .strikethroughStyle, .superscript, .link,
                .backgroundColor, .editorImage, .attachment, .editorStyle, .editorTags,
            ] where attrs[key] != nil {
                found = true
            }
            if EditorColor.chosenTextColor(in: attrs) != nil { found = true }
            if let font = attrs[.font] as? NSFont, font != baseFont { found = true }
            if let style = attrs[.paragraphStyle] as? NSParagraphStyle,
                style.alignment != .natural || style.baseWritingDirection != .natural || !style.textBlocks.isEmpty
            {
                found = true
            }
            if found { stop.pointee = true }
        }
        return found
    }

    /// Sets the mode for content about to be loaded, where there is nothing to strip or keep.
    func setMode(_ mode: Mode) {
        self.mode = mode
    }

    func enableFormatting() {
        guard mode == .plain else { return }
        mode = .rich
        // The text is already plain; pin its attributes so the serialiser starts canonical.
        if storage.length > 0 {
            storage.setAttributes(baseAttributes(), range: NSRange(location: 0, length: storage.length))
        }
        refreshSelectionState()
    }

    /// The destructive half: the document collapses to its plain-text serialisation. The
    /// confirmation lives in the view; by the time this runs the user has answered.
    func disableFormatting() {
        guard mode == .rich else { return }
        mode = .plain
        setPlainText(plainText())
    }

    // MARK: - Inline formatting

    func toggleBold() { toggleTrait(.boldFontMask, isOn: selection.isBold, name: "Bold") }
    func toggleItalic() { toggleTrait(.italicFontMask, isOn: selection.isItalic, name: "Italic") }

    func toggleUnderline() {
        toggleFlag(.underlineStyle, isOn: selection.isUnderlined, name: "Underline")
    }

    func toggleStrikethrough() {
        toggleFlag(.strikethroughStyle, isOn: selection.isStruck, name: "Strikethrough")
    }

    func toggleSubscript() { setScript(selection.script == -1 ? 0 : -1) }
    func toggleSuperscript() { setScript(selection.script == 1 ? 0 : 1) }

    func setTextColor(_ color: NSColor?) { setValue(color, for: .foregroundColor, name: "Text Color") }
    func setBackgroundColor(_ color: NSColor?) { setValue(color, for: .backgroundColor, name: "Background Color") }

    func setFontFamily(_ family: String?) {
        mutateFonts(name: "Font") { font, expected in
            let target = family ?? expected.familyName ?? ""
            return NSFontManager.shared.convert(font, toFamily: target)
        }
    }

    func setFontSize(_ size: Int?) {
        mutateFonts(name: "Font Size") { font, expected in
            NSFontManager.shared.convert(font, toSize: size.map(CGFloat.init) ?? expected.pointSize)
        }
    }

    /// Applies `.link` to the selection; with nothing selected, inserts the URL as its own
    /// text, which is what every mail client does with a bare link.
    func applyLink(_ url: URL) {
        guard let textView else { return }
        let range = textView.selectedRange()
        if range.length == 0 {
            var attrs = typingAttributesForInsertion()
            attrs[.link] = url
            let link = NSAttributedString(string: url.absoluteString, attributes: attrs)
            textView.insertText(link, replacementRange: range)
        } else {
            editAttributes(in: range, name: "Add Link") { storage.addAttribute(.link, value: url, range: $0) }
        }
    }

    func removeLink() {
        guard let textView else { return }
        let range = textView.selectedRange()
        guard range.length > 0 else { return }
        editAttributes(in: range, name: "Remove Link") { storage.removeAttribute(.link, range: $0) }
    }

    /// Strips inline formatting, keeps blocks — CKEditor's "Remove format".
    func removeFormatting() {
        guard let textView else { return }
        let range = textView.selectedRange()
        guard range.length > 0 else { return }
        editAttributes(in: range, name: "Remove Formatting") { target in
            storage.enumerateAttributes(in: target) { attrs, runRange, _ in
                let block = attrs[.editorBlock] as? EditorBlock ?? .paragraph
                var clean: [NSAttributedString.Key: Any] = [
                    .font: metrics.font(for: block),
                    .editorBlock: block,
                ]
                if let style = attrs[.paragraphStyle] { clean[.paragraphStyle] = style }
                if let image = attrs[.editorImage] { clean[.editorImage] = image }
                if let attachment = attrs[.attachment] { clean[.attachment] = attachment }
                if let rule = attrs[.editorRule] { clean[.editorRule] = rule }
                storage.setAttributes(clean, range: runRange)
            }
        }
    }

    // MARK: - Blocks

    /// nil is "Paragraph" in the heading menu.
    func setHeading(_ level: Int?) {
        applyBlocks(name: "Heading") { block in
            var block = block
            block.kind = level.map { .heading($0) } ?? .paragraph
            block.listDepth = 0
            return block
        }
    }

    func toggleList(_ kind: EditorListKind) {
        let on = selection.blockKind == .listItem(kind)
        applyBlocks(name: "List") { block in
            var block = block
            block.kind = on ? .paragraph : .listItem(kind)
            if on { block.listDepth = 0 }
            return block
        }
    }

    /// Tab and Shift-Tab in a list, where the dialect can nest.
    func changeListDepth(by step: Int) {
        applyBlocks(name: "Indent") { block in
            guard case .listItem = block.kind else { return block }
            var block = block
            block.listDepth = min(max(block.listDepth + step, 0), 8)
            return block
        }
    }

    func toggleQuote() {
        let on = selection.isQuoted
        applyBlocks(name: "Block Quote") { block in
            var block = block
            block.isQuoted = !on
            return block
        }
    }

    func setAlignment(_ alignment: NSTextAlignment) {
        mutateParagraphStyles(name: "Alignment") { $0.alignment = alignment }
    }

    func setDirection(_ direction: NSWritingDirection) {
        mutateParagraphStyles(name: "Writing Direction") { $0.baseWritingDirection = direction }
    }

    // MARK: - Images

    /// The toolbar's Insert image: an open panel, the web client's formats and size limit,
    /// an embedded `data:` URL. No path here can fetch anything.
    func insertImageFromPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.embeddableImageTypes
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        insertImage(at: url)
    }

    func insertImage(at url: URL) {
        guard let data = try? Data(contentsOf: url) else {
            imageError = "Could not insert the selected image."
            return
        }
        guard data.count <= Self.maximumImageBytes else {
            imageError = "The selected image is too large to embed."
            return
        }
        let type = UTType(filenameExtension: url.pathExtension) ?? .png
        guard Self.embeddableImageTypes.contains(where: type.conforms(to:)) else {
            imageError = "Could not insert the selected image."
            return
        }
        embed(data, mime: type.preferredMIMEType ?? "image/png")
    }

    /// Image data off the pasteboard. PNG goes in as it is; anything else (TIFF, which mail
    /// clients do not show) is converted to it.
    func insertImage(data: Data) {
        let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        guard let png = isPNG ? data : NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
        else {
            imageError = "Could not insert the selected image."
            return
        }
        guard png.count <= Self.maximumImageBytes else {
            imageError = "The selected image is too large to embed."
            return
        }
        embed(png, mime: "image/png")
    }

    private func embed(_ data: Data, mime: String) {
        let src = "data:\(mime);base64,\(data.base64EncodedString())"
        guard let image = NSImage(data: data), image.size.width > 0 else {
            imageError = "Could not insert the selected image."
            return
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(origin: .zero, size: image.size)
        let fragment = NSMutableAttributedString(attachment: attachment)
        var attrs = typingAttributesForInsertion()
        attrs[.editorImage] = EditorImage(src: src, width: Int(image.size.width))
        fragment.addAttributes(attrs, range: NSRange(location: 0, length: fragment.length))
        insertFragment(fragment)
    }

    /// Aligns the selected image, or clears its alignment with nil — the web's image
    /// toolbar (nextcloud/mail#13509). As CKEditor turns an inline image into a block one,
    /// aligning splits the image out of any text around it into a paragraph of its own,
    /// which is what serialises as a `<figure>`; the paragraph draws with the alignment.
    func setImageAlignment(_ alignment: EditorImageAlignment?) {
        guard mode == .rich, let textView else { return }
        let selected = textView.selectedRange()
        guard selected.length == 1,
            var image = storage.attribute(.editorImage, at: selected.location, effectiveRange: nil) as? EditorImage
        else { return }
        image.alignment = alignment

        let location = selected.location
        let string = storage.string as NSString
        let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
        let hasSeparator = paragraph.length > 0 && string.character(at: NSMaxRange(paragraph) - 1) == 0x0A
        let contentEnd = NSMaxRange(paragraph) - (hasSeparator ? 1 : 0)
        let before = NSRange(location: paragraph.location, length: location - paragraph.location)
        let after = NSRange(location: location + 1, length: contentEnd - location - 1)
        let original = storage.attributes(at: location, effectiveRange: nil)
        let oldBlock = original[.editorBlock] as? EditorBlock ?? .paragraph
        let oldStyle = original[.paragraphStyle] as? NSParagraphStyle

        // Clearing leaves the text where it is: an unaligned image is fine inline.
        let standsAlone = before.length == 0 && after.length == 0
        if alignment == nil, !standsAlone || oldBlock.kind != .paragraph {
            let range = NSRange(location: location, length: 1)
            editAttributes(in: range, name: "Image Alignment") {
                storage.addAttribute(.editorImage, value: image, range: $0)
            }
            return
        }

        let block = EditorBlock(kind: .paragraph, isQuoted: oldBlock.isQuoted)
        let style = NSMutableParagraphStyle()
        style.setParagraphStyle(EditorPresentation.paragraphStyle(for: block, merging: oldStyle))
        style.alignment = alignment?.textAlignment ?? .natural
        let imageAttributes: [NSAttributedString.Key: Any] = [
            .font: metrics.font(for: block), .editorBlock: block, .paragraphStyle: style,
        ]

        let replacement = NSMutableAttributedString()
        if before.length > 0 {
            // The text before ends in a new separator that carries its paragraph, as the
            // importer's separators do.
            replacement.append(storage.attributedSubstring(from: before))
            var separator: [NSAttributedString.Key: Any] = [.font: metrics.font(for: oldBlock), .editorBlock: oldBlock]
            separator[.paragraphStyle] = oldStyle
            replacement.append(NSAttributedString(string: "\n", attributes: separator))
        }
        let imageStart = paragraph.location + replacement.length
        let figure = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: selected))
        figure.addAttributes(imageAttributes, range: NSRange(location: 0, length: 1))
        figure.addAttribute(.editorImage, value: image, range: NSRange(location: 0, length: 1))
        replacement.append(figure)
        if after.length > 0 || hasSeparator {
            replacement.append(NSAttributedString(string: "\n", attributes: imageAttributes))
        }
        if after.length > 0 {
            // The text after keeps the original separator, attributes and all.
            replacement.append(
                storage.attributedSubstring(
                    from: NSRange(location: after.location, length: NSMaxRange(paragraph) - after.location)))
        }

        guard textView.shouldChangeText(in: paragraph, replacementString: replacement.string) else { return }
        storage.replaceCharacters(in: paragraph, with: replacement)
        textView.didChangeText()
        textView.undoManager?.setActionName("Image Alignment")
        textView.setSelectedRange(NSRange(location: imageStart, length: 1))
        refreshSelectionState()
    }

    /// The menu items' action: choosing the alignment the image already has clears it, so
    /// three checkable items cover both setting and clearing.
    func toggleImageAlignment(_ alignment: EditorImageAlignment) {
        setImageAlignment(selection.imageAlignment == alignment ? nil : alignment)
    }

    /// Narrower than this an image is hard to see and its handles cover it.
    static let minimumImageWidth = 16

    /// The image character when exactly one image is selected in rich text.
    var selectedImageRange: NSRange? {
        guard mode == .rich, let range = textView?.selectedRange(), range.length == 1,
            NSMaxRange(range) <= storage.length,
            storage.attribute(.editorImage, at: range.location, effectiveRange: nil) != nil
        else { return nil }
        return range
    }

    /// Resizes the selected image in proportion, held between ``minimumImageWidth`` and the
    /// width of the text; nil takes the width off again, so it goes out at its original size.
    func setImageWidth(_ width: Int?) {
        guard let textView, let range = selectedImageRange,
            var image = storage.attribute(.editorImage, at: range.location, effectiveRange: nil) as? EditorImage,
            let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil)
                as? NSTextAttachment
        else { return }
        let clamped = width.map { textView.clampedImageWidth(CGFloat($0), at: range.location) }
        guard clamped != image.width, let resized = attachment.resized(toWidth: clamped) else { return }
        image.width = clamped
        // A height beside a new width would stretch the image.
        image.attributes.removeAll { $0.name == "height" }
        editAttributes(in: range, name: "Resize Image") {
            storage.addAttributes([.editorImage: image, .attachment: resized], range: $0)
        }
    }

    /// Opens the description editor on the selected image.
    func editImageDescription() {
        guard let textView, let range = selectedImageRange else { return }
        textView.scrollRangeToVisible(range)
        let frame = textView.imageFrame(at: range.location) ?? .zero
        guard let scrollView = textView.enclosingScrollView else {
            imageDescriptionAnchor = frame
            return
        }
        // Only the part on screen: a popover cannot point at the far edge of a tall image.
        let visible = scrollView.convert(frame, from: textView).intersection(scrollView.bounds)
        imageDescriptionAnchor = visible.isNull ? scrollView.bounds : visible
    }

    /// Describes the selected image. An empty description marks it as decorative; nil takes
    /// the description off, which leaves a screen reader to say that there is an image.
    func setImageAlt(_ alt: String?) {
        guard let range = selectedImageRange,
            var image = storage.attribute(.editorImage, at: range.location, effectiveRange: nil) as? EditorImage,
            image.alt != alt
        else { return }
        image.alt = alt
        let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment
        let redrawn = attachment.flatMap { WebMarkupArt.redrawn($0, for: image) }
        editAttributes(in: range, name: "Image Description") {
            storage.addAttribute(.editorImage, value: image, range: $0)
            if let redrawn { storage.addAttribute(.attachment, value: redrawn, range: $0) }
        }
    }

    // MARK: - Find and replace

    func showFindAndReplace() {
        // `performTextFinderAction` reads the action off the sender's tag; a menu item is
        // the smallest thing that has one.
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        textView?.performTextFinderAction(item)
    }

    // MARK: - Undo

    func undo() { if textView != nil { undoManager.undo() } }
    func redo() { if textView != nil { undoManager.redo() } }

    // MARK: - Trigger insertion

    func insertMention(_ candidate: MentionCandidate) {
        guard let range = trigger?.range, let url = URL(string: "mailto:\(candidate.email)") else { return }
        trigger = nil
        var linkAttrs = typingAttributesForInsertion()
        linkAttrs[.link] = url
        let fragment = NSMutableAttributedString(string: "@\(candidate.displayName)", attributes: linkAttrs)
        fragment.append(NSAttributedString(string: " ", attributes: typingAttributesForInsertion()))
        insertFragment(fragment, replacing: range)
    }

    func insertTextBlock(_ block: EditorTextBlock) {
        guard let range = trigger?.range else { return }
        trigger = nil
        let fragment = imported(block.html)
        insertFragment(NSMutableAttributedString(attributedString: fragment), replacing: range)
    }

    func insertSmartPickerLink(_ link: SmartPickerLink) {
        guard let range = trigger?.range else { return }
        trigger = nil
        var linkAttrs = typingAttributesForInsertion()
        linkAttrs[.link] = link.url
        let fragment = NSMutableAttributedString(string: link.title, attributes: linkAttrs)
        fragment.append(NSAttributedString(string: " ", attributes: typingAttributesForInsertion()))
        insertFragment(fragment, replacing: range)
    }

    func cancelTrigger() {
        trigger = nil
    }

    // MARK: - Selection reflection

    func refreshSelectionState() {
        var state = EditorSelectionState()
        defer { if state != selection { selection = state } }
        guard let textView else { return }
        textView.invalidateImageHandles()
        let range = textView.selectedRange()
        let attrs: [NSAttributedString.Key: Any]
        if range.length > 0, range.location < storage.length {
            attrs = storage.attributes(at: range.location, effectiveRange: nil)
        } else {
            attrs = textView.typingAttributes
        }

        if let font = attrs[.font] as? NSFont {
            let block = attrs[.editorBlock] as? EditorBlock ?? .paragraph
            let expected = metrics.font(for: block)
            let traits = font.fontDescriptor.symbolicTraits
            state.isBold = traits.contains(.bold)
            state.isItalic = traits.contains(.italic)
            if let family = font.familyName, family != expected.familyName { state.fontFamily = family }
            if Int(font.pointSize.rounded()) != Int(expected.pointSize.rounded()) {
                state.fontSize = Int(font.pointSize.rounded())
            }
        }
        state.isUnderlined = (attrs[.underlineStyle] as? Int ?? 0) != 0
        state.isStruck = (attrs[.strikethroughStyle] as? Int ?? 0) != 0
        state.script = attrs[.superscript] as? Int ?? 0
        state.hasLink = attrs[.link] != nil
        if range.length == 1, range.location < storage.length,
            let image = storage.attribute(.editorImage, at: range.location, effectiveRange: nil) as? EditorImage
        {
            state.isImageSelected = true
            state.imageAlt = image.alt
            state.imageAlignment = storage.figureAlignment(at: range.location)
        }
        state.textColor = EditorColor.chosenTextColor(in: attrs)
        state.backgroundColor = attrs[.backgroundColor] as? NSColor
        let block = attrs[.editorBlock] as? EditorBlock ?? .paragraph
        state.blockKind = block.kind
        state.isQuoted = block.isQuoted
        if let style = attrs[.paragraphStyle] as? NSParagraphStyle {
            state.alignment = style.alignment
            state.direction = style.baseWritingDirection
        }

        // A trigger session dies the moment the caret leaves it. AppKit reports a typed
        // character's caret before the session has grown by it, which is not leaving.
        if let trigger, !textView.isInserting,
            !NSLocationInRange(
                range.location, NSRange(location: trigger.range.location, length: trigger.range.length + 1))
        {
            self.trigger = nil
        }
    }

    // MARK: - Shared edit plumbing

    private func selectedRange() -> NSRange {
        textView?.selectedRange() ?? NSRange(location: storage.length, length: 0)
    }

    private func typingAttributesForInsertion() -> [NSAttributedString.Key: Any] {
        var attrs = textView?.typingAttributes ?? baseAttributes()
        if attrs[.font] == nil { attrs[.font] = baseFont }
        if attrs[.editorBlock] == nil { attrs[.editorBlock] = EditorBlock.paragraph }
        return attrs
    }

    private func insertFragment(_ fragment: NSAttributedString, replacing range: NSRange? = nil) {
        guard let textView else { return }
        textView.insertText(fragment, replacementRange: range ?? textView.selectedRange())
        refreshSelectionState()
    }

    /// Attribute-only edit with its inverse registered: the before-image is captured, and
    /// because attribute edits never change length the range stays valid both ways.
    private func editAttributes(in range: NSRange, name: String, _ edit: (NSRange) -> Void) {
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return }
        registerAttributeUndo(in: range, actionName: name)
        storage.beginEditing()
        edit(range)
        storage.endEditing()
        updateTypingBlock()
        contentDidChange()
        refreshSelectionState()
    }

    /// Hands a paragraph's new block and alignment to the caret in it. The text view reads them
    /// only when the caret moves, so until then the toolbar would name the old ones and the
    /// next letter would be typed in them.
    private func updateTypingBlock() {
        guard let textView, textView.selectedRange().length == 0 else { return }
        let caret = textView.selectedRange().location
        let paragraph = (storage.string as NSString).paragraphRange(for: NSRange(location: caret, length: 0))
        guard paragraph.length > 0 else { return }
        let stored = storage.attributes(at: max(paragraph.location, caret - 1), effectiveRange: nil)
        var attrs = textView.typingAttributes
        if attrs[.editorBlock] as? EditorBlock != stored[.editorBlock] as? EditorBlock { attrs[.font] = stored[.font] }
        attrs[.editorBlock] = stored[.editorBlock]
        attrs[.paragraphStyle] = stored[.paragraphStyle]
        textView.typingAttributes = attrs
    }

    private func registerAttributeUndo(in range: NSRange, actionName: String) {
        let before = storage.attributedSubstring(from: range)
        undoManager.registerUndo(withTarget: self) { document in
            MainActor.assumeIsolated {
                document.registerAttributeUndo(in: range, actionName: actionName)
                // The length is unchanged, but the text view drops a selection that touches
                // replaced characters, and with it a selected image's handles.
                let selection = document.textView?.selectedRange()
                document.storage.replaceCharacters(in: range, with: before)
                if let selection { document.textView?.setSelectedRange(selection) }
                document.updateTypingBlock()
                document.contentDidChange()
                document.refreshSelectionState()
            }
        }
        undoManager.setActionName(actionName)
    }

    private func toggleTrait(_ trait: NSFontTraitMask, isOn: Bool, name: String) {
        let manager = NSFontManager.shared
        mutateFonts(name: name) { font, _ in
            isOn ? manager.convert(font, toNotHaveTrait: trait) : manager.convert(font, toHaveTrait: trait)
        }
    }

    private func toggleFlag(_ key: NSAttributedString.Key, isOn: Bool, name: String) {
        setValue(isOn ? nil : NSUnderlineStyle.single.rawValue, for: key, name: name)
    }

    private func setScript(_ script: Int) {
        setValue(script == 0 ? nil : script, for: .superscript, name: "Baseline")
    }

    private func setValue(_ value: Any?, for key: NSAttributedString.Key, name: String) {
        let range = selectedRange()
        if range.length > 0 {
            editAttributes(in: range, name: name) { target in
                if let value {
                    storage.addAttribute(key, value: value, range: target)
                } else {
                    storage.removeAttribute(key, range: target)
                }
            }
        } else if let textView {
            var attrs = textView.typingAttributes
            attrs[key] = value
            textView.typingAttributes = attrs
            refreshSelectionState()
        }
    }

    private func mutateFonts(name: String, _ transform: (NSFont, NSFont) -> NSFont) {
        let range = selectedRange()
        if range.length > 0 {
            editAttributes(in: range, name: name) { target in
                storage.enumerateAttributes(in: target) { attrs, runRange, _ in
                    let block = attrs[.editorBlock] as? EditorBlock ?? .paragraph
                    let expected = metrics.font(for: block)
                    let font = attrs[.font] as? NSFont ?? expected
                    storage.addAttribute(.font, value: transform(font, expected), range: runRange)
                }
            }
        } else if let textView {
            var attrs = textView.typingAttributes
            let block = attrs[.editorBlock] as? EditorBlock ?? .paragraph
            let expected = metrics.font(for: block)
            let font = attrs[.font] as? NSFont ?? expected
            attrs[.font] = transform(font, expected)
            textView.typingAttributes = attrs
            refreshSelectionState()
        }
    }

    /// Alignment and direction live inside the paragraph style, per paragraph, preserving
    /// everything else the style carries.
    private func mutateParagraphStyles(name: String, _ change: (NSMutableParagraphStyle) -> Void) {
        guard let textView else { return }
        let string = storage.string as NSString
        let paragraphs = string.paragraphRange(for: textView.selectedRange())
        guard paragraphs.length > 0 else {
            var attrs = textView.typingAttributes
            let style = NSMutableParagraphStyle()
            if let existing = attrs[.paragraphStyle] as? NSParagraphStyle { style.setParagraphStyle(existing) }
            change(style)
            attrs[.paragraphStyle] = style
            textView.typingAttributes = attrs
            refreshSelectionState()
            return
        }
        editAttributes(in: paragraphs, name: name) { target in
            var location = target.location
            while location < NSMaxRange(target) {
                let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
                let style = NSMutableParagraphStyle()
                if let existing = storage.attributes(at: paragraph.location, effectiveRange: nil)[.paragraphStyle]
                    as? NSParagraphStyle
                {
                    style.setParagraphStyle(existing)
                }
                change(style)
                storage.addAttribute(.paragraphStyle, value: style, range: paragraph)
                // An aligned figure draws with its paragraph's alignment but serialises the
                // image's, so text alignment applied to it moves the image too.
                if storage.figureAlignment(at: paragraph.location) != nil,
                    var image = storage.attribute(.editorImage, at: paragraph.location, effectiveRange: nil)
                        as? EditorImage
                {
                    image.alignment = EditorImageAlignment(style.alignment)
                    storage.addAttribute(
                        .editorImage, value: image, range: NSRange(location: paragraph.location, length: 1))
                }
                location = NSMaxRange(paragraph)
            }
        }
    }

    /// Block edits run over whole paragraphs: identity, fonts and paragraph style move
    /// together so the storage never half-describes a block.
    private func applyBlocks(name: String, _ transform: (EditorBlock) -> EditorBlock) {
        guard let textView else { return }
        let string = storage.string as NSString
        let paragraphs = string.paragraphRange(for: textView.selectedRange())
        guard paragraphs.length > 0 else {
            // Caret in an empty document: the change applies to what gets typed next.
            var attrs = textView.typingAttributes
            let block = transform(attrs[.editorBlock] as? EditorBlock ?? .paragraph)
            attrs[.editorBlock] = block
            attrs[.font] = metrics.font(for: block)
            let existing = attrs[.paragraphStyle] as? NSParagraphStyle
            attrs[.paragraphStyle] = EditorPresentation.paragraphStyle(for: block, merging: existing)
            textView.typingAttributes = attrs
            refreshSelectionState()
            return
        }
        editAttributes(in: paragraphs, name: name) { target in
            var location = target.location
            while location < NSMaxRange(target) {
                let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
                let old = storage.attributes(at: paragraph.location, effectiveRange: nil)
                let block = transform(old[.editorBlock] as? EditorBlock ?? .paragraph)
                storage.addAttribute(.editorBlock, value: block, range: paragraph)
                let existing = old[.paragraphStyle] as? NSParagraphStyle
                let style = EditorPresentation.paragraphStyle(for: block, merging: existing)
                storage.addAttribute(.paragraphStyle, value: style, range: paragraph)
                storage.enumerateAttribute(.font, in: paragraph) { value, runRange, _ in
                    let font = value as? NSFont ?? baseFont
                    var updated = metrics.font(for: block)
                    if font.fontDescriptor.symbolicTraits.contains(.italic) {
                        updated = NSFontManager.shared.convert(updated, toHaveTrait: .italicFontMask)
                    }
                    storage.addAttribute(.font, value: updated, range: runRange)
                }
                location = NSMaxRange(paragraph)
            }
        }
    }
}

/// What the toolbar reflects about the caret or selection.
struct EditorSelectionState: Equatable {
    var isBold = false
    var isItalic = false
    var isUnderlined = false
    var isStruck = false
    /// +1 sup, −1 sub.
    var script = 0
    var blockKind = EditorBlock.Kind.paragraph
    var isQuoted = false
    var alignment = NSTextAlignment.natural
    var direction = NSWritingDirection.natural
    /// nil means the default family/size for the block.
    var fontFamily: String?
    var fontSize: Int?
    var textColor: NSColor?
    var backgroundColor: NSColor?
    var hasLink = false
    /// Exactly one image is selected, so the image alignment commands apply.
    var isImageSelected = false
    /// The selected image's alignment as it will be sent; nil when it goes out unaligned.
    var imageAlignment: EditorImageAlignment?
    /// The selected image's description: nil when it has none, empty when it is decorative.
    var imageAlt: String?
}
