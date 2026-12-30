// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailNet
import NextcloudUI
import SwiftUI

/// Makes an invitation, or sends one that was made without an address.
struct InviteSheet: View {
    let model: InvitationsModel
    /// The one to send, nil for a new one.
    let invitation: OpenInvitation?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var email = ""
    @State private var message = ""
    @State private var isWorking = false
    @State private var failure: String?

    private var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text(invitation == nil ? "Invite somebody on another server" : "Send the invitation by email")
                .font(.headline)
            Text(
                invitation == nil
                    ? "When they accept, you both get the other as a contact and can share with each other."
                    : "Your server sends them the link. The invitation is then valid for its full time again."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            field(invitation == nil ? "Email address (optional)" : "Email address") { label in
                TextField(label, text: $email, prompt: Text(verbatim: "name@example.com"))
                    .textContentType(.emailAddress)
                    .onSubmit(submit)
            }
            field("Personal message (optional)") { label in
                TextField(label, text: $message, prompt: Text(verbatim: ""), axis: .vertical).lineLimit(3...6)
            }
            .disabled(address.isEmpty)
            if !address.isEmpty { InvitationEmailPreview(model: model, address: address, message: message) }
            if invitation == nil, address.isEmpty {
                Text("Without an address nothing is sent. Copy the link or the code afterwards and pass it on.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let failure { NCNoteCard(.error) { Text(verbatim: failure) } }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(address.isEmpty && invitation == nil ? "Create invitation" : "Send invitation", action: submit)
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: 440)
        .interactiveDismissDisabled(isWorking)
    }

    private var canSubmit: Bool { !isWorking && (invitation == nil || !address.isEmpty) }

    private func field(
        _ label: LocalizedStringKey, @ViewBuilder _ control: (LocalizedStringKey) -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            Text(label).font(.callout).accessibilityHidden(true)
            control(label).labelsHidden().textFieldStyle(.roundedBorder).accessibilityLabel(Text(label))
        }
    }

    private func submit() {
        guard canSubmit else { return }
        isWorking = true
        failure = nil
        Task {
            do throws(InvitationRefusal) {
                if let invitation {
                    try await model.send(invitation, to: address, message: message)
                } else {
                    try await model.create(email: address, message: message)
                }
                dismiss()
            } catch {
                failure = error.text
            }
            isWorking = false
        }
    }
}

/// What the recipient will read, folded away until asked for. The server writes the email itself, in the
/// sender's language there, so this has its words and not its layout
/// ([ADR-0289](../../../../docs/decisions/0289-the-encoded-code-and-the-email-preview-are-made-here.md)).
struct InvitationEmailPreview: View {
    let model: InvitationsModel
    let address: String
    let message: String

    @Environment(\.ncTheme) private var theme
    @State private var isShown = false
    @State private var name: String?

    /// - Parameter name: the sender's, as the server has it.
    static func text(name: String, message: String) -> String {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            String(localized: "\(name) invites you to exchange contact information."),
            String(localized: "This will allow you to share data with each other."),
            message.isEmpty ? nil : String(localized: "Message: \(message)"),
            String(localized: "To accept this invite, click the button below and sign in with your cloud provider:"),
            String(localized: "[Accept invitation]"),
            String(localized: "Your server adds the link and the code when it sends the email."),
        ].compactMap(\.self).joined(separator: "\n\n")
    }

    var body: some View {
        DisclosureGroup("Email preview", isExpanded: $isShown) {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                Text("This is what \(address) will receive:").font(.callout).foregroundStyle(.secondary)
                if let name {
                    ScrollView {
                        Text(verbatim: Self.text(name: name, message: message))
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(theme.metrics.spacing.standard)
                    }
                    .frame(height: 180)
                    .background(.quinary, in: .rect(cornerRadius: theme.metrics.radius.element))
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: isShown) {
            if isShown, name == nil { name = await model.senderName() }
        }
    }
}

/// Accepts an invitation in two steps: what was pasted, and what will be sent where.
struct AcceptInvitationSheet: View {
    let model: InvitationsModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var pasted = ""
    @State private var invitation: InvitationReference?
    @State private var sender: InvitationSender?
    @State private var isWorking = false
    @State private var failure: String?

    /// - Parameter pasted: what the field starts with.
    init(model: InvitationsModel, pasted: String = "", invitation: InvitationReference? = nil) {
        self.model = model
        _pasted = State(initialValue: pasted)
        _invitation = State(initialValue: invitation)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text("Accept invitation").font(.headline)
            if let invitation { confirm(invitation) } else { paste }
            if let failure { NCNoteCard(.error) { Text(verbatim: failure) } }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if let invitation {
                    Button("Back", action: back).disabled(isWorking)
                    Button("Accept") { accept(invitation) }
                        .buttonStyle(.primary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isWorking || sender?.email == nil)
                } else {
                    Button("Continue", action: read)
                        .buttonStyle(.primary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(pasted.allSatisfy(\.isWhitespace))
                }
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: 440)
        .interactiveDismissDisabled(isWorking)
        .task(id: invitation) {
            guard invitation != nil else { return }
            isWorking = true
            sender = await model.sender()
            isWorking = false
            if sender == nil {
                failure = String(localized: "The server did not say what it would send. Go back and try again.")
            }
        }
    }

    private var paste: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            Text("Invitation link or code").font(.callout).accessibilityHidden(true)
            TextField("Invitation link or code", text: $pasted, prompt: Text(verbatim: ""))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Invitation link or code"))
                .onSubmit(read)
            Text("Paste what the other person sent you. Nothing is sent yet.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func confirm(_ invitation: InvitationReference) -> some View {
        Text("This invitation is from the server")
        Text(verbatim: invitation.server)
            .font(.title3.weight(.semibold))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        if let sender {
            Text("If you accept, that server gets:")
            Grid(
                alignment: .leadingFirstTextBaseline, horizontalSpacing: theme.metrics.spacing.standard,
                verticalSpacing: theme.metrics.spacing.tight
            ) {
                InvitationFact("Federated Cloud ID", sender.cloudId)
                InvitationFact("Name", sender.name)
                if let email = sender.email { InvitationFact("Email address", email) }
            }
            if sender.email == nil {
                NCNoteCard(.warning) {
                    Text(
                        "The other server needs an email address, and your account has none. Add it on your server first."
                    )
                }
            } else {
                Text("The person who invited you is added to your contacts.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func read() {
        guard !pasted.allSatisfy(\.isWhitespace) else { return }
        invitation = InvitationReference(pasted: pasted)
        failure =
            invitation == nil
            ? String(localized: "This is not an invitation. Copy the whole link or code, or ask for a new one.") : nil
    }

    private func back() {
        invitation = nil
        sender = nil
        failure = nil
    }

    private func accept(_ invitation: InvitationReference) {
        guard !isWorking else { return }
        isWorking = true
        failure = nil
        Task {
            do throws(InvitationRefusal) {
                try await model.accept(invitation)
                dismiss()
            } catch {
                failure = error.text
            }
            isWorking = false
        }
    }
}
