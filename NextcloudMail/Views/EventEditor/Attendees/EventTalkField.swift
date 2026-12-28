// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailSync
import NextcloudUI
import SwiftUI

/// The event's conversation, or the button that gives it one. Only where the server has Talk.
struct EventTalkField: View {
    let model: EventEditorModel
    let group: EventCalendarGroup

    @State private var isChoosing = false

    var body: some View {
        if let server = group.server {
            EventFieldRow(title: String(localized: "Talk")) {
                if EventConversation.isIn(model.draft, on: server) {
                    SignedWord(symbol: .videoCall, words: String(localized: "This event has a conversation"))
                } else {
                    Button("Add Talk Conversation…") { isChoosing = true }
                        .disabled(model.services.isOffline())
                        .help(model.services.isOffline() ? "Talk needs a connection." : "")
                }
            }
            .sheet(isPresented: $isChoosing) { TalkPicker(model: model, group: group, server: server) }
        }
    }
}

/// The conversations the user moderates, and a new one.
struct TalkPicker: View {
    let model: EventEditorModel
    let group: EventCalendarGroup
    let server: URL

    /// Nil: not read yet.
    @State private var conversations: [TalkConversation]?
    @State private var hasFailed = false
    @State private var chosen: TalkConversation.ID?
    @State private var isMaking = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme

    static let size = CGSize(width: 420, height: 460)

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            Text("Talk Conversation").font(.headline).accessibilityAddTraits(.isHeader)
            list
            if group.features.contains(.talkRoomCreation) {
                HStack {
                    Button("New Public Conversation") { make(isPublic: true) }
                        .help("Anybody with the link can join.")
                    Button("New Private Conversation") { make(isPublic: false) }
                        .help("Only people who are added can join.")
                    if isMaking { ProgressView().controlSize(.small) }
                }
                .disabled(isMaking)
            }
            if let problem {
                Text(verbatim: problem).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Conversation") {
                    if let chosen { use(token: chosen) }
                }
                .buttonStyle(NCButtonStyle.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(chosen == nil || isMaking)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .task {
            await model.services.scheduling(group.sessionId)?.requestConversations()
            await model.followAnswer(.talkConversations, SchedulingKey.all, as: [TalkConversation].self) { answer in
                conversations = answer.value ?? []
                if case .failed = answer { hasFailed = true } else { hasFailed = false }
            }
        }
    }

    @ViewBuilder
    private var list: some View {
        if let conversations, !conversations.isEmpty {
            List(conversations, selection: $chosen) { conversation in
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: conversation.name).lineLimit(1)
                    Text(conversation.isPublic ? "Public" : "Private").font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            .listStyle(.inset)
            .accessibilityLabel(Text("Conversations you moderate"))
        } else {
            Group {
                if conversations == nil {
                    ProgressView()
                } else if hasFailed {
                    Text("The conversations could not be read.")
                } else {
                    Text("There is no conversation that you moderate.")
                }
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func make(isPublic: Bool) {
        guard let scheduling = model.services.scheduling(group.sessionId) else {
            problem = String(localized: "Talk needs a connection.")
            return
        }
        isMaking = true
        problem = nil
        let key = UUID().uuidString
        let title = model.draft.title.isEmpty ? String(localized: "Talk conversation for event") : model.draft.title
        let delegator = EventConversation.userId(ofPrincipal: model.calendar?.info.delegatorURL)
        Task {
            defer { isMaking = false }
            let outcome = await scheduling.createConversation(
                named: title, isPublic: isPublic, about: model.draft.notes, delegator: delegator, key: key)
            guard outcome.isSuccess,
                let row = try? await model.services.store.serverResult(
                    kind: SchedulingKind.talkCreated.rawValue, key: key, loginId: group.loginId),
                let conversation = SchedulingAnswer<TalkConversation>(row).value
            else {
                problem = String(localized: "The conversation could not be made.")
                return
            }
            use(token: conversation.token)
        }
    }

    private func use(token: String) {
        let isPlace = EventConversation.add(EventConversation.link(token: token, on: server), to: &model.draft)
        model.say(
            isPlace
                ? String(localized: "The conversation is the location now.")
                : String(localized: "The conversation is in the description."))
        dismiss()
    }
}
