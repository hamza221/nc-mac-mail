// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI

/// Resizing an embedded image by its corners, as the web composer's CKEditor does
/// ([ADR-0134](../../docs/decisions/0134-images-resize-by-an-overlay-and-one-width.md)).
///
/// The handles are an overlay, not text drawing: TextKit 2 draws its fragments in subviews
/// that would cover anything `draw(_:)` paints. A drag previews by swapping the attachment
/// only, so ``EditorImage`` — what a draft saved mid-drag serialises — changes once, on
/// mouse up, through ``EditorDocument/setImageWidth(_:)``.
extension ComposerTextView {

    // MARK: - Geometry

    /// Where the image at `location` draws, in this view's coordinates. Asked of the layout
    /// rather than of `firstRect(forCharacterRange:actualRange:)`, which clips to the
    /// visible part and so moves the corners of an image that is half scrolled away.
    ///
    /// `layoutManager` is only read when there is no `textLayoutManager`: touching it on a
    /// TextKit 2 view silently downgrades the view to TextKit 1.
    func imageFrame(at location: Int) -> CGRect? {
        guard let textStorage, location >= 0, location < textStorage.length else { return nil }
        let character = NSRange(location: location, length: 1)
        var segment: CGRect?
        var baseline: CGFloat = 0
        if let textLayoutManager {
            guard let content = textLayoutManager.textContentManager,
                let start = content.location(content.documentRange.location, offsetBy: location),
                let end = content.location(start, offsetBy: 1),
                let range = NSTextRange(location: start, end: end)
            else { return nil }
            textLayoutManager.ensureLayout(for: range)
            textLayoutManager.enumerateTextSegments(in: range, type: .standard, options: []) { _, rect, offset, _ in
                segment = rect
                baseline = rect.minY + offset
                return false
            }
        } else if let layoutManager, let textContainer {
            let glyphs = layoutManager.glyphRange(forCharacterRange: character, actualCharacterRange: nil)
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            segment = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            baseline = line.minY + layoutManager.location(forGlyphAt: glyphs.location).y
        }
        guard var frame = segment else { return nil }
        // The segment is as tall as its line; the image itself stands on the baseline.
        if let size = attachment(at: location)?.displaySize {
            frame = CGRect(x: frame.minX, y: baseline - size.height, width: size.width, height: size.height)
        }
        return frame.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// A whole number of pixels between the smallest useful image and the room the image's
    /// paragraph has. A view that is not laid out yet has no width to hold anything to.
    func clampedImageWidth(_ width: CGFloat, at location: Int) -> Int {
        let minimum = CGFloat(EditorDocument.minimumImageWidth)
        var available = CGFloat.greatestFiniteMagnitude
        if let textContainer, let textStorage, location < textStorage.length {
            let style = textStorage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
            let indent = max(style?.headIndent ?? 0, style?.firstLineHeadIndent ?? 0)
            let room = (textContainer.size.width - 2 * textContainer.lineFragmentPadding - indent).rounded(.down)
            if room >= minimum { available = room }
        }
        return Int(min(max(width.rounded(), minimum), available, CGFloat(Int32.max)))
    }

    private func attachment(at location: Int) -> NSTextAttachment? {
        textStorage?.attribute(.attachment, at: location, effectiveRange: nil) as? NSTextAttachment
    }

    // MARK: - Handles

    /// The selected image may have changed, moved or gone. Placing the handles needs layout,
    /// which is not safe to ask for from inside an edit, so it waits for ``layout()``.
    func invalidateImageHandles() {
        if imageHandles != nil || document?.selectedImageRange != nil { needsLayout = true }
    }

    func placeImageHandles() {
        guard let location = document?.selectedImageRange?.location,
            attachment(at: location)?.displaySize != nil,
            let frame = imageFrame(at: location)
        else {
            imageHandles?.removeFromSuperview()
            imageHandles = nil
            return
        }
        let handles = imageHandles ?? ImageHandlesView(pointerOwner: self)
        if imageHandles == nil {
            imageHandles = handles
            addSubview(handles, positioned: .above, relativeTo: nil)
        }
        handles.style = imageHandleStyle
        handles.imageRect = frame
    }

    // MARK: - Pointer

    /// A plain click on an image selects it, which is what shows its handles. AppKit would
    /// put the caret beside it instead. Modified clicks keep their text meaning.
    func selectImage(with event: NSEvent) -> Bool {
        guard isPlainClick(event), document?.mode == .rich, !hasMarkedText(), let image = imageRange(under: event)
        else { return false }
        setSelectedRange(image)
        document?.refreshSelectionState()
        return true
    }

    func beginImageResize(with event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        guard isPlainClick(event), let corner = imageHandles?.corner(at: point),
            let location = document?.selectedImageRange?.location,
            let original = attachment(at: location), let size = original.displaySize
        else { return false }
        // An image wider than the text starts from the widest it can become; otherwise the
        // pointer would have to cover the overhang before anything moved.
        let width = min(size.width, CGFloat(clampedImageWidth(size.width, at: location)))
        let style = textStorage?.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
        imageResize = ImageResizeSession(
            corner: corner,
            origin: point,
            size: CGSize(width: width, height: width * size.height / size.width),
            isCentered: style?.alignment == .center,
            original: original,
            preview: original)
        corner.cursor.set()
        return true
    }

    func continueImageResize(with event: NSEvent) -> Bool {
        guard var session = imageResize else { return false }
        guard let range = range(of: session.preview) else {
            // The content was replaced under the drag: there is nothing left to resize.
            imageResize = nil
            return true
        }
        let point = convert(event.locationInWindow, from: nil)
        let width = clampedImageWidth(session.width(at: point), at: range.location)
        guard width != session.width, let preview = session.original.resized(toWidth: width) else { return true }
        textStorage?.addAttribute(.attachment, value: preview, range: range)
        session.preview = preview
        session.width = width
        imageResize = session
        invalidateImageHandles()
        return true
    }

    func endImageResize() -> Bool {
        guard let session = imageResize else { return false }
        let range = cancelImageResize()
        // Back where it started is not an edit, and the preview was never one.
        guard let width = session.width, let range, range == document?.selectedImageRange,
            CGFloat(width) != session.original.displaySize?.width
        else { return true }
        document?.setImageWidth(width)
        return true
    }

    /// Puts the original attachment back, so an undo step taken next captures the real
    /// before-image. Returns where the image is now.
    @discardableResult
    func cancelImageResize() -> NSRange? {
        guard let session = imageResize else { return nil }
        imageResize = nil
        guard let range = range(of: session.preview) else { return nil }
        if session.preview !== session.original {
            textStorage?.addAttribute(.attachment, value: session.original, range: range)
            invalidateImageHandles()
        }
        return range
    }

    /// Found by identity: an undo or a sync can move the image while the button is down.
    private func range(of attachment: NSTextAttachment) -> NSRange? {
        guard let textStorage else { return nil }
        var found: NSRange?
        textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textStorage.length)) {
            value, range, stop in
            guard value as? NSTextAttachment === attachment else { return }
            found = range
            stop.pointee = true
        }
        return found
    }

    /// The text view sets the I-beam on every pointer move, subview or not, so it has to be
    /// the one to leave the handles alone.
    func showResizeCursor(for event: NSEvent) -> Bool {
        guard let corner = imageHandles?.corner(at: convert(event.locationInWindow, from: nil)) else { return false }
        corner.cursor.set()
        return true
    }

    private func isPlainClick(_ event: NSEvent) -> Bool {
        event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command])
    }

    // MARK: - Menu

    /// The way to resize without dragging: fractions of the original width, and a reset.
    /// Empty for an image that could not be decoded, which has no size to take them from.
    func imageSizeMenuItems(at location: Int) -> [NSMenuItem] {
        guard let original = attachment(at: location)?.naturalSize else { return [] }
        let current = (textStorage?.attribute(.editorImage, at: location, effectiveRange: nil) as? EditorImage)?.width
        let widths = NSMenu()
        for percent in [25, 50, 75, 100] {
            let width = Int((original.width * CGFloat(percent) / 100).rounded())
            let item = NSMenuItem(
                title: (Double(percent) / 100).formatted(.percent),
                action: #selector(chooseImageWidth(_:)), keyEquivalent: "")
            item.target = self
            item.tag = width
            item.state = width == current ?? Int(original.width.rounded()) ? .on : .off
            widths.addItem(item)
        }
        let submenu = NSMenuItem(title: String(localized: "Image Width"), action: nil, keyEquivalent: "")
        submenu.submenu = widths
        let reset = NSMenuItem(
            title: String(localized: "Reset Image Size"), action: #selector(resetImageWidth(_:)), keyEquivalent: "")
        reset.target = self
        return [submenu, reset]
    }

    @objc private func chooseImageWidth(_ sender: NSMenuItem) {
        document?.setImageWidth(sender.tag)
    }

    @objc private func resetImageWidth(_ sender: NSMenuItem) {
        document?.setImageWidth(nil)
    }
}

extension NSTextAttachment {
    /// The decoded image's own size; nil when there is none to resize.
    var naturalSize: CGSize? {
        guard let size = image?.size, size.width > 0, size.height > 0 else { return nil }
        return size
    }

    /// The size it draws at: its bounds, or the image's own size when they are empty.
    var displaySize: CGSize? {
        guard let naturalSize else { return nil }
        return bounds.isEmpty ? naturalSize : bounds.size
    }

    /// The same image at another width, in proportion; nil is its own size. A new object,
    /// because the old one is what the undo stack holds.
    func resized(toWidth width: Int?) -> NSTextAttachment? {
        guard let naturalSize else { return nil }
        let width = width.map { CGFloat($0) } ?? naturalSize.width
        let resized = NSTextAttachment()
        resized.image = image
        resized.bounds = CGRect(x: 0, y: 0, width: width, height: width * naturalSize.height / naturalSize.width)
        return resized
    }
}

/// One drag of one handle.
struct ImageResizeSession {
    let corner: ImageCorner
    /// Where the pointer went down, in the text view's coordinates.
    let origin: CGPoint
    /// The size the drag is measured from.
    let size: CGSize
    /// A centred image grows on both sides, so its corner moves half as far as its width.
    let isCentered: Bool
    let original: NSTextAttachment
    /// What the storage holds in place of `original` while the button is down.
    var preview: NSTextAttachment
    /// nil until the pointer first moves.
    var width: Int?

    /// The width whose corner is closest to the pointer: the movement projected on the line
    /// the corner travels, so the image follows a drag in any direction without jumping.
    func width(at point: CGPoint) -> CGFloat {
        let travel = CGVector(dx: isCentered ? size.width / 2 : size.width, dy: size.height)
        let moved = CGVector(
            dx: (point.x - origin.x) * corner.direction.dx,
            dy: (point.y - origin.y) * corner.direction.dy)
        let growth =
            (moved.dx * travel.dx + moved.dy * travel.dy) / (travel.dx * travel.dx + travel.dy * travel.dy)
        return size.width * (1 + growth)
    }
}

enum ImageCorner: CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight

    /// Away from the image, in flipped coordinates.
    var direction: CGVector {
        switch self {
        case .topLeft: CGVector(dx: -1, dy: -1)
        case .topRight: CGVector(dx: 1, dy: -1)
        case .bottomLeft: CGVector(dx: -1, dy: 1)
        case .bottomRight: CGVector(dx: 1, dy: 1)
        }
    }

    var cursor: NSCursor {
        switch self {
        case .topLeft: .frameResize(position: .topLeft, directions: .all)
        case .topRight: .frameResize(position: .topRight, directions: .all)
        case .bottomLeft: .frameResize(position: .bottomLeft, directions: .all)
        case .bottomRight: .frameResize(position: .bottomRight, directions: .all)
        }
    }

    func point(in rect: CGRect) -> CGPoint {
        CGPoint(
            x: direction.dx < 0 ? rect.minX : rect.maxX,
            y: direction.dy < 0 ? rect.minY : rect.maxY)
    }
}

