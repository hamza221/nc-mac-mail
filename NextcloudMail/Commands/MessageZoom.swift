// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import Observation
import SwiftUI

/// View ▸ Zoom In, Zoom Out and Actual Size.
enum ZoomCommand: String, CaseIterable, Identifiable, Sendable {
    case zoomIn
    case zoomOut
    case actualSize

    var id: String { rawValue }

    var title: String {
        switch self {
        case .zoomIn: String(localized: "Zoom In")
        case .zoomOut: String(localized: "Zoom Out")
        case .actualSize: String(localized: "Actual Size")
        }
    }

    var defaultShortcut: NCKeyboardShortcut {
        switch self {
        case .zoomIn: NCKeyboardShortcut("+")
        case .zoomOut: NCKeyboardShortcut("-")
        case .actualSize: NCKeyboardShortcut("0")
        }
    }
}

/// How large message bodies are drawn, in both renderers and in every window that reads mail.
///
/// One value for the app and across launches: someone who needs larger text needs it in the
/// next message as well. Pinching an HTML body stays a temporary look at that one body.
@Observable
final class MessageZoom {
    static let shared: MessageZoom = {
        let zoom = MessageZoom(defaults: NextcloudMailApp.isHostingTests ? nil : .standard)
        zoom.watchForEqualsKey()
        return zoom
    }()

    static let defaultsKey = "message.zoom"
    static let steps = [0.5, 0.75, 0.85, 1, 1.15, 1.25, 1.5, 1.75, 2, 2.5, 3]

    private(set) var scale: Double
    /// Counts Actual Size, which also has to end a pinch, and a pinch leaves ``scale`` alone.
    private(set) var resetCount = 0

    /// The window each message body on screen is in. Not a `focusedSceneValue`, for the reason
    /// ``KeyWindow`` gives.
    private var readers: [ObjectIdentifier: ObjectIdentifier] = [:]
    private let keyWindow: KeyWindow
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults?, keyWindow: KeyWindow = .shared) {
        self.defaults = defaults
        self.keyWindow = keyWindow
        let stored = defaults?.double(forKey: Self.defaultsKey) ?? 1
        scale = Self.steps.contains(stored) ? stored : 1
    }

    /// A message body moved into `window`, or out of the one it was in.
    func reader(_ view: NSView, isIn window: NSWindow?) {
        let window = window.map(ObjectIdentifier.init)
        guard readers[ObjectIdentifier(view)] != window else { return }
        readers[ObjectIdentifier(view)] = window
    }

    func isEnabled(_ command: ZoomCommand) -> Bool {
        guard let key = keyWindow.key, readers.values.contains(key) else { return false }
        return switch command {
        case .zoomIn, .zoomOut: target(of: command) != scale
        // A pinched body can be reset while the scale is already 1.
        case .actualSize: true
        }
    }

    func perform(_ command: ZoomCommand) {
        guard isEnabled(command) else { return }
        scale = target(of: command)
        if command == .actualSize { resetCount += 1 }
        defaults?.set(scale, forKey: Self.defaultsKey)
    }

    private func target(of command: ZoomCommand) -> Double {
        switch command {
        case .zoomIn: Self.steps.first { $0 > scale } ?? scale
        case .zoomOut: Self.steps.last { $0 < scale } ?? scale
        case .actualSize: 1
        }
    }

    // MARK: - ⌘=

    /// Whether `shortcut` is the unshifted half of ⌘+.
    ///
    /// On most keyboards `+` is ⇧`=`, and people press ⌘ and that key without Shift. It stops
    /// meaning Zoom In when the user moved Zoom In elsewhere or gave ⌘= to something else.
    static func isEqualsKey(_ shortcut: NCKeyboardShortcut?, in store: ShortcutStore) -> Bool {
        shortcut == NCKeyboardShortcut("=")
            && store.shortcut(for: .zoom(.zoomIn)) == ZoomCommand.zoomIn.defaultShortcut
            && !ShortcutCommand.all.contains { store.shortcut(for: $0) == shortcut }
    }

    /// An event monitor, because a menu item holds one key and SwiftUI cannot hide a second
    /// item from the menu. Lives as long as the app.
    private func watchForEqualsKey() {
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.modifierFlags.contains(.command), isEnabled(.actualSize),
                Self.isEqualsKey(NCKeyboardShortcut(event: event), in: .shared)
            else { return event }
            perform(.zoomIn)
            return nil
        }
    }
}

struct ZoomMenuItems: View {
    private let zoom = MessageZoom.shared

    var body: some View {
        ForEach(ZoomCommand.allCases) { command in
            Button(command.title) { zoom.perform(command) }
                .commandShortcut(.zoom(command))
                .disabled(!zoom.isEnabled(command))
        }
    }
}

/// Put behind a SwiftUI message body, to tell ``MessageZoom`` which window it is in.
struct MessageZoomReader: NSViewRepresentable {
    let zoom: MessageZoom

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.zoom = zoom
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {}

    static func dismantleNSView(_ view: ReaderView, coordinator: ()) {
        view.zoom?.reader(view, isIn: nil)
    }

    final class ReaderView: NSView {
        var zoom: MessageZoom?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            zoom?.reader(self, isIn: window)
        }
    }
}
