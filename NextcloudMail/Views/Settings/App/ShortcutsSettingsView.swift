// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import SwiftUI

/// The Shortcuts tab: every command that can have a key, and the key it has
/// ([ADR-0159](../../../../docs/decisions/0159-shortcuts-are-configurable-and-unique.md)).
struct ShortcutsSettingsView: View {
    private let store = ShortcutStore.shared
    @State private var recorder = ShortcutRecorder()
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        Form {
            ForEach(ShortcutCommand.sections) { section in
                Section(section.title) {
                    ForEach(section.commands) { command in
                        ShortcutRow(command: command, store: store, recorder: recorder)
                    }
                }
            }
            Section {
                Button(String(localized: "Restore Defaults")) {
                    recorder.stop()
                    store.resetAll()
                }
                .disabled(!store.hasCustomizations)
            } footer: {
                Text("Click a shortcut, then press the new keys. Press Escape to cancel.")
            }
            Section(String(localized: "Fixed shortcuts")) {
                ForEach(KeyboardShortcutRow.platform) { row in
                    LabeledContent(row.action) { Text(verbatim: row.keys) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: row.accessibilityLabel))
                        .accessibilityAddTraits(.isStaticText)
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { recorder.stop() }
        .onChange(of: appearsActive) { _, active in
            if !active { recorder.stop() }
        }
    }
}

private struct ShortcutRow: View {
    let command: ShortcutCommand
    let store: ShortcutStore
    let recorder: ShortcutRecorder
    @Environment(\.ncTheme) private var theme

    var body: some View {
        let shortcut = store.shortcut(for: command)
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            HStack(spacing: theme.metrics.spacing.tight) {
                Text(command.title)
                Spacer()
                if store.isCustomized(command) {
                    SettingsIconButton(
                        symbol: .undo, label: String(localized: "Restore the default shortcut for “\(command.title)”")
                    ) {
                        recorder.finish(command, with: store.reset(command))
                    }
                }
                if shortcut != nil {
                    SettingsIconButton(
                        symbol: .remove, label: String(localized: "Remove the shortcut for “\(command.title)”")
                    ) {
                        store.clear(command)
                        recorder.finish(command, with: nil)
                    }
                }
                recordButton(shortcut)
            }
            if let rejection = recorder.rejection(for: command) {
                Text(rejection.message)
                    .font(.caption)
                    .foregroundStyle(theme.colors.error.element)
            }
        }
    }

    private func recordButton(_ shortcut: NCKeyboardShortcut?) -> some View {
        let isRecording = recorder.command == command
        return Button {
            if isRecording {
                recorder.stop()
            } else {
                recorder.start(command, in: NSApp.keyWindow) { store.set($0, for: command) }
            }
        } label: {
            Group {
                if isRecording {
                    Text("Press keys…")
                } else if let shortcut {
                    Text(verbatim: NCKeyboardShortcutGlyphs.string(for: shortcut))
                } else {
                    Text("None").foregroundStyle(.secondary)
                }
            }
            .frame(width: Self.keyWidth)
        }
        .accessibilityLabel(Text(command.title))
        .accessibilityValue(
            isRecording
                ? Text("Press keys…")
                : shortcut.map { Text(verbatim: $0.spoken) }
                    ?? Text("None"))
    }

    private static let keyWidth = 96.0
}

/// Reads the next key press for one command.
///
/// An event monitor rather than `.onKeyPress`, because the menu bar sees ⌘ keys before any
/// view does: pressing ⌘P to record it would print instead.
@Observable
final class ShortcutRecorder {
    private(set) var command: ShortcutCommand?
    private var refused: (command: ShortcutCommand, rejection: ShortcutRejection)?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var assign: ((NCKeyboardShortcut) -> ShortcutRejection?)?

    func rejection(for command: ShortcutCommand) -> ShortcutRejection? {
        refused?.command == command ? refused?.rejection : nil
    }

    /// Records until `assign` accepts a press, so a refused key can be followed by another.
    func start(
        _ command: ShortcutCommand, in window: NSWindow?, assign: @escaping (NCKeyboardShortcut) -> ShortcutRejection?
    ) {
        stop()
        self.command = command
        self.window = window
        self.assign = assign
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return handle(event)
        }
    }

    /// Nil when the press was taken for the recording.
    ///
    /// The monitor sees every window's keys. A press in another window ends the recording and
    /// goes on to that window, so text typed in a composer cannot become a shortcut.
    func handle(_ event: NSEvent) -> NSEvent? {
        guard let command, let assign, let window, event.window === window else {
            stop()
            return event
        }
        guard let shortcut = NCKeyboardShortcut(event: event) else { return nil }
        if shortcut == NCKeyboardShortcut(.escape, modifiers: []) {
            stop()
        } else if let rejection = assign(shortcut) {
            refused = (command, rejection)
        } else {
            stop()
        }
        return nil
    }

    /// Ends recording and shows what a button of the same row answered.
    func finish(_ command: ShortcutCommand, with rejection: ShortcutRejection?) {
        stop()
        refused = rejection.map { (command, $0) }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        command = nil
        assign = nil
        refused = nil
    }
}
