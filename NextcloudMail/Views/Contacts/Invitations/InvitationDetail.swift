// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailSync
import NextcloudUI
import SwiftUI

/// The detail column for ``ContactsScope/invitations``.
struct InvitationDetailColumn: View {
    let sessionId: String

    @Environment(AppSession.self) private var session

    var body: some View {
        InvitationPane(model: InvitationsModels.model(sessionId, session: session))
    }
}

struct InvitationPane: View {
    let model: InvitationsModel

    var body: some View {
        if model.visibility != .shown {
            Color.clear
        } else if let invitation = model.selected {
            InvitationDetail(model: model, invitation: invitation).id(invitation.key)
        } else {
            ContentUnavailableView {
                Label {
                    model.selection == nil
                        ? Text("No invitation selected") : Text("This invitation is no longer open")
                } icon: {
                    MailSymbol.externalInvitation.view(size: .large, label: .decorative)
                }
            } description: {
                if model.selection != nil { Text("It was accepted or revoked, or it has expired.") }
            }
        }
    }
}

/// One open invitation, and what can be done with it.
struct InvitationDetail: View {
    let model: InvitationsModel
    let invitation: OpenInvitation
    var pasteboard = NSPasteboard.general

    @Environment(\.ncTheme) private var theme
    @State private var isWorking = false
    @State private var failure: String?
    /// What just worked: "Link copied". Goes by itself.
    @State private var notice: String?
    @State private var isSending = false
    @State private var isRevoking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.loose) {
                Text(verbatim: invitation.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                facts
                VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                    buttons
                    Text("Anybody who has the link or the code can accept this invitation.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if let failure { NCNoteCard(.error) { Text(verbatim: failure) } }
                }
            }
            .padding(theme.metrics.spacing.loose)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $isSending) { InviteSheet(model: model, invitation: invitation) }
        .confirmationDialog("Revoke this invitation?", isPresented: $isRevoking, titleVisibility: .visible) {
            Button("Revoke", role: .destructive) {
                run { () throws(InvitationRefusal) in
                    try await model.revoke(invitation)
                    return nil
                }
            }
        } message: {
            Text("The link and the code stop working.")
        }
        .task(id: notice) {
            guard let notice else { return }
            AccessibilityNotification.Announcement(notice).post()
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self.notice = nil }
        }
    }

    private var facts: some View {
        Grid(
            alignment: .leadingFirstTextBaseline, horizontalSpacing: theme.metrics.spacing.standard,
            verticalSpacing: theme.metrics.spacing.tight
        ) {
            if let email = invitation.email { InvitationFact("Sent to", email) }
            InvitationFact("Created", invitation.created.formatted(date: .long, time: .shortened))
            if let expires = invitation.expires {
                InvitationFact("Expires", expires.formatted(date: .long, time: .shortened))
            }
        }
    }

    private var buttons: some View {
        ContactFlowLayout(spacing: theme.metrics.spacing.tight) {
            Group {
                if let email = invitation.email {
                    Button("Resend email") {
                        run { () throws(InvitationRefusal) in
                            try await model.resend(invitation)
                            return String(localized: "Sent to \(email)")
                        }
                    }
                } else {
                    Button("Send by email…") { isSending = true }
                }
            }
            .buttonStyle(.primary)
            Button("Copy link") { copy(.link, String(localized: "Link copied")) }.buttonStyle(.secondary)
            Button("Copy code") { copy(.code, String(localized: "Code copied")) }.buttonStyle(.secondary)
            Button("Copy encoded code") { copy(.encodedCode, String(localized: "Encoded code copied")) }
                .buttonStyle(.secondary)
                .help("The same code in Base64, for a server that asks for it like that")
            Button("Revoke…", role: .destructive) { isRevoking = true }.buttonStyle(.error)
            if isWorking {
                ProgressView().controlSize(.small)
            } else if let notice {
                Text(verbatim: notice).foregroundStyle(.secondary)
            }
        }
        .disabled(isWorking)
    }

    private func copy(_ form: InvitationForm, _ done: String) {
        run { () throws(InvitationRefusal) in
            pasteboard.copy(try await model.copy(form, of: invitation))
            return done
        }
    }

    private func run(_ work: @escaping () async throws(InvitationRefusal) -> String?) {
        guard !isWorking else { return }
        isWorking = true
        failure = nil
        notice = nil
        Task {
            do throws(InvitationRefusal) {
                notice = try await work()
            } catch {
                failure = error.text
            }
            isWorking = false
        }
    }
}

/// One labelled line of a `Grid`.
struct InvitationFact: View {
    private let label: LocalizedStringKey
    private let value: String

    init(_ label: LocalizedStringKey, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(verbatim: value).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}
