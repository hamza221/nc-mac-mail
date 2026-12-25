// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import Testing

@testable import NextcloudMail

@Suite("Message zoom")
@MainActor
struct MessageZoomTests {
    private let defaults: UserDefaults
    private let center = NotificationCenter()
    private let keyWindow: KeyWindow
    private let reader = NSView()

    init() throws {
        defaults = try #require(UserDefaults(suiteName: "zoom-\(UUID().uuidString)"))
        keyWindow = KeyWindow(center: center)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    private func makeKey(_ window: NSWindow) {
        center.post(name: NSWindow.didBecomeKeyNotification, object: window)
    }

    @Test("each press is one step, it stops at both ends, and Actual Size goes back to 1")
    func steps() throws {
        let zoom = MessageZoom(defaults: defaults, keyWindow: keyWindow)
        let window = makeWindow()
        zoom.reader(reader, isIn: window)
        makeKey(window)

        zoom.perform(.zoomIn)
        #expect(zoom.scale == 1.15)
        zoom.perform(.zoomOut)
        #expect(zoom.scale == 1)

        for _ in MessageZoom.steps { zoom.perform(.zoomIn) }
        #expect(zoom.scale == 3)
        #expect(zoom.isEnabled(.zoomIn) == false)
        #expect(zoom.isEnabled(.zoomOut))

        for _ in MessageZoom.steps { zoom.perform(.zoomOut) }
        #expect(zoom.scale == 0.5)
        #expect(zoom.isEnabled(.zoomOut) == false)

        zoom.perform(.actualSize)
        #expect(zoom.scale == 1)
    }

    @Test("Actual Size ends a pinch even when the scale is 1 already")
    func resetAtActualSize() {
        let zoom = MessageZoom(defaults: nil, keyWindow: keyWindow)
        let window = makeWindow()
        zoom.reader(reader, isIn: window)
        makeKey(window)
        let before = zoom.resetCount
        zoom.perform(.actualSize)
        #expect(zoom.resetCount != before)
    }

    @Test("the scale survives a relaunch, and a value that is no step is ignored")
    func persistence() {
        let zoom = MessageZoom(defaults: defaults, keyWindow: keyWindow)
        let window = makeWindow()
        zoom.reader(reader, isIn: window)
        makeKey(window)
        zoom.perform(.zoomIn)
        #expect(MessageZoom(defaults: defaults, keyWindow: keyWindow).scale == 1.15)

        defaults.set(40.0, forKey: MessageZoom.defaultsKey)
        #expect(MessageZoom(defaults: defaults, keyWindow: keyWindow).scale == 1)
    }

    @Test("zoom works in any key window that shows a message, and in no other")
    func followsTheKeyWindow() {
        let zoom = MessageZoom(defaults: nil, keyWindow: keyWindow)
        let main = makeWindow()
        let detached = makeWindow()
        let composer = makeWindow()
        let other = NSView()
        zoom.reader(reader, isIn: main)
        zoom.reader(other, isIn: detached)

        makeKey(main)
        #expect(zoom.isEnabled(.zoomIn))
        makeKey(detached)
        #expect(zoom.isEnabled(.zoomIn))
        makeKey(composer)
        #expect(zoom.isEnabled(.zoomIn) == false)
        zoom.perform(.zoomIn)
        #expect(zoom.scale == 1)

        makeKey(detached)
        zoom.reader(other, isIn: nil)
        #expect(zoom.isEnabled(.zoomIn) == false)
    }

    @Test("⌘= zooms in until the user gives it, or Zoom In, another meaning")
    func equalsKey() {
        let equals = NCKeyboardShortcut("=")
        let store = ShortcutStore(defaults: defaults)
        #expect(MessageZoom.isEqualsKey(equals, in: store))
        #expect(MessageZoom.isEqualsKey(NCKeyboardShortcut("=", modifiers: []), in: store) == false)

        #expect(store.set(equals, for: .triage(.archive)) == nil)
        #expect(MessageZoom.isEqualsKey(equals, in: store) == false)
        store.resetAll()

        store.clear(.zoom(.zoomIn))
        #expect(MessageZoom.isEqualsKey(equals, in: store) == false)
    }
}
