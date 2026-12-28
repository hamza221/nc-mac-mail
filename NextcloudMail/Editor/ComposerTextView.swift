// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudPlatform
import UniformTypeIdentifiers

/// The TextKit 2 `NSTextView` under the composer.
///
/// Three jobs beyond being a text view, all of them security- or model-shaped:
///
/// - **Paste is restricted and routed.** The readable pasteboard types are plain text, RTF,
///   RTFD, images, HTML and file URLs — nothing else. HTML goes through ``HTMLImporter``
///   only, never AppKit's WebKit-backed HTML reading, so pasting cannot make a network
///   request. RTF is normalised to the attribute set the serialiser understands.
/// - **Files are attachments.** A pasted or dropped file — including a screenshot sitting
///   on the pasteboard as raw image data — is reported through ``onFileDrop`` and never
///   becomes inline content (§6.5).
/// - **Triggers.** `:`/`@`/`!`/`/` typed at a word boundary open a session
///   ([ADR-0074](../../docs/decisions/0074-editor-triggers.md)); this view detects, the
///   document publishes, the SwiftUI layer draws.
final class ComposerTextView: NSTextView {

    weak var document: EditorDocument?
    var onFileDrop: ((EditorDroppedFile) -> Void)?

    static let inset = CGSize(width: 8, height: 8)
    /// `NSTextContainer`'s default.
    static let lineFragmentPadding: CGFloat = 5

    /// The outline and handles over the selected image, nil when none is selected.
    var imageHandles: ImageHandlesView?
    /// The handle drag in progress.
    var imageResize: ImageResizeSession?
    var imageHandleStyle = ImageHandleStyle() {
        didSet { if imageHandleStyle != oldValue { invalidateImageHandles() } }
    }

    /// The TextKit 2 chain, built by hand because only the convenience factory — which
    /// cannot return a subclass — builds it for you.
    ///
    /// The web dialect has tables, which TextKit 2 does not lay out, so it gets TextKit 1.
    static func make(document: EditorDocument) -> ComposerTextView {
        let container = NSTextContainer(size: CGSize(width: 0, height: 1_000_000))
        container.widthTracksTextView = true
        switch document.dialect {
        case .canonical:
            let contentStorage = NSTextContentStorage()
            contentStorage.textStorage = document.storage
            let layoutManager = NSTextLayoutManager()
            contentStorage.addTextLayoutManager(layoutManager)
            layoutManager.textContainer = container
        case .web:
            let layoutManager = ListMarkerLayoutManager()
            document.storage.addLayoutManager(layoutManager)
            layoutManager.addTextContainer(container)
        }

        let view = ComposerTextView(frame: .zero, textContainer: container)
        view.document = document
        document.textView = view
        // Steps recorded by the view before this one would act on that view.
        document.undoManager.removeAllActions()
        document.refreshUndoState()
        view.allowsUndo = true
        view.isRichText = true
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        // Graphics arrive as attachments through our own routing, never AppKit's.
        view.importsGraphics = false
        view.allowsImageEditing = false
        view.isAutomaticLinkDetectionEnabled = false
        view.typingAttributes = document.baseAttributes()
        view.isVerticallyResizable = true
        // A view built from a container has a zero `maxSize`, and AppKit clamps to it: the
        // view would stay as tall as its scroll view and long text could not be scrolled to.
        view.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainerInset = inset
        return view
    }

    override var undoManager: UndoManager? { document?.undoManager ?? super.undoManager }

