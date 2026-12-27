// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import SwiftUI

/// A popover pointing at this view, which is placed over an event.
///
/// Not SwiftUI's `popover`: over the split view it put the popover the width of the sidebar away
/// from the event, and on the mirrored side in a right-to-left window (measured on macOS 26). Here
/// AppKit is given the view itself.
struct EventPopover<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    let edge: HorizontalEdge
    /// Stays while the user clicks elsewhere in the app, as an editor does.
    var isSticky = false
    /// Asked before Escape or a click elsewhere closes it.
    var mayClose: () -> Bool = { true }
    @ViewBuilder let content: () -> Content

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> EventPopoverAnchor { EventPopoverAnchor() }

    func updateNSView(_ view: EventPopoverAnchor, context: Context) {
        let coordinator = context.coordinator
        coordinator.dismissed = { isPresented = false }
        coordinator.mayClose = mayClose
        coordinator.behavior = isSticky ? .semitransient : .transient
        guard isPresented else {
            coordinator.close()
            return
        }
        let environment = context.environment
        let root = AnyView(
            content()
                .ncTheme(environment.ncTheme)
                .environment(\.locale, environment.locale)
                .environment(\.layoutDirection, environment.layoutDirection))
        let isLeft = (edge == .leading) != (environment.layoutDirection == .rightToLeft)
        // After this update, when the view has its place.
        DispatchQueue.main.async { coordinator.show(root, at: view, edge: isLeft ? .minX : .maxX) }
    }

    static func dismantleNSView(_ view: EventPopoverAnchor, coordinator: Coordinator) {
        coordinator.close()
    }

    @MainActor
    final class Coordinator: NSObject, NSPopoverDelegate {
        var dismissed: () -> Void = {}
        var mayClose: () -> Bool = { true }
        var behavior = NSPopover.Behavior.transient { didSet { popover?.behavior = behavior } }
        private var popover: NSPopover?

        func show(_ root: AnyView, at view: NSView, edge: NSRectEdge) {
            guard view.window != nil else { return }
            if let popover {
                (popover.contentViewController as? NSHostingController<AnyView>)?.rootView = root
                popover.positioningRect = view.bounds
                return
            }
            let controller = NSHostingController(rootView: root)
            controller.sizingOptions = .preferredContentSize
            let popover = NSPopover()
            popover.behavior = behavior
            popover.delegate = self
            popover.contentViewController = controller
            self.popover = popover
            popover.show(relativeTo: view.bounds, of: view, preferredEdge: edge)
        }

        /// The state already says closed.
        func close() {
            guard let popover else { return }
            self.popover = nil
            popover.delegate = nil
            popover.close()
        }

        func popoverShouldClose(_ popover: NSPopover) -> Bool { mayClose() }

        /// The user clicked elsewhere or pressed Escape. Not when it is gone: it fades first, and the
        /// same click may have opened another event by then.
        func popoverWillClose(_ notification: Notification) {
            popover = nil
            dismissed()
        }
    }
}

/// Where the popover points. A class of its own so that a test can find it.
final class EventPopoverAnchor: NSView {
    /// The grid below takes the clicks.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
