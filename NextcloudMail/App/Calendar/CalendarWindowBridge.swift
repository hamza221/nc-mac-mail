// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI

/// The two things a window with a calendar needs from AppKit: telling the menu bar when it is the
/// key window, and, in the main window, putting mail's controls away while the calendar covers it.
///
/// Mail stays in the window underneath
/// ([ADR-0200](../../../docs/decisions/0200-the-full-calendar-covers-mail.md)), and so would its
/// toolbar items, its search field and the keyboard focus. SwiftUI has no way to withdraw a
/// toolbar item from outside the view that made it.
struct CalendarWindowBridge: NSViewRepresentable {
    /// Toolbar items whose identifier starts with this belong to the calendar.
    static let toolbarPrefix = "calendar."
    static let agendaItem = "agenda.toggle"

    let commands: CalendarCommandCenter
    let isMain: Bool
    /// What the window shows, when that is a calendar.
    let calendar: CalendarViewState?
    /// The main window's title while the calendar shows. The columns of mail go on setting theirs,
    /// and SwiftUI prefers a title from inside a column to one from outside.
    var title: String?

    func makeNSView(context: Context) -> BridgeView { BridgeView() }

    func updateNSView(_ view: BridgeView, context: Context) {
        view.update(self)
    }

    static func dismantleNSView(_ view: BridgeView, coordinator: ()) {
        view.windowClosed()
    }

    final class BridgeView: NSView {
        private let id = UUID()
        private var state: CalendarWindowBridge?
        private var isCovering = false
        private static let separator = "com.apple.SwiftUI.splitViewSeparator"
        private var putAway = NSHashTable<NSToolbarItem>.weakObjects()
        private weak var focusInMail: NSResponder?
        /// What mail wants the title to be, for the way back.
        private var titleOfMail: String?
        private var shownTitle: String?
        private var titleObservation: NSKeyValueObservation?
        private var focusObservation: NSKeyValueObservation?
        /// Views of mail that Tab stepped over since it last found one of the calendar's.
        private var skipped = 0
        private static let mostSkipped = 20

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                center.addObserver(self, selector: #selector(keyChanged), name: name, object: window)
            }
            center.addObserver(
                self, selector: #selector(toolbarChanged), name: NSToolbar.willAddItemNotification, object: nil)
            titleObservation = window.observe(\.title) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.titleChanged() }
            }
            focusObservation = window.observe(\.firstResponder) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.focusChanged() }
            }
            report()
            cover()
        }

        func update(_ new: CalendarWindowBridge) {
            state = new
            report()
            cover()
        }

        func windowClosed() {
            state.map { $0.commands.windowChanged(id, isKey: false, isMain: $0.isMain, calendar: nil) }
        }

        @objc private func keyChanged() { report() }

        /// SwiftUI replaces items while the calendar shows, for instance when a refresh ends.
        @objc private func toolbarChanged(_ note: Notification) {
            guard let toolbar = window?.toolbar, note.object as? NSToolbar === toolbar else { return }
            DispatchQueue.main.async { [weak self] in self?.filterToolbar() }
        }

        private func report() {
            guard let window, let state else { return }
            state.commands.windowChanged(id, isKey: window.isKeyWindow, isMain: state.isMain, calendar: state.calendar)
        }

        private func cover() {
            guard let window, let state, state.isMain else { return }
            let covers = state.calendar != nil
            if covers != isCovering {
                isCovering = covers
                if covers {
                    // Or the arrow keys would go on moving the selection in the list below.
                    focusInMail = window.firstResponder
                    window.makeFirstResponder(nil)
                    // Now that nothing takes it away again, the grid may have it.
                    DispatchQueue.main.async { state.calendar?.focusGrid() }
                } else if let view = focusInMail as? NSView, view.window === window {
                    window.makeFirstResponder(view)
                }
            }
            if covers {
                titleChanged()
            } else if let title = titleOfMail {
                titleOfMail = nil
                shownTitle = nil
                window.title = title
            }
            // Now for the items that are there, and again for those this update is about to add.
            filterToolbar()
            DispatchQueue.main.async { [weak self] in self?.filterToolbar() }
        }

        /// Tab also goes through the lists behind the calendar: neither `disabled` nor an opacity of
        /// zero takes a table out of AppKit's key view loop (measured on macOS 26).
        private func focusChanged() {
            guard isCovering, let view = window?.firstResponder as? NSView, isOutOfSight(view) else {
                skipped = 0
                return
            }
            skipped += 1
            // After the key that brought the focus here is done.
            DispatchQueue.main.async { [weak self] in
                guard let self, isCovering, let window, window.firstResponder === view else { return }
                if skipped > Self.mostSkipped {
                    window.makeFirstResponder(nil)
                } else if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    window.selectKeyView(preceding: view)
                } else {
                    window.selectKeyView(following: view)
                }
            }
        }

        private func isOutOfSight(_ view: NSView) -> Bool {
            sequence(first: view, next: \.superview).contains { $0.alphaValue == 0 }
        }

        private func titleChanged() {
            guard isCovering, let window, let title = state?.title, window.title != title else { return }
            // Ours is only ever set here, so whatever else is there came from mail. A new page of
            // the calendar finds the last page's.
            if window.title != shownTitle { titleOfMail = window.title }
            shownTitle = title
            window.title = title
        }

        private func filterToolbar() {
            guard let toolbar = window?.toolbar else { return }
            // In a narrow window the last items move into the overflow menu. The way to the panel
            // is not one of them.
            toolbar.items.first { $0.itemIdentifier.rawValue == CalendarWindowBridge.agendaItem }?
                .visibilityPriority = .high
            if isCovering {
                for item in toolbar.items where !item.isHidden && belongsToMail(item) {
                    item.isHidden = true
                    putAway.add(item)
                }
            } else {
                for item in putAway.allObjects { item.isHidden = false }
                putAway.removeAllObjects()
            }
        }

        private func belongsToMail(_ item: NSToolbarItem) -> Bool {
            if item is NSSearchToolbarItem { return true }
            let name = item.itemIdentifier.rawValue
            // The line between list and message, which the grid has no use for. The first one is the
            // sidebar's.
            if name.hasPrefix(Self.separator) { return !name.hasSuffix("-0") }
            // Spaces and the sidebar button are the window's.
            return !name.hasPrefix(CalendarWindowBridge.toolbarPrefix) && !name.hasPrefix("NSToolbar")
                && !name.hasPrefix("com.apple.")
        }
    }
}
