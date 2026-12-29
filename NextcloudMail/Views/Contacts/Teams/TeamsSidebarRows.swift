// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailSync
import NextcloudUI
import SwiftUI

/// The Teams rows of one login's Contacts section: one per team, the groups an administrator manages, and
/// "New team…"
/// ([ux-spec.md](../../../../docs/product/ux-spec.md#teams-shared-items-and-the-organisation-chart-ws-37)).
///
/// Draws nothing at all unless the login's `teams` row is `ready` — on a server without the
/// Circles app there is no Teams row, no empty state and no disabled button (ADR-0097).
struct TeamsSidebarRows: View {
    let model: ContactsLoginModel

    @Environment(AppSession.self) private var session
    @State private var isCreating = false
    @State private var failure: String?

    var body: some View {
        let teams = TeamsModels.model(model.sessionId, session: session)
        if teams.isAvailable {
            ForEach(teams.teams) { team in
                NCNavigationItem(team.name, icon: MailSymbol.team.symbol, count: team.memberCount)
                    .sidebarRowAccessibility(title: team.name, count: .members(team.memberCount))
                    .tag(SidebarSelection.contacts(sessionId: model.sessionId, scope: .team(team.remoteId)))
                    .contextMenu { menu(for: team, teams: teams) }
            }
            ForEach(teams.groups) { group in
                NCNavigationItem(group.name, icon: MailSymbol.group.symbol, count: group.count)
                    .sidebarRowAccessibility(title: group.name, count: .members(group.count))
                    .tag(SidebarSelection.contacts(sessionId: model.sessionId, scope: .userGroup(group.id)))
            }
            Button {
                isCreating = true
            } label: {
                NCNavigationItem(String(localized: "New team…"), icon: MailSymbol.add.symbol)
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $isCreating) {
                NewTeamSheet(
                    teams: teams,
                    canBeLocal: teams.loginId.map { session.calendar.features.has(.localTeam, loginId: $0) } ?? false
                ) { id in
                    session.navigation.select(.contacts(sessionId: model.sessionId, scope: .team(id)))
                }
            }
            .alert(
                "Teams", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
        }
    }

    @ViewBuilder
    private func menu(for team: TeamSummary, teams: TeamsModel) -> some View {
        if let url = team.webURL(server: session.accounts.first { $0.id == model.sessionId }?.server) {
            Button("Copy link") { NSPasteboard.general.copy(url.absoluteString) }
        }
        if team.canJoin {
            Button(team.standing == .invited ? "Join team" : "Request to join") {
                Task { failure = await teams.perform(.join(teamId: team.remoteId)) }
            }
        }
    }
}

/// "New team": a name, then `POST …/circles` (online only; the server names conflicts).
struct NewTeamSheet: View {
    let teams: TeamsModel
    /// On a global scale server a team can stay on this one.
    let canBeLocal: Bool
    let created: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var name = ""
    @State private var isLocal = false
    @State private var isWorking = false
    @State private var failure: String?

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text("New team").font(.headline)
            Text("Create your own teams for sharing. Add Nextcloud users, contacts, or anyone via email.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Team name", text: $name)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Team name"))
                .onSubmit(create)
            if !trimmed.isEmpty, TeamName.isTooShort(name) {
                Text(verbatim: TeamName.hint).font(.callout).foregroundStyle(.secondary)
            }
            if canBeLocal {
                Toggle("Local team", isOn: $isLocal)
                Text("This team will not be shared with the other instances of the global scale.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let failure { TeamFailureText(text: failure) }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create team", action: create)
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(TeamName.isTooShort(name) || isWorking)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: 380)
    }

    private func create() {
        guard !TeamName.isTooShort(name), !isWorking else { return }
        isWorking = true
        failure = nil
        Task {
            let answer = await teams.create(name: trimmed, isLocal: isLocal && canBeLocal)
            isWorking = false
            failure = answer.failure
            guard answer.failure == nil else { return }
            dismiss()
            if let id = answer.id { created(id) }
        }
    }
}
