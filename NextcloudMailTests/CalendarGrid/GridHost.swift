// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import SwiftUI

@testable import NextcloudMail

/// A grid in a real window that is never on screen, driven by events sent to that window only.
///
/// Off every display and ordered to the back, so a run does not take the focus or the pointer of
/// whoever is using the Mac.
@MainActor
final class GridHost {
    @Observable
    final class Model {
        var mode: CalendarGridMode
        var date: Date
        var items: [CalendarGridItem]
        var configuration: CalendarGridConfiguration
        var selection: CalendarGridSelection?
        @ObservationIgnored var intents: [CalendarGridIntent] = []

        init(mode: CalendarGridMode, date: Date, items: [CalendarGridItem], configuration: CalendarGridConfiguration) {
            self.mode = mode
            self.date = date
            self.items = items
            self.configuration = configuration
        }
    }

    /// Reads the model below the environment, as the app does.
    private struct Caller: View {
        @Bindable var model: Model
        let now: Date

        var body: some View {
            CalendarGridView(
                mode: model.mode, date: model.date, items: model.items, configuration: model.configuration, now: now,
                selection: $model.selection, onIntent: { model.intents.append($0) }
            )
        }
    }

    private struct Root: View {
        let model: Model
        let now: Date
        let locale: Locale
        let isRightToLeft: Bool
        let isIncreasedContrast: Bool

        var body: some View {
            Caller(model: model, now: now)
                .ncTheme(.nextcloud)
                .environment(\.locale, locale)
                .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)
                // SwiftUI takes this from System Settings and not from the window's appearance.
                .environment(\._colorSchemeContrast, isIncreasedContrast ? .increased : .standard)
        }
    }

    let model: Model
    let window: NSWindow
    let view: NSView

    init(
        mode: CalendarGridMode, date: Date, items: [CalendarGridItem], configuration: CalendarGridConfiguration,
        now: Date, size: CGSize, locale: Locale = Locale(identifier: "en_GB"), isRightToLeft: Bool = false,
        appearance: NSAppearance.Name = .aqua, isIncreasedContrast: Bool = false
    ) {
        model = Model(mode: mode, date: date, items: items, configuration: configuration)
        view = NSHostingView(
            rootView: Root(
                model: model, now: now, locale: locale, isRightToLeft: isRightToLeft,
                isIncreasedContrast: isIncreasedContrast))
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        settle()
    }

    func close() { window.close() }

    /// Lets SwiftUI finish what the last event started.
    func settle(_ seconds: TimeInterval = 0.05) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
        view.layoutSubtreeIfNeeded()
    }

    /// `point` from the top left, like the grid's own coordinates in a left-to-right layout.
    func mouse(_ type: NSEvent.EventType, _ point: CGPoint) {
        guard
            let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: point.x, y: view.bounds.height - point.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        else { return }
        window.sendEvent(event)
        settle(0.02)
    }

    func click(_ point: CGPoint) {
        mouse(.leftMouseDown, point)
        mouse(.leftMouseUp, point)
    }

    func press(_ from: CGPoint, dragTo to: CGPoint) {
        mouse(.leftMouseDown, from)
        for step in 1...4 {
            let part = CGFloat(step) / 4
            mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part))
        }
    }

    func drag(_ from: CGPoint, to: CGPoint) {
        press(from, dragTo: to)
        mouse(.leftMouseUp, to)
    }

    func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard
                let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { return }
            window.sendEvent(event)
        }
        settle(0.02)
    }

    func image() -> Data? {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}

extension GridHost {
    enum Key {
        static let escape: (UInt16, String) = (53, "\u{1B}")
        static let enter: (UInt16, String) = (36, "\r")
        static let tab: (UInt16, String) = (48, "\t")
        static let left: (UInt16, String) = (123, "\u{F702}")
        static let right: (UInt16, String) = (124, "\u{F703}")
        static let down: (UInt16, String) = (125, "\u{F701}")
        static let up: (UInt16, String) = (126, "\u{F700}")
    }

    func key(_ key: (UInt16, String), _ modifiers: NSEvent.ModifierFlags = []) { self.key(key.0, key.1, modifiers) }
}
