// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Testing

@testable import NextcloudMail

/// Resizing an embedded image: the document's operation, the handle drag and the context
/// menu. The window is real but never shown, so the geometry comes from a real layout.
@Suite("Image resize")
@MainActor
struct ImageResizeTests {

    enum TextStack: CaseIterable {
        case textKit1, textKit2
    }

    private final class Editor: NSObject, NSTextViewDelegate {
        let document = EditorDocument()
        let view: ComposerTextView
        private let window: NSWindow
        /// Text container 400 wide less 2 × 5 padding: the widest an image can be.
        static let maximumWidth = 390

        init(html: String, stack: TextStack = .textKit2) {
            let frame = CGRect(x: 0, y: 0, width: 416, height: 600)
            switch stack {
            case .textKit2:
                view = ComposerTextView.make(document: document)
            case .textKit1:
                let layoutManager = NSLayoutManager()
                document.storage.addLayoutManager(layoutManager)
                let container = NSTextContainer(size: CGSize(width: 0, height: 1_000_000))
                container.widthTracksTextView = true
                layoutManager.addTextContainer(container)
                view = ComposerTextView(frame: .zero, textContainer: container)
                view.document = document
                view.allowsUndo = true
                view.isVerticallyResizable = true
                view.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                view.textContainerInset = CGSize(width: 8, height: 8)
                document.textView = view
            }
            window = NSWindow(contentRect: frame, styleMask: [], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            super.init()
            view.frame = frame
            // As in the app: the text view fits its height to the text, and a scroll view is
            // what keeps its top where it was.
            let scrollView = NSScrollView(frame: frame)
            scrollView.documentView = view
            window.contentView = scrollView
            view.delegate = self
            document.setHTML(html)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            document.refreshSelectionState()
        }

        func select(_ location: Int, length: Int = 1) {
            view.setSelectedRange(NSRange(location: location, length: length))
            view.layoutSubtreeIfNeeded()
        }

        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }

        func press(_ point: CGPoint) throws {
            view.mouseDown(with: try event(.leftMouseDown, at: point))
            view.layoutSubtreeIfNeeded()
        }

        func drag(to point: CGPoint) throws {
            view.mouseDragged(with: try event(.leftMouseDragged, at: point))
            view.layoutSubtreeIfNeeded()
        }

        func release(_ point: CGPoint) throws {
            view.mouseUp(with: try event(.leftMouseUp, at: point))
            view.layoutSubtreeIfNeeded()
        }

