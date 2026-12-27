// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NextcloudUI
import SwiftUI

/// "Schedule Meeting" with everybody in a team.
struct TeamMeetingButton: View {
    let team: TeamSummary
    let loginId: Int64?

    @Environment(AppSession.self) private var session: AppSession?
    @Environment(\.ncTheme) private var theme
    @State private var invited: TeamInvitees?

    private struct Key: Equatable {
        let members: [TeamMemberSummary]
        let loginId: Int64?
        let isShown: Bool
    }

    private var shell: CalendarShell? {
        guard let shell = session?.calendar, shell.isInMail, shell.canCreateEvents else { return nil }
        return shell
    }

    var body: some View {
        // Something is always there to hang the task on.
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            if let shell, let invited, !invited.people.isEmpty {
                Button("Schedule Meeting") {
                    shell.scheduleMeeting(with: invited.people, title: team.name, loginId: loginId)
                }
                .buttonStyle(.secondary)
                if invited.unknown > 0 {
                    Text(
                        invited.unknown == 1
                            ? "One member is left out, because their address is not known."
                            : "\(invited.unknown) members are left out, because their addresses are not known."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.top, invited?.people.isEmpty == false && shell != nil ? theme.metrics.spacing.standard : 0)
        .task(id: Key(members: team.members, loginId: loginId, isShown: shell != nil)) {
            guard let shell, let loginId else {
                invited = nil
                return
            }
            let users = team.members.filter { $0.kind == .user }.map(\.userId)
            let emails = (try? await shell.store.emails(ofServerUsers: users, loginId: loginId)) ?? [:]
            invited = TeamInvitees(team, emails: emails)
        }
    }
}

/// Who a meeting with a team invites.
nonisolated struct TeamInvitees: Equatable, Sendable {
    var people: [EventSeed.Person] = []
    /// Members nobody could write to: a user whose address the server does not tell, a group, a team.
    var unknown = 0

    /// Not the user, and nobody who has not joined yet.
    init(_ team: TeamSummary, emails: [String: String]) {
        var seen = Set<String>()
        for member in team.members where member.levelValue > 0 && !team.isSelf(member) {
            let email: String? =
                switch member.kind {
                case .user: emails[member.userId]
                case .mail, .contact: member.userId.contains("@") ? member.userId : nil
                case .group, .team: nil
                }
            guard let email else {
                unknown += 1
                continue
            }
            guard seen.insert(email.lowercased()).inserted else { continue }
            let name = member.displayName
            people.append(EventSeed.Person(email: email, name: name.isEmpty || name == email ? nil : name))
        }
    }
}

extension CalendarShell {
    /// "Schedule Meeting" for a login that is known.
    func scheduleMeeting(with people: [EventSeed.Person], title: String, loginId: Int64?) {
        var seed = EventSeed()
        seed.title = title
        seed.attendees = people
        seed.loginId = loginId
        editor?.edit(.new(seed))
    }
}
