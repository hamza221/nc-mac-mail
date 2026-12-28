// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Observation

/// Which window the keyboard belongs to, for the Message menu.
///
/// Not a `focusedSceneValue` on the main window: next to the composer's own, it left the
/// composer's Save Draft live after a click back to the message list (ADR-0159).
@Observable
final class KeyWindow {
    static let shared = KeyWindow()

    private(set) var key: ObjectIdentifier?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    /// - Parameter center: a test passes its own.
    init(center: NotificationCenter = .default) {
        key = NSApplication.shared.keyWindow.map(ObjectIdentifier.init)
        observers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) {
                [weak self] note in
                let window = (note.object as AnyObject?).map(ObjectIdentifier.init)
                MainActor.assumeIsolated { self?.key = window }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: nil) {
                [weak self] note in
                let window = (note.object as AnyObject?).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    if self?.key == window { self?.key = nil }
                }
            },
        ]
    }

    func isKey(_ window: NSWindow?) -> Bool {
        window.map { ObjectIdentifier($0) == key } ?? false
    }
}
