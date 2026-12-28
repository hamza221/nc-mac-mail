// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import SwiftUI

/// ``ComposerTextView`` in a scroll view, bound to an ``EditorDocument``.
///
/// The representable is deliberately thin: the document owns the storage and the
/// formatting operations, the text view owns typing and pasting, and SwiftUI only ever
/// re-reads `document.mode`. Nothing here can trigger a network request — the view draws
/// the storage and the storage is filled by ``HTMLImporter`` or by typing.
struct RichTextEditor: NSViewRepresentable {
    let document: EditorDocument
    /// What VoiceOver calls the text area.
    let label: String
    var onFileDrop: ((EditorDroppedFile) -> Void)?

    @Environment(\.ncTheme) private var theme

    func makeCoordinator() -> Coordinator {
        Coordinator(document: document)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ComposerTextView.make(document: document)
        textView.onFileDrop = onFileDrop
        textView.delegate = context.coordinator

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = true
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? ComposerTextView else { return }
        textView.onFileDrop = onFileDrop
        textView.setAccessibilityLabel(label)
        let scheme = context.environment.colorScheme
        let contrast = context.environment.colorSchemeContrast
        textView.imageHandleStyle = ImageHandleStyle(
            color: NSColor(theme.colors.primary.color(for: scheme, contrast: contrast)),
            borderColor: NSColor(theme.colors.onPrimary.color(for: scheme, contrast: contrast)),
            handleSize: theme.metrics.spacing.standard,
            lineWidth: theme.metrics.spacing.hairline)
        let isRich = document.mode == .rich
        if textView.isRichText != isRich {
            textView.isRichText = isRich
            textView.typingAttributes = document.baseAttributes()
        }
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach(scrollView.documentView)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private weak var document: EditorDocument?

        init(document: EditorDocument) {
            self.document = document
            super.init()
            // Undo from the Edit menu never passes through the document. While a step is being
            // undone the manager still answers for the state before it, so typing alone is not
            // enough to follow it.
            for name: Notification.Name in [
                .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange, .NSUndoManagerDidCloseUndoGroup,
            ] {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(undoHistoryDidChange(_:)), name: name, object: document.undoManager)
            }
        }

        @objc private func undoHistoryDidChange(_ notification: Notification) {
            document?.refreshUndoState()
        }

        /// A replacement view for the same document may already have attached itself.
        func detach(_ view: NSView?) {
            if document?.textView === view { document?.textView = nil }
            // Asking a TextKit 2 view for its layout manager would downgrade it.
            if document?.dialect == .web,
                let layoutManager = (view as? NSTextView)?.layoutManager
            {
                document?.storage.removeLayoutManager(layoutManager)
            }
            document = nil
        }

        func textDidChange(_ notification: Notification) {
            document?.contentDidChange()
            document?.refreshSelectionState()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            document?.refreshSelectionState()
        }
    }
}
