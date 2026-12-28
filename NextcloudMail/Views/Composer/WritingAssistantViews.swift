// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

/// The toolbar's AI menu: only what the server offers, and nothing at all when that is nothing.
struct WritingToolsMenu: View {
    let assistant: WritingAssistant

    var body: some View {
        Menu {
            // A menu cannot show a tooltip on a disabled item, so the reason is an item (ADR-0050).
            if let reason = assistant.unavailableReason { Text(reason) }
            ForEach(assistant.actions.filter { $0 != .compose }, id: \.self) { action in
                if action == .changeTone {
                    Menu(action.title) {
                        ForEach(assistant.toolset.tones, id: \.self) { tone in
                            Button(tone.name) { Task { await assistant.start(action, tone: tone) } }
                        }
                    }
                    .disabled(!assistant.canStart(action))
                } else {
                    Button(action.title) { Task { await assistant.start(action) } }
                        .disabled(!assistant.canStart(action))
                }
            }
            if assistant.actions.contains(.compose) {
                Divider()
                Button("Compose from a prompt …") { assistant.startPrompt() }
                    .disabled(!assistant.canStart(.compose))
            }
        } label: {
            MailSymbol.aiContent.view(label: .text("Writing tools"))
        }
        .menuIndicator(.hidden)
        .help("Writing tools")
        .accessibilityLabel(Text("Writing tools"))
    }
}

/// The open writing tool, above the editor: the prompt, then the wait, then the result with
/// what to do with it. Not a sheet, so that the message can be read and edited meanwhile.
struct WritingAssistantPanel: View {
    @Bindable var assistant: WritingAssistant

    @Environment(AppSession.self) private var session
    @Environment(\.ncTheme) private var theme
    @FocusState private var promptIsFocused: Bool

    private static let resultHeight = 180.0

    var body: some View {
        if let stage = assistant.stage {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                HStack(spacing: theme.metrics.spacing.tight) {
                    MailSymbol.aiContent.view(size: .small, label: .decorative)
                    Text(assistant.action?.title ?? "").font(.headline)
                }
                content(stage)
            }
            .padding(theme.metrics.spacing.standard)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.colors.primarySurface)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Writing tools"))
            Divider()
        }
    }

    @ViewBuilder
    private func content(_ stage: WritingAssistant.Stage) -> some View {
        switch stage {
        case .prompt:
            TextField("Describe the message to write", text: $assistant.prompt, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
                .focused($promptIsFocused)
                .onSubmit { Task { await assistant.submitPrompt() } }
                .onAppear { promptIsFocused = true }
            buttons {
                Button("Write") { Task { await assistant.submitPrompt() } }
                    .buttonStyle(.primary)
                    .disabled(assistant.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        case .working:
            HStack(spacing: theme.metrics.spacing.standard) {
                ProgressView().controlSize(.small)
                Text(
                    session.status.isOffline
                        ? "Waiting for a connection. The request continues on the server." : "Waiting for the server …")
            }
            buttons {}
        case .ready(let text):
            ScrollView {
                Text(verbatim: text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: Self.resultHeight)
            .fixedSize(horizontal: false, vertical: true)
            Text(note).font(.caption).foregroundStyle(.secondary)
            buttons {
                Button("Retry") { Task { await assistant.retry() } }
                    .buttonStyle(.secondary)
                    .disabled(assistant.unavailableReason != nil)
                if !assistant.isAdvice {
                    Button(assistant.action == .compose ? "Insert" : "Replace") { Task { await assistant.apply() } }
                        .buttonStyle(.primary)
                        .disabled(!assistant.canApply)
                }
            }
        case .failed(let message):
            Text(message).foregroundStyle(theme.colors.error.element)
            buttons {
                Button("Retry") { Task { await assistant.retry() } }
                    .buttonStyle(.primary)
                    .disabled(assistant.unavailableReason != nil)
            }
        }
    }

    /// What the user should know before using the result.
    private var note: String {
        if assistant.isAdvice {
            return String(localized: "These corrections are generated using AI and may contain inaccuracies.")
        }
        guard assistant.action != .compose else {
            return String(localized: "This text is generated using AI and may contain inaccuracies.")
        }
        guard let range = assistant.replaceableRange else {
            return String(
                localized: "The text has changed, so this can no longer replace it. Copy what you need, or start again."
            )
        }
        if assistant.losesFormatting(in: range) {
            return String(
                localized:
                    "This text is generated using AI and may contain inaccuracies. Replacing removes the links, images and formatting in the text."
            )
        }
        return String(localized: "This text is generated using AI and may contain inaccuracies.")
    }

    private func buttons(@ViewBuilder _ trailing: () -> some View) -> some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            Spacer()
            Button(assistant.isAdvice ? "Close" : "Cancel") { Task { await assistant.stop() } }
                .buttonStyle(.tertiary)
            trailing()
        }
    }
}
