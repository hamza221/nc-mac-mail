// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// "External invitations" in one login's Contacts section, with the number still open
/// ([ux-spec.md](../../../../docs/product/ux-spec.md#external-invitations-ws-68)). Nothing at all on a
/// server that does not offer them.
struct InvitationsSidebarRow: View {
    let sessionId: String

    @Environment(AppSession.self) private var session

    var body: some View {
        let model = InvitationsModels.model(sessionId, session: session)
        if model.visibility == .shown {
            NCNavigationItem(
                String(localized: "External invitations"), icon: MailSymbol.externalInvitation.symbol,
                count: model.invitations.count
            )
            .sidebarRowAccessibility(
                title: String(localized: "External invitations"),
                count: .openInvitations(model.invitations.count)
            )
            .tag(SidebarSelection.contacts(sessionId: sessionId, scope: .invitations))
        }
    }
}

/// The content column for ``ContactsScope/invitations``.
struct InvitationsColumn: View {
    let sessionId: String

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser

    var body: some View {
        let model = InvitationsModels.model(sessionId, session: session)
        let isGone = model.visibility == .hidden && !session.navigation.isShowingCalendar
        InvitationsList(model: model, contact: newContact(model)) { contact in
            session.navigation.select(.contacts(sessionId: sessionId, scope: .all))
            browser.reveal(contact)
        }
        .task { model.refresh() }
        // The administrator switched them off while this was open, or since the last launch.
        .onChange(of: isGone, initial: true) { _, isGone in
            if isGone { session.navigation.select(.contacts(sessionId: sessionId, scope: .all)) }
        }
    }

    /// The contact of the invitation accepted last, once the sync has brought it.
    private func newContact(_ model: InvitationsModel) -> InvitationsList.Contact? {
        guard let uid = model.accepted?.contactUID,
            let entry = browser.login(sessionId).entries.first(where: { $0.record.uid == uid })
        else { return nil }
        return .init(id: entry.id, name: entry.record.displayName ?? "")
    }
}

/// The open invitations, and the two ways to get a new one.
struct InvitationsList: View {
    struct Contact: Equatable {
        let id: Int64
        let name: String
    }

    let model: InvitationsModel
    let contact: Contact?
    let show: (Int64) -> Void

    private enum Sheet: Identifiable {
        case invite, accept
        var id: Self { self }
    }

    @Environment(\.ncTheme) private var theme
    @State private var sheet: Sheet?

    var body: some View {
        if model.visibility == .shown {
            @Bindable var model = model
            List(selection: $model.selection) {
                ForEach(model.invitations) { invitation in
                    InvitationRow(invitation: invitation).tag(invitation.key)
                }
            }
            .overlay { if model.invitations.isEmpty { empty } }
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .navigationTitle("External invitations")
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .invite: InviteSheet(model: model, invitation: nil)
                case .accept: AcceptInvitationSheet(model: model)
                }
            }
        } else {
            Color.clear
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            HStack(spacing: theme.metrics.spacing.tight) {
                Button("Invite…") { sheet = .invite }.buttonStyle(.primary)
                Button("Accept invitation…") { sheet = .accept }.buttonStyle(.secondary)
            }
            if model.accepted != nil { acceptedNote }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(theme.metrics.spacing.standard)
        .background(.background)
    }

    /// The buttons are not in the card: it reads what it holds as one text, and they would be lost to
    /// VoiceOver.
    @ViewBuilder
    private var acceptedNote: some View {
        NCNoteCard(.success) {
            if let contact {
                Text("Invitation accepted. \(contact.name) is in your contacts now.")
            } else {
                Text("Invitation accepted. The new contact arrives with the next sync.")
            }
        }
        HStack(spacing: theme.metrics.spacing.standard) {
            if let contact {
                Button("Show contact") {
                    model.accepted = nil
                    show(contact.id)
                }
            }
            Button("Dismiss") { model.accepted = nil }
        }
        .buttonStyle(.tertiary)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label {
                Text("No open invitations")
            } icon: {
                MailSymbol.externalInvitation.view(size: .large, label: .decorative)
            }
        } description: {
            Text("Invite somebody who uses another server, and you both get the other as a contact.")
        }
    }
}

private struct InvitationRow: View {
    let invitation: OpenInvitation

    var body: some View {
        NCListItem(
            invitation.title,
            subtitle: invitation.expires.map {
                String(localized: "Expires \($0.formatted(date: .abbreviated, time: .omitted))")
            }
        ) {
            (invitation.email == nil ? MailSymbol.shareLink : MailSymbol.mail).view(size: .medium, label: .decorative)
        }
    }
}
