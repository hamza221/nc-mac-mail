// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

/// Adds several members at once, found in one search over everybody a team can take in
/// ([ADR-0282](../../../../docs/decisions/0282-members-are-chosen-in-one-search-and-added-together.md)).
struct AddTeamMembersSheet: View {
    let team: TeamSummary
    let teams: TeamsModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var term = ""
    /// Nil while the server is being asked.
    @State private var found: [TeamCandidate]?
    @State private var hasFailed = false
    @State private var chosen: [TeamCandidate] = []
    @State private var isWorking = false
    @State private var failure: String?

    private var trimmed: String { term.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The one on screen, which has the members of a moment ago.
    private var current: TeamSummary { teams.team(team.remoteId) ?? team }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text("Add members to \(team.name)").font(.headline)
            TextField(
                "Search", text: $term,
                prompt: Text(
                    team.config.contains(.federated)
                        ? "Users, groups, teams, contacts, email or federated addresses"
                        : "Users, groups, teams, contacts or email addresses")
            )
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel(Text("Search for members"))
            if !chosen.isEmpty { chips }
            results
            if let failure { TeamFailureText(text: failure) }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add to \(team.name)", action: add)
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty || isWorking)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: 460)
        .task(id: trimmed) { await search() }
        .interactiveDismissDisabled(isWorking)
    }

    private var chips: some View {
        ScrollView {
            ContactFlowLayout(spacing: theme.metrics.spacing.tight) {
                ForEach(chosen, id: \.self) { candidate in
                    NCChip(candidate.name, role: .primary, onRemove: { toggle(candidate) })
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: Self.chipsHeight)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(Text("Chosen members"))
    }

    private var results: some View {
        let offered = TeamCandidates.offered(found ?? [], for: current)
        return List(offered, id: \.self) { candidate in
            let isChosen = chosen.contains(candidate)
            Button {
                toggle(candidate)
            } label: {
                NCListItem(candidate.name, subtitle: subtitle(candidate)) {
                    if candidate.type == .user {
                        NCAvatar(displayName: candidate.name, user: candidate.id, size: .small, label: .decorative)
                    } else {
                        symbol(candidate.type).view(size: .small, label: .decorative)
                            .frame(width: theme.metrics.avatar.small)
                    }
                } trailing: {
                    if isChosen { MailSymbol.checkmark.view(size: .small, label: .decorative) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isChosen ? .isSelected : [])
        }
        .frame(height: Self.listHeight)
        .overlay {
            if hasFailed {
                Text("The server could not be asked.").foregroundStyle(.secondary)
            } else if found == nil {
                ProgressView().controlSize(.small)
            } else if offered.isEmpty {
                Text(trimmed.isEmpty ? "Search for somebody to add." : "Nobody found who is not in the team already.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private static let listHeight = 240.0
    private static let chipsHeight = 96.0

    private func subtitle(_ candidate: TeamCandidate) -> String {
        // A team's own says that it is one: "Team owned by …".
        if candidate.type == .team, let detail = candidate.detail { return detail }
        return [candidate.kindTitle, candidate.detail].compactMap { $0 }.joined(separator: " · ")
    }

    private func symbol(_ type: TeamMemberType) -> MailSymbol {
        switch type {
        case .group: .group
        case .team: .team
        case .mail: .mail
        case .user, .contact: .account
        }
    }

    private func toggle(_ candidate: TeamCandidate) {
        failure = nil
        if let index = chosen.firstIndex(of: candidate) {
            chosen.remove(at: index)
        } else {
            chosen.append(candidate)
        }
    }

    private func add() {
        guard !chosen.isEmpty, !isWorking else { return }
        isWorking = true
        failure = nil
        Task {
            let people = chosen
            failure = await teams.perform(.addMembers(teamId: team.remoteId, people))
            isWorking = false
            guard failure == nil else { return }
            let missing = TeamCandidates.missing(people, in: current)
            guard !missing.isEmpty else { return dismiss() }
            chosen = missing
            failure = String(
                localized: "The server did not add \(missing.map(\.name).formatted(.list(type: .and))).")
        }
    }

    private func search() async {
        found = nil
        hasFailed = false
        if !trimmed.isEmpty {
            // A keystroke's worth of debounce.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
        }
        await teams.follow(.teamCandidates, key: trimmed) { row in
            guard let row else { return }
            found = row.answer(as: [TeamCandidate].self)
            hasFailed = found == nil
        }
    }
}
