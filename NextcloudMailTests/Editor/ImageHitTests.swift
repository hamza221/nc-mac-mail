// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Testing

@testable import NextcloudMail

/// The image's frame is what clicks and handles go by, in both text systems.
@Suite("Image frames")
@MainActor
struct ImageHitTests {
    nonisolated private static let png =
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAoAAAAKCAYAAACNMs+9AAAAFUlEQVR42mP8z8BQz0AEYBxVSF+FABJADveWkH6oAAAAAElFTkSuQmCC"

    @Test(
        "an image reports where it is drawn",
        arguments: [
            (EditorDialect.canonical, "<p><img src=\"\(png)\" width=\"40\"></p>"),
            (EditorDialect.web, "<p><img src=\"\(png)\" width=\"40\"></p>"),
            (EditorDialect.web, "<table><tr><td><img src=\"\(png)\" width=\"40\"></td><td>x</td></tr></table>"),
        ])
    func frame(dialect: EditorDialect, html: String) throws {
        let document = EditorDocument(dialect: dialect)
        let view = ComposerTextView.make(document: document)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let scrollView = NSScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        scrollView.documentView = view
        window.contentView = scrollView
        document.setHTML(html)
        view.layoutSubtreeIfNeeded()
        let frame = try #require(view.imageFrame(at: 0))
        #expect(abs(frame.width - 40) < 1 && abs(frame.height - 40) < 1, "\(frame)")
        #expect(frame.minX >= 8 && frame.minY >= 6 && frame.minY < 30, "\(frame)")
        #expect(view.imageRange(at: CGPoint(x: frame.midX, y: frame.midY)) == NSRange(location: 0, length: 1))
        #expect(view.imageRange(at: CGPoint(x: frame.maxX + 20, y: frame.midY)) == nil)
    }
}
