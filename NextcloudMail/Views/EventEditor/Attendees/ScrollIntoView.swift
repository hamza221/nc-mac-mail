// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI

/// Scrolls what it is the background of into sight when it appears.
///
/// AppKit, because the people are typed into a popover, a form and a sidebar, and a `ScrollViewReader` would
/// have to be put around each.
struct ScrollIntoView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Anchor() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Anchor: NSView {
        private var isDone = false

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            guard !isDone, size.height > 0 else { return }
            isDone = true
            // The editor grows with what is in it and only then takes back what is too much, a few layouts
            // later. Before that there is nothing to scroll.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, window != nil else { return }
                scrollToVisible(bounds)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