/// How the outline and handles draw; ``RichTextEditor`` fills it from the theme.
struct ImageHandleStyle: Equatable {
    var color = NSColor.controlAccentColor
    var borderColor = NSColor.alternateSelectedControlTextColor
    var handleSize = NCMetrics.macOS.spacing.standard
    var lineWidth = NCMetrics.macOS.spacing.hairline
}

/// The outline and corner handles over the selected image. It only draws: clicks fall
/// through to the text view, which owns the drag.
final class ImageHandlesView: NSView {
    var style = ImageHandleStyle() {
        didSet { if style != oldValue { needsDisplay = true } }
    }

    /// In the superview's coordinates.
    var imageRect = CGRect.zero {
        didSet {
            guard imageRect != oldValue else { return }
            frame = imageRect.insetBy(dx: -style.handleSize, dy: -style.handleSize)
            needsDisplay = true
        }
    }

    init(pointerOwner: NSView) {
        super.init(frame: .zero)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                owner: pointerOwner, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The handle under a point in the superview's coordinates. The nearest one, because
    /// on a small image their targets overlap; a target is twice the handle's size.
    func corner(at point: CGPoint) -> ImageCorner? {
        func distance(_ corner: ImageCorner) -> CGFloat {
            let handle = corner.point(in: imageRect)
            return max(abs(handle.x - point.x), abs(handle.y - point.y))
        }
        return ImageCorner.allCases
            .min { distance($0) < distance($1) }
            .flatMap { distance($0) <= style.handleSize ? $0 : nil }
    }

    override func draw(_ dirtyRect: NSRect) {
        let image = convert(imageRect, from: superview)
        style.color.setStroke()
        let outline = NSBezierPath(rect: image)
        outline.lineWidth = style.lineWidth
        outline.stroke()
        for corner in ImageCorner.allCases {
            let center = corner.point(in: image)
            let handle = NSBezierPath(
                rect: CGRect(origin: center, size: .zero)
                    .insetBy(dx: -style.handleSize / 2, dy: -style.handleSize / 2))
            handle.lineWidth = style.lineWidth
            style.color.setFill()
            style.borderColor.setStroke()
            handle.fill()
            handle.stroke()
        }
    }
}