    // MARK: - Pasteboard restriction

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        guard document?.mode != .plain else { return [.string] }
        return [.fileURL, .png, .tiff, .html, .rtfd, .rtf, .string]
    }

    override func paste(_ sender: Any?) {
        readAllowedContent(from: NSPasteboard.general)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        if let text = NSPasteboard.general.string(forType: .string) {
            insertText(text, replacementRange: selectedRange())
        }
    }

    override func pasteAsRichText(_ sender: Any?) {
        paste(sender)
    }

    /// The choke point the drag machinery also goes through. `.html` must never reach
    /// `super`: AppKit reads it with WebKit, which can fetch.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        switch type {
        case .html:
            guard let html = pboard.string(forType: .html) else { return false }
            insertImported(html: html)
            return true
        case .rtf:
            guard let data = pboard.data(forType: .rtf),
                let text = NSAttributedString(rtf: data, documentAttributes: nil)
            else { return false }
            insertNormalized(text)
            return true
        case .rtfd:
            guard let data = pboard.data(forType: .rtfd),
                let text = NSAttributedString(rtfd: data, documentAttributes: nil)
            else { return false }
            insertNormalized(text)
            return true
        case .png, .tiff:
            return reportImageData(on: pboard)
        case .fileURL:
            return reportFileURLs(on: pboard)
        default:
            return super.readSelection(from: pboard, type: type)
        }
    }

    private func readAllowedContent(from pboard: NSPasteboard) {
        let types = pboard.types ?? []
        if document?.mode == .plain {
            if let text = pboard.string(forType: .string) {
                insertText(text, replacementRange: selectedRange())
            }
            return
        }
        // Files first, then raw images (a screenshot), then markup, then text: the order
        // decides what a multi-flavour pasteboard becomes. Office apps put a picture of the
        // copied text beside it, so an image counts only when there is no text.
        if types.contains(.fileURL), reportFileURLs(on: pboard) { return }
        let hasText = pboard.string(forType: .string)?.isEmpty == false
        if !hasText, types.contains(.png) || types.contains(.tiff), reportImageData(on: pboard) { return }
        if types.contains(.html), readSelection(from: pboard, type: .html) { return }
        if types.contains(.rtfd), readSelection(from: pboard, type: .rtfd) { return }
        if types.contains(.rtf), readSelection(from: pboard, type: .rtf) { return }
        if let text = pboard.string(forType: .string) {
            insertText(text, replacementRange: selectedRange())
        }
    }

    private func reportFileURLs(on pboard: NSPasteboard) -> Bool {
        let urls = (pboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []).filter(\.isFileURL)
        guard !urls.isEmpty else { return false }
        for url in urls { onFileDrop?(.url(url)) }
        return true
    }

    private func reportImageData(on pboard: NSPasteboard) -> Bool {
        if let data = pboard.data(forType: .png) {
            onFileDrop?(.data(data, preferredName: "Pasted image.png"))
            return true
        }
        if let data = pboard.data(forType: .tiff) {
            onFileDrop?(.data(data, preferredName: "Pasted image.tiff"))
            return true
        }
        return false
    }

    private func insertImported(html: String) {
        guard let document else { return }
        insertText(fitted(document.imported(html)), replacementRange: selectedRange())
    }

    private func insertNormalized(_ text: NSAttributedString) {
        guard let document else { return }
        let normalized = PasteNormalizer.normalize(text, metrics: document.metrics) { [weak self] dropped in
            self?.onFileDrop?(dropped)
        }
        insertText(fitted(normalized), replacementRange: selectedRange())
    }

    /// Pasted paragraphs join the table cell they land in, and a pasted table starts on a line
    /// of its own. Left alone, the paste's paragraph style would end the cell around it.
    private func fitted(_ fragment: NSAttributedString) -> NSAttributedString {
        guard document?.dialect == .web, fragment.length > 0, let storage = textStorage else { return fragment }
        let caret = selectedRange().location
        let string = storage.string as NSString
        let paragraph = string.paragraphRange(for: NSRange(location: caret, length: 0))
        let here =
            paragraph.length > 0
            ? storage.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle
            : typingAttributes[.paragraphStyle] as? NSParagraphStyle
        let outer = here?.textBlocks ?? []
        let result = NSMutableAttributedString(attributedString: fragment)
        let first = result.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        let startsWithTable = first?.textBlocks.isEmpty == false
        result.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: result.length)) { value, range, _ in
            let style = NSMutableParagraphStyle()
            if let existing = value as? NSParagraphStyle { style.setParagraphStyle(existing) }
            style.textBlocks = outer + style.textBlocks
            result.addAttribute(.paragraphStyle, value: style, range: range)
        }
        if startsWithTable, caret > paragraph.location {
            var attributes = typingAttributes
            attributes[.paragraphStyle] = here
            result.insert(NSAttributedString(string: "\n", attributes: attributes), at: 0)
        }
        return result
    }

    // MARK: - Copying

    /// The web dialect also copies as its own HTML: RTF has no word for most of it.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        let types = super.writablePasteboardTypes
        return document?.dialect == .web && document?.mode == .rich ? [.html] + types : types
    }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .html, let document, document.dialect == .web, let storage = textStorage else {
            return super.writeSelection(to: pboard, type: type)
        }
        let selected = storage.attributedSubstring(from: selectedRange())
        return pboard.setString(WebMarkupSerializer.html(from: selected, baseFont: document.baseFont), forType: .html)
    }

    // MARK: - Lists

    override func insertTab(_ sender: Any?) {
        guard !indentsList(by: 1) else { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        guard !indentsList(by: -1) else { return }
        super.insertBacktab(sender)
    }

    private func indentsList(by step: Int) -> Bool {
        guard let document, document.dialect == .web, case .listItem = document.selection.blockKind else {
            return false
        }
        document.changeListDepth(by: step)
        return true
    }

    // MARK: - Drops

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let pboard = sender.draggingPasteboard
        let types = pboard.types ?? []
        if types.contains(.fileURL) { return reportFileURLs(on: pboard) }
        if types.contains(.png) || types.contains(.tiff) { return reportImageData(on: pboard) }
        // Markup and text drops land through readSelection(from:type:), which routes HTML
        // through the importer.
        return super.performDragOperation(sender)
    }

    // MARK: - Image resizing

    override func layout() {
        super.layout()
        placeImageHandles()
    }

    override func mouseDown(with event: NSEvent) {
        if beginImageResize(with: event) || selectImage(with: event) { return }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if !continueImageResize(with: event) { super.mouseDragged(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if !endImageResize() { super.mouseUp(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        if !showResizeCursor(for: event) { super.mouseMoved(with: event) }
    }

    override func cursorUpdate(with event: NSEvent) {
        if !showResizeCursor(for: event) { super.cursorUpdate(with: event) }
    }

    /// During a handle drag Escape abandons it and nothing else types: the selected image
    /// would be replaced under the pointer.
    override func keyDown(with event: NSEvent) {
        guard imageResize != nil else { return super.keyDown(with: event) }
        if event.charactersIgnoringModifiers == "\u{1B}" { cancelImageResize() }
    }

    // MARK: - Image menu

    /// Right-clicking an image selects it and offers the web's three image styles at the
    /// top of the menu, where CKEditor shows its image toolbar, then its width and description.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard let document, document.mode == .rich, let image = imageRange(under: event) else { return menu }
        setSelectedRange(image)
        document.refreshSelectionState()
        let current = document.selection.imageAlignment
        var items = EditorImageAlignment.allCases.map { alignment in
            let item = NSMenuItem(title: alignment.title, action: #selector(alignImage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = alignment.rawValue
            item.state = alignment == current ? .on : .off
            return item
        }
        items.append(.separator())
        items += imageSizeMenuItems(at: image.location)
        let description = NSMenuItem(
            title: String(localized: "Image Description…"), action: #selector(editImageDescription(_:)),
            keyEquivalent: "")
        description.target = self
        items += [description, .separator()]
        for (index, item) in items.enumerated() { menu.insertItem(item, at: index) }
        return menu
    }

    /// The image character whose glyph is under the pointer: the insertion index lands on
    /// either side of it depending on which half was clicked, so both neighbours are asked.
    func imageRange(under event: NSEvent) -> NSRange? {
        imageRange(at: convert(event.locationInWindow, from: nil))
    }

    func imageRange(at point: CGPoint) -> NSRange? {
        guard let storage = textStorage else { return nil }
        if document?.dialect == .web {
            // In a table AppKit's insertion index can name the neighbouring cell. A signature
            // holds few images, so asking each for its frame is cheap.
            var found: NSRange?
            storage.enumerateAttribute(.editorImage, in: NSRange(location: 0, length: storage.length)) {
                value, range, stop in
                guard value != nil else { return }
                for location in range.location..<NSMaxRange(range)
                where imageFrame(at: location)?.contains(point) == true {
                    found = NSRange(location: location, length: 1)
                    stop.pointee = true
                }
            }
            return found
        }
        let index = characterIndexForInsertion(at: point)
        for candidate in [index, index - 1] where candidate >= 0 && candidate < storage.length {
            guard storage.attribute(.editorImage, at: candidate, effectiveRange: nil) != nil else { continue }
            if imageFrame(at: candidate)?.contains(point) == true { return NSRange(location: candidate, length: 1) }
        }
        return nil
    }

    @objc private func alignImage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let alignment = EditorImageAlignment(rawValue: raw)
        else { return }
        document?.toggleImageAlignment(alignment)
    }

    @objc private func editImageDescription(_ sender: NSMenuItem) {
        document?.editImageDescription()
    }

    // MARK: - Triggers

    /// An insertion is under way and the trigger session has not taken it in yet.
    private(set) var isInserting = false

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string
        let emojiTriggerLocation = pendingEmojiTriggerLocation
        isInserting = true
        super.insertText(string, replacementRange: replacementRange)
        isInserting = false
        guard let typed else { return }
        if let emojiTriggerLocation {
            consumeEmojiTrigger(at: emojiTriggerLocation, typed: typed)
            return
        }
        afterTyping(typed)
    }

    override func deleteBackward(_ sender: Any?) {
        super.deleteBackward(sender)
        pendingEmojiTriggerLocation = nil
        guard let document, let session = document.trigger else { return }
        let caret = selectedRange().location
        if caret <= session.range.location {
            document.cancelTrigger()
        } else {
            updateSession(caret: caret)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        pendingEmojiTriggerLocation = nil
        if document?.trigger != nil {
            document?.cancelTrigger()
            return
        }
        super.cancelOperation(sender)
    }

    /// Where a just-typed `:` sits while the system palette is up. Not a full session: the
    /// palette is its own UI and the only question left is whether to remove the colon.
    private var pendingEmojiTriggerLocation: Int?

    private func afterTyping(_ typed: String) {
        guard let document else { return }
        let caret = selectedRange().location

        if document.trigger != nil {
            if typed.count == 1, let character = typed.first,
                character.isWhitespace || character.isNewline
            {
                document.cancelTrigger()
            } else {
                updateSession(caret: caret)
            }
            return
        }

        guard typed.count == 1, let character = typed.first,
            let kind = TriggerSession.Kind(rawValue: character),
            isWordBoundary(before: caret - 1)
        else { return }
        // Triggers that insert formatted results are rich-mode behaviour; the palette
        // inserts plain characters and works in both.
        if document.mode == .plain, kind != .emoji { return }

        if kind == .emoji {
            pendingEmojiTriggerLocation = caret - 1
            NCEmojiPalette.present()
            return
        }
        document.trigger = TriggerSession(
            kind: kind,
            range: NSRange(location: caret - 1, length: 1),
            query: "",
            caretRect: caretRectInScrollView())
    }

    private func updateSession(caret: Int) {
        guard let document, var session = document.trigger else { return }
        guard caret > session.range.location, let storage = textStorage else {
            document.cancelTrigger()
            return
        }
        let queryRange = NSRange(
            location: session.range.location + 1,
            length: caret - session.range.location - 1)
        guard NSMaxRange(queryRange) <= storage.length else {
            document.cancelTrigger()
            return
        }
        session.query = (storage.string as NSString).substring(with: queryRange)
        session.range = NSRange(location: session.range.location, length: caret - session.range.location)
        session.caretRect = caretRectInScrollView()
        document.trigger = session
    }

    /// The palette inserts at the caret. An emoji right after the trigger consumes the
    /// colon; anything else — including the Space the web client cancels on — keeps it.
    private func consumeEmojiTrigger(at location: Int, typed: String) {
        pendingEmojiTriggerLocation = nil
        // `isExtendedPictographic` is not surfaced by Swift; presentation-default emoji
        // plus the pictographic planes above U+238C is the standard approximation.
        guard let scalar = typed.unicodeScalars.first,
            scalar.properties.isEmojiPresentation || (scalar.properties.isEmoji && scalar.value > 0x238C)
        else { return }
        let colonRange = NSRange(location: location, length: 1)
        guard let storage = textStorage, NSMaxRange(colonRange) <= storage.length,
            (storage.string as NSString).substring(with: colonRange) == ":",
            shouldChangeText(in: colonRange, replacementString: "")
        else { return }
        storage.replaceCharacters(in: colonRange, with: "")
        didChangeText()
    }

    private func isWordBoundary(before location: Int) -> Bool {
        guard location > 0 else { return true }
        guard let storage = textStorage, location <= storage.length else { return true }
        let previous = (storage.string as NSString).substring(with: NSRange(location: location - 1, length: 1))
        guard let character = previous.first else { return true }
        return character.isWhitespace || character.isNewline || character == "\u{2028}"
    }

    /// The caret rectangle in the enclosing scroll view's space, which is the coordinate
    /// space the SwiftUI popover overlays.
    private func caretRectInScrollView() -> CGRect {
        let caret = selectedRange()
        var rect = firstRect(forCharacterRange: NSRange(location: caret.location, length: 0), actualRange: nil)
        guard let window, let scrollView = enclosingScrollView else { return .zero }
        rect = window.convertFromScreen(rect)
        return scrollView.convert(rect, from: nil)
    }
}