        func attachment(at location: Int = 0) throws -> NSTextAttachment {
            try #require(
                document.storage.attribute(.attachment, at: location, effectiveRange: nil) as? NSTextAttachment)
        }
    }

    /// A 200 × 100 PNG.
    private static func source() throws -> String {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        return "data:image/png;base64,\(png.base64EncodedString())"
    }

    private static func image(width: Int? = nil) throws -> String {
        "<img src=\"\(try source())\"" + (width.map { " width=\"\($0)\"" } ?? "") + ">"
    }

    // MARK: - The document's operation

    @Test("a width keeps the aspect ratio, serialises, and counts as one edit")
    func setWidth() throws {
        let editor = Editor(html: "<p>a\(try Self.image())b</p>")
        editor.select(1)
        let revision = editor.document.revision
        editor.document.setImageWidth(120)
        #expect(editor.document.html() == "<p>a\(try Self.image(width: 120))b</p>")
        #expect(try editor.attachment(at: 1).bounds == CGRect(x: 0, y: 0, width: 120, height: 60))
        #expect(editor.document.revision == revision + 1)
        #expect(editor.view.selectedRange() == NSRange(location: 1, length: 1))

        // The same width again is not an edit.
        editor.document.setImageWidth(120)
        #expect(editor.document.revision == revision + 1)
    }

    @Test("reset takes the width off and draws the original size")
    func reset() throws {
        let editor = Editor(html: "<p>\(try Self.image(width: 50))</p>")
        editor.select(0)
        editor.document.setImageWidth(nil)
        #expect(editor.document.html() == "<p>\(try Self.image())</p>")
        #expect(try editor.attachment().bounds.size == CGSize(width: 200, height: 100))
    }

    @Test("widths are held between 16 px and the room the paragraph has")
    func clamping() throws {
        let editor = Editor(html: "<p>\(try Self.image())</p><blockquote><p>\(try Self.image())</p></blockquote>")
        editor.select(0)
        editor.document.setImageWidth(1)
        #expect(try editor.attachment().bounds.size == CGSize(width: 16, height: 8))
        editor.document.setImageWidth(5_000)
        #expect(try editor.attachment().bounds.width == CGFloat(Editor.maximumWidth))
        // A quote is indented, so there is less room in it.
        editor.select(2)
        editor.document.setImageWidth(5_000)
        #expect(
            try editor.attachment(at: 2).bounds.width
                == CGFloat(Editor.maximumWidth) - EditorPresentation.quoteIndent)
    }

    @Test("undo and redo restore width and size, and keep the image selected")
    func undo() throws {
        let editor = Editor(html: "<p>\(try Self.image(width: 100))</p>")
        editor.select(0)
        editor.document.setImageWidth(160)
        let undoManager = try #require(editor.view.undoManager)
        #expect(undoManager.undoActionName == "Resize Image")
        editor.document.undo()
        #expect(editor.document.html() == "<p>\(try Self.image(width: 100))</p>")
        #expect(try editor.attachment().bounds.size == CGSize(width: 100, height: 50))
        #expect(editor.document.selectedImageRange == NSRange(location: 0, length: 1))
        editor.document.redo()
        #expect(editor.document.html() == "<p>\(try Self.image(width: 160))</p>")
        #expect(try editor.attachment().bounds.size == CGSize(width: 160, height: 80))
    }

    @Test("a resized image keeps its alignment")
    func alignedImage() throws {
        let editor = Editor(html: "<p>\(try Self.image())</p>")
        editor.select(0)
        editor.document.setImageAlignment(.center)
        editor.document.setImageWidth(80)
        #expect(editor.document.selection.imageAlignment == .center)
        #expect(editor.document.html().contains("width=\"80\""))
    }

    @Test("nothing happens in plain text, or unless exactly one image is selected")
    func needsOneRichImage() throws {
        let html = "<p>a\(try Self.image())</p>"
        let editor = Editor(html: html)
        for selection in [
            NSRange(location: 0, length: 1), NSRange(location: 0, length: 2), NSRange(location: 1, length: 0),
        ] {
            editor.select(selection.location, length: selection.length)
            editor.document.setImageWidth(50)
            #expect(editor.document.html() == html)
            #expect(editor.view.imageHandles == nil)
        }

        editor.document.setMode(.plain)
        editor.select(1)
        editor.document.setImageWidth(50)
        #expect(editor.document.html() == html)
        #expect(editor.view.imageHandles == nil)
    }

    // MARK: - Dragging

    @Test("clicking an image selects it and frames it with handles", arguments: TextStack.allCases)
    func clickSelects(stack: TextStack) throws {
        let editor = Editor(html: "<p>above</p><p>\(try Self.image())</p>", stack: stack)
        editor.select(0, length: 0)
        let frame = try #require(editor.view.imageFrame(at: 6))
        #expect(frame.size == CGSize(width: 200, height: 100))
        try editor.press(CGPoint(x: frame.midX, y: frame.midY))
        #expect(editor.view.selectedRange() == NSRange(location: 6, length: 1))
        #expect(editor.view.imageHandles?.imageRect == frame)
        #expect((editor.view.textLayoutManager != nil) == (stack == .textKit2))

        editor.select(0, length: 0)
        #expect(editor.view.imageHandles == nil)
    }

    @Test("a drag resizes live and commits one edit on mouse up", arguments: TextStack.allCases)
    func dragCommitsOnce(stack: TextStack) throws {
        let editor = Editor(html: "<p>\(try Self.image())</p>", stack: stack)
        editor.select(0)
        let frame = try #require(editor.view.imageHandles?.imageRect)
        let html = editor.document.html()
        let revision = editor.document.revision

        try editor.press(CGPoint(x: frame.maxX, y: frame.maxY))
        try editor.drag(to: CGPoint(x: frame.maxX - 40, y: frame.maxY - 20))
        try editor.drag(to: CGPoint(x: frame.maxX - 100, y: frame.maxY - 50))
        // Live: drawn at the new size, nothing changed in the document yet.
        #expect(editor.view.imageHandles?.imageRect.size == CGSize(width: 100, height: 50))
        #expect(editor.document.html() == html)
        #expect(editor.document.revision == revision)

        try editor.release(CGPoint(x: frame.maxX - 100, y: frame.maxY - 50))
        #expect(editor.document.html() == "<p>\(try Self.image(width: 100))</p>")
        #expect(editor.document.revision == revision + 1)
        #expect(editor.view.imageHandles?.imageRect.size == CGSize(width: 100, height: 50))

        editor.document.undo()
        editor.view.layoutSubtreeIfNeeded()
        #expect(editor.document.html() == html)
        #expect(editor.view.imageHandles?.imageRect.size == frame.size)
        #expect(editor.view.undoManager?.canUndo == false)
    }

    @Test("every corner grows the image away from it and shrinks it towards it", arguments: ImageCorner.allCases)
    func corners(corner: ImageCorner) throws {
        let editor = Editor(html: "<p>\(try Self.image())</p>")
        editor.select(0)
        let frame = try #require(editor.view.imageHandles?.imageRect)
        let handle = corner.point(in: frame)
        try editor.press(handle)
        try editor.drag(to: CGPoint(x: handle.x + corner.direction.dx * 20, y: handle.y + corner.direction.dy * 10))
        #expect(try editor.attachment().bounds.size == CGSize(width: 220, height: 110))
        try editor.drag(to: CGPoint(x: handle.x - corner.direction.dx * 20, y: handle.y - corner.direction.dy * 10))
        #expect(try editor.attachment().bounds.size == CGSize(width: 180, height: 90))
    }

    @Test("a centred image keeps its corner under the pointer")
    func centredDrag() throws {
        let editor = Editor(html: "<p>\(try Self.image())</p>")
        editor.select(0)
        editor.document.setImageAlignment(.center)
        editor.view.layoutSubtreeIfNeeded()
        let frame = try #require(editor.view.imageHandles?.imageRect)
        #expect(frame.minX > 50)
        try editor.press(CGPoint(x: frame.maxX, y: frame.maxY))
        let target = CGPoint(x: frame.maxX - 30, y: frame.maxY - 30)
        try editor.drag(to: target)
        let resized = try #require(editor.view.imageHandles?.imageRect)
        #expect(abs(resized.maxX - target.x) <= 1)
        #expect(abs(resized.maxY - target.y) <= 1)
    }

    @Test("a drag past the limits stops at them")
    func dragClamps() throws {
        let editor = Editor(html: "<p>\(try Self.image())</p>")
        editor.select(0)
        let frame = try #require(editor.view.imageHandles?.imageRect)
        try editor.press(CGPoint(x: frame.maxX, y: frame.maxY))
        try editor.drag(to: CGPoint(x: frame.maxX + 900, y: frame.maxY + 900))
        #expect(try editor.attachment().bounds.width == CGFloat(Editor.maximumWidth))
        try editor.drag(to: CGPoint(x: frame.minX - 900, y: frame.minY - 900))
        #expect(try editor.attachment().bounds.width == CGFloat(EditorDocument.minimumImageWidth))
    }

    @Test("a click on a handle, a drag back to the start, and Escape are not edits")
    func noEdit() throws {
        let editor = Editor(html: "<p>\(try Self.image())</p>")
        editor.select(0)
        let html = editor.document.html()
        let revision = editor.document.revision
        let frame = try #require(editor.view.imageHandles?.imageRect)
        let handle = CGPoint(x: frame.maxX, y: frame.maxY)
        let elsewhere = CGPoint(x: frame.maxX - 50, y: frame.maxY - 25)

        try editor.press(handle)
        try editor.release(handle)

        try editor.press(handle)
        try editor.drag(to: elsewhere)
        try editor.drag(to: handle)
        try editor.release(handle)

        try editor.press(handle)
        try editor.drag(to: elsewhere)
        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        editor.view.keyDown(with: escape)
        #expect(editor.view.imageResize == nil)

        #expect(editor.document.html() == html)
        #expect(editor.document.revision == revision)
        #expect(try editor.attachment().displaySize == CGSize(width: 200, height: 100))
        #expect(editor.view.undoManager?.canUndo == false)
    }

    @Test("content replaced under a drag ends it")
    func replacedDuringDrag() throws {
        let editor = Editor(html: "<p>\(try Self.image())</p>")
        editor.select(0)
        let frame = try #require(editor.view.imageHandles?.imageRect)
        let handle = CGPoint(x: frame.maxX, y: frame.maxY)
        try editor.press(handle)
        try editor.drag(to: CGPoint(x: handle.x - 50, y: handle.y - 25))
        editor.document.setHTML("<p>\(try Self.image())</p>")
        editor.select(0)
        try editor.release(handle)
        #expect(editor.document.html() == "<p>\(try Self.image())</p>")
    }

    @Test("the handles frame the whole image when it is partly scrolled away", arguments: TextStack.allCases)
    func scrolledImage(stack: TextStack) throws {
        let text = String(repeating: "<p>line</p>", count: 100)
        let editor = Editor(html: "<p>\(try Self.image())</p>\(text)", stack: stack)
        editor.select(0)
        let frame = try #require(editor.view.imageHandles?.imageRect)
        if stack == .textKit1 {
            // Laid out in the background otherwise, and until then too short to scroll.
            editor.view.layoutManager?.ensureLayout(for: try #require(editor.view.textContainer))
            editor.view.sizeToFit()
        }
        editor.view.scroll(CGPoint(x: 0, y: 20))
        #expect(editor.view.visibleRect.minY == 20)
        editor.document.setImageWidth(180)
        editor.view.layoutSubtreeIfNeeded()
        #expect(
            editor.view.imageHandles?.imageRect == CGRect(origin: frame.origin, size: CGSize(width: 180, height: 90)))
    }

    @Test("the handles follow the image when the editor changes width")
    func handlesFollowLayout() throws {
        let editor = Editor(html: "<p>\(try Self.image())</p>")
        editor.select(0)
        editor.document.setImageAlignment(.right)
        editor.view.layoutSubtreeIfNeeded()
        let before = try #require(editor.view.imageHandles?.imageRect)
        editor.view.setFrameSize(CGSize(width: 316, height: 600))
        editor.view.layoutSubtreeIfNeeded()
        let after = try #require(editor.view.imageHandles?.imageRect)
        #expect(after.minX == before.minX - 100)
    }

    // MARK: - Context menu

    @Test("the context menu offers fractions of the original width, and a reset")
    func contextMenu() throws {
        let editor = Editor(html: "<p>\(try Self.image(width: 50))</p>")
        let frame = try #require(editor.view.imageFrame(at: 0))
        let click = try editor.event(.rightMouseDown, at: CGPoint(x: frame.midX, y: frame.midY))

        func item(_ title: String, in menu: NSMenu?) throws -> NSMenuItem {
            try #require(menu?.items.first { $0.title == title })
        }
        func choose(_ item: NSMenuItem) throws {
            let menu = try #require(item.menu)
            menu.performActionForItem(at: menu.index(of: item))
        }

        let widths = try item("Image Width", in: editor.view.menu(for: click)).submenu
        #expect(widths?.items.map(\.title) == [0.25, 0.5, 0.75, 1].map { $0.formatted(.percent) })
        #expect(widths?.items.map(\.state) == [.on, .off, .off, .off])
        try choose(try item(0.75.formatted(.percent), in: widths))
        #expect(editor.document.html() == "<p>\(try Self.image(width: 150))</p>")

        try choose(try item("Reset Image Size", in: editor.view.menu(for: click)))
        #expect(editor.document.html() == "<p>\(try Self.image())</p>")
    }
}
