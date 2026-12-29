// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

/// What a Contacts content column shows for the scopes that are not a list of cards: a team, a group, the
/// organisation charts, in place of the (always empty) contact list. Every other scope passes through to
/// `fallback`.
struct TeamScopeOverlay<Fallback: View>: View {
    let sessionId: String
    let scope: ContactsScope
    @ViewBuilder let fallback: () -> Fallback

    @Environment(ContactsBrowser.self) private var browser

    var body: some View {
        switch scope {
        case .team(let teamId): TeamDetailView(sessionId: sessionId, teamId: teamId).id(teamId)
        case .userGroup(let groupId): UserGroupView(sessionId: sessionId, groupId: groupId).id(groupId)
        case .organizationChart: OrgChartView(login: browser.login(sessionId))
        default: fallback()
        }
    }
}

/// One team: its picture and description, what belongs to it, its members with their levels, and the
/// actions the login's level allows
/// ([ux-spec.md](../../../../docs/product/ux-spec.md#teams-shared-items-and-the-organisation-chart-ws-37)).
struct TeamDetailView: View {
    let sessionId: String
    let teamId: String

    @Environment(AppSession.self) private var session
    @Environment(\.ncTheme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var sheet: Sheet?
    @State private var confirmLeave = false
    @State private var confirmDelete = false
    @State private var failure: String?
    @State private var isWorking = false
    @State private var hasCopied = false
    @State private var picture: TeamPicture?
    @State private var resources: [TeamResourceItem] = []
    @State private var calendars: [CalendarRecord] = []

    private enum Sheet: Identifiable, Hashable {
        case addMembers
        case settings
        case make(TeamResourceKind)
        var id: Self { self }
    }

    var body: some View {
        let teams = TeamsModels.model(sessionId, session: session)
        Group {
            if !teams.isAvailable {
                // No Circles (or no answer yet): nothing about Teams is drawn.
                Color.clear
            } else if let team = teams.team(teamId) {
                content(team, teams: teams)
            } else {
                ContentUnavailableView {
                    Label {
                        Text("Team not found")
                    } icon: {
                        MailSymbol.team.view(size: .large, label: .decorative)
                    }
                } description: {
                    Text("It may have been deleted, or you may have left it.")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .task { teams.refresh() }
        .alert(
            "Teams", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func content(_ team: TeamSummary, teams: TeamsModel) -> some View {
        List {
            Section {
                header(team, teams: teams)
            }
            if team.isMember {
                TeamResourceSections(items: resources, calendars: calendars, server: server) {
                    session.navigation.setShowingCalendar(true)
                }
                Section {
                    ForEach(team.members) { member in
                        TeamMemberRow(member: member, team: team, isSelf: team.isSelf(member)) { command in
                            run(command, teams: teams)
                        }
                    }
                } header: {
                    Text("Members")
                }
            }
        }
        .overlay { if !team.isMember { outside(team, teams: teams) } }
        .task(id: Follow(teams, .teamPicture, isOn: team.isMember && has(.teamPicture, teams))) {
            picture = nil
            guard team.isMember, has(.teamPicture, teams) else { return }
            await teams.follow(.teamPicture, key: teamId) { picture = $0?.answer(as: TeamPicture.self) }
        }
        .task(id: Follow(teams, .teamResources, isOn: team.isMember && has(.teamResources, teams))) {
            resources = []
            guard team.isMember, has(.teamResources, teams) else { return }
            await teams.follow(.teamResources, key: teamId) {
                resources = $0?.answer(as: [TeamResourceItem].self) ?? []
            }
        }
        .task(id: Follow(teams, .teamCalendar, isOn: team.isMember)) { await followCalendars(team, teams: teams) }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .addMembers: AddTeamMembersSheet(team: team, teams: teams)
            case .settings:
                TeamSettingsSheet(
                    team: team, teams: teams, sessionId: sessionId, picture: picture,
                    hasPictures: has(.teamPicture, teams))
            case .make(let kind):
                TeamResourceSheet(kind: kind, team: team) { await make(kind, named: $0, for: team, teams: teams) }
            }
        }
        .confirmationDialog(
            String(localized: "Leave \(team.name)?"), isPresented: $confirmLeave, titleVisibility: .visible
        ) {
            Button("Leave team", role: .destructive) { run(.leave(teamId: team.remoteId), teams: teams) }
        }
        .confirmationDialog(
            String(localized: "Delete \(team.name)?"), isPresented: $confirmDelete, titleVisibility: .visible
        ) {
            Button("Delete team", role: .destructive) { run(.delete(teamId: team.remoteId), teams: teams) }
        } message: {
            Text("Everything shared with this team stops being shared with its members.")
        }
        .navigationTitle(team.name)
    }

    // MARK: - Header

    private func header(_ team: TeamSummary, teams: TeamsModel) -> some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            HStack(alignment: .top, spacing: theme.metrics.spacing.standard) {
                TeamAvatar(name: team.name, picture: picture?.data)
                VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                    Text(verbatim: team.name).font(.title2.weight(.semibold)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(summaryLine(team)).font(.callout).foregroundStyle(.secondary)
                }
            }
            if hasCopied { Text("Link copied").font(.callout).foregroundStyle(.secondary) }
            if !team.description.isEmpty {
                Text(verbatim: team.description).textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 0) {
                actions(team, teams: teams)
                if team.isMember { TeamMeetingButton(team: team, loginId: teams.loginId) }
            }
        }
        .padding(.vertical, theme.metrics.spacing.tight)
    }

    private func actions(_ team: TeamSummary, teams: TeamsModel) -> some View {
        ContactFlowLayout(spacing: theme.metrics.spacing.tight) { buttons(team, teams: teams) }
    }

    @ViewBuilder
    private func buttons(_ team: TeamSummary, teams: TeamsModel) -> some View {
        if team.canManageMembers {
            Button("Add members") { sheet = .addMembers }.buttonStyle(.primary)
        }
        if team.canEditSettings {
            Button("Team settings") { sheet = .settings }.buttonStyle(.secondary)
        }
        // Together, so that the menu is level with a button.
        HStack(spacing: theme.metrics.spacing.tight) {
            createMenu(team, teams: teams)
            menu(team)
        }
    }

    @ViewBuilder
    private func createMenu(_ team: TeamSummary, teams: TeamsModel) -> some View {
        let kinds = offered(teams).filter { $0 != .collective || canMakeCollective(team) }
        if team.isMember, !kinds.isEmpty {
            Menu("Create") {
                ForEach(kinds) { kind in
                    Button {
                        sheet = .make(kind)
                    } label: {
                        Label {
                            Text(verbatim: kind.menuTitle)
                        } icon: {
                            kind.symbol.view(size: .small, label: .decorative)
                        }
                    }
                }
            }
            .fixedSize()
            .help("Create something for this team")
        }
    }

    private func menu(_ team: TeamSummary) -> some View {
        Menu {
            if let url = team.webURL(server: server) {
                Button("Copy link") { copy(url) }
                Button("Open in browser") { openURL(url) }
            }
            if team.canLeave {
                Button {
                    confirmLeave = true
                } label: {
                    Label {
                        Text("Leave team")
                    } icon: {
                        MailSymbol.leaveTeam.view(size: .small, label: .decorative)
                    }
                }
            }
            if team.canDelete {
                Divider()
                Button("Delete team", role: .destructive) { confirmDelete = true }
            }
        } label: {
            MailSymbol.more.view(size: .small, label: .text("More actions"))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func copy(_ url: URL) {
        NSPasteboard.general.copy(url.absoluteString)
        AccessibilityNotification.Announcement(String(localized: "Link copied")).post()
        hasCopied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            hasCopied = false
        }
    }

    private func summaryLine(_ team: TeamSummary) -> String {
        let members =
            team.memberCount == 1 ? String(localized: "1 member") : String(localized: "\(team.memberCount) members")
        guard let owner = team.ownerName else { return members }
        return team.isOwner
            ? String(localized: "\(members) · You own this team")
            : String(localized: "\(members) · Owned by \(owner)")
    }

    // MARK: - Not a member

    /// The list has the header at its top; this is what the empty rest of it says.
    private func outside(_ team: TeamSummary, teams: TeamsModel) -> some View {
        ContentUnavailableView {
            Label {
                Group {
                    switch team.standing {
                    case .requesting: Text("Your request to join this team is pending approval")
                    case .invited: Text("You are invited to join \(team.name)")
                    case .member, .outside: Text("You are not a member of \(team.name)")
                    }
                }
                .font(.title3)
            } icon: {
                MailSymbol.team.view(size: .large, label: .decorative)
            }
        } actions: {
            if team.standing == .requesting {
                Button("Cancel request") { run(.leave(teamId: team.remoteId), teams: teams) }
                    .buttonStyle(.secondary).disabled(isWorking)
            } else if team.canJoin {
                Button(team.standing == .invited ? "Join team" : "Request to join") {
                    run(.join(teamId: team.remoteId), teams: teams)
                }
                .buttonStyle(.primary).disabled(isWorking)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(theme.metrics.spacing.standard)
    }

    // MARK: - Data

    private var server: URL? { session.accounts.first { $0.id == sessionId }?.server }

    private func has(_ feature: ServerFeature, _ teams: TeamsModel) -> Bool {
        teams.loginId.map { session.calendar.features.has(feature, loginId: $0) } ?? false
    }

    private func offered(_ teams: TeamsModel) -> [TeamResourceKind] {
        TeamResourceKind.offered { has($0, teams) }
    }

    /// One for each team, and the server takes the team's name for it only from an administrator.
    private func canMakeCollective(_ team: TeamSummary) -> Bool {
        team.canEditSettings && !resources.contains { $0.provider == "collectives" }
    }

    /// What starts an observation again. Only a member may read these rows, and where the server does not
    /// have them they are not asked for.
    private struct Follow: Equatable {
        let loginId: Int64?
        let feature: ServerFeature
        let isOn: Bool

        init(_ teams: TeamsModel, _ feature: ServerFeature, isOn: Bool) {
            loginId = teams.loginId
            self.feature = feature
            self.isOn = isOn
        }
    }

    private func followCalendars(_ team: TeamSummary, teams: TeamsModel) async {
        calendars = []
        guard team.isMember, let loginId = teams.loginId else { return }
        do {
            for try await all in teams.store.observeCalendars(loginId: loginId) {
                calendars = TeamCalendars.shared(with: teamId, among: all)
            }
        } catch {
            TeamsModel.logger.error(
                "team calendars observation ended: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private func run(_ command: TeamCommand, teams: TeamsModel) {
        isWorking = true
        Task {
            failure = await teams.perform(command)
            isWorking = false
        }
    }

    /// Nil when it is there and shared, else the sentence to show.
    private func make(
        _ kind: TeamResourceKind, named name: String, for team: TeamSummary, teams: TeamsModel
    ) async -> String? {
        switch kind {
        case .folder: return await teams.perform(.make(.folder(name: name), teamId: team.remoteId))
        case .conversation: return await teams.perform(.make(.conversation(name: name), teamId: team.remoteId))
        case .collective:
            return await teams.perform(.make(.collective(teamName: team.collectiveName), teamId: team.remoteId))
        case .calendar:
            guard let loginId = teams.loginId else { return TeamCalendars.offline }
            return await TeamCalendars(center: session.calendar.management, store: teams.store).make(
                name, for: team.remoteId, sessionId: sessionId, loginId: loginId)
        }
    }
}

/// A team's picture, or its initials.
struct TeamAvatar: View {
    let name: String
    let picture: Data?

    var body: some View {
        if let picture {
            // The identity is what the library caches a photo by, so a new picture needs a new one.
            NCAvatar(
                displayName: name, user: "team-picture-\(picture.hashValue)", size: .extraLarge, label: .decorative
            ) {
                guard let image = NSImage(data: picture) else { throw AvatarUnavailable.undecodable }
                return Image(nsImage: image)
            }
        } else {
            NCAvatar(displayName: name, size: .extraLarge, label: .decorative)
        }
    }
}

/// One member: name, kind and level, and a menu with what the login may do to them.
private struct TeamMemberRow: View {
    let member: TeamMemberSummary
    let team: TeamSummary
    let isSelf: Bool
    let run: (TeamCommand) -> Void

    var body: some View {
        NCListItem(member.displayName, subtitle: "\(member.kindTitle) · \(member.levelTitle)") {
            NCAvatar(
                displayName: member.displayName, user: member.kind == .user ? member.userId : nil, size: .small,
                label: .decorative)
        } trailing: {
            if hasActions {
                Menu {
                    actions
                } label: {
                    MailSymbol.more.view(size: .small, label: .text("Member actions"))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .contextMenu { actions }
    }

    private var hasActions: Bool {
        team.canAccept(member) || team.canChangeLevel(of: member) || team.canRemove(member)
            || (isSelf && team.canLeave)
    }

    @ViewBuilder
    private var actions: some View {
        if team.canAccept(member) {
            Button("Accept") { run(.acceptMember(teamId: team.remoteId, memberId: member.memberId)) }
            Button("Reject") { run(.removeMember(teamId: team.remoteId, memberId: member.memberId)) }
            Divider()
        }
        if team.canChangeLevel(of: member) {
            ForEach(team.availableLevels(for: member), id: \.self) { level in
                Button(levelLabel(level)) {
                    run(.setLevel(teamId: team.remoteId, memberId: member.memberId, level: level))
                }
            }
            Divider()
        }
        if isSelf && team.canLeave {
            Button("Leave team") { run(.leave(teamId: team.remoteId)) }
        } else if team.canRemove(member) && !member.isRequesting {
            Button("Remove member", role: .destructive) {
                run(.removeMember(teamId: team.remoteId, memberId: member.memberId))
            }
        }
    }

    /// Web Contacts' wording (`levelChangeLabel`).
    private func levelLabel(_ level: TeamMemberLevel) -> String {
        if level == .owner { return String(localized: "Promote as sole owner") }
        return member.levelValue < level.rawValue
            ? String(localized: "Promote to \(level.title)") : String(localized: "Demote to \(level.title)")
    }
}
