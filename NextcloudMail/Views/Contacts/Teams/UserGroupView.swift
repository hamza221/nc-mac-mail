// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

/// A group an administrator manages: who is in it, and nothing to change.
struct UserGroupView: View {
    let sessionId: String
    let groupId: String

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.ncTheme) private var theme
    /// Nil until the server answered.
    @State private var members: [String]?
    @State private var hasFailed = false

    var body: some View {
        let teams = TeamsModels.model(sessionId, session: session)
        Group {
            if !teams.isAvailable {
                Color.clear
            } else if let group = teams.group(groupId) {
                content(group)
                    .task(id: teams.loginId) {
                        await teams.follow(.groupMembers, key: groupId) { row in
                            guard let row else { return }
                            members = row.answer(as: [String].self)
                            hasFailed = members == nil
                        }
                    }
            } else {
                ContentUnavailableView {
                    Label {
                        Text("Group not found")
                    } icon: {
                        MailSymbol.group.view(size: .large, label: .decorative)
                    }
                } description: {
                    Text("An administrator may have removed it, or you from it.")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }

    private func content(_ group: UserGroup) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                    HStack(spacing: theme.metrics.spacing.standard) {
                        TeamAvatar(name: group.name, picture: nil)
                        Text(verbatim: group.name).font(.title2.weight(.semibold)).textSelection(.enabled)
                            .accessibilityAddTraits(.isHeader)
                    }
                    Text("This is a read-only group managed by administrators.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, theme.metrics.spacing.tight)
            }
            Section {
                if let members {
                    let people = UserGroupMembers.named(members, from: browser.login(sessionId))
                    ForEach(people) { person in
                        NCListItem(person.name, subtitle: person.name == person.id ? nil : person.id) {
                            NCAvatar(displayName: person.name, user: person.id, size: .small, label: .decorative)
                        }
                    }
                } else if hasFailed {
                    Text("The members could not be loaded.").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            } header: {
                Text("Members")
            }
        }
        .navigationTitle(group.name)
    }
}

/// The server lists user ids only. Its address book, which is mirrored, has the names.
nonisolated enum UserGroupMembers {
    struct Person: Identifiable, Equatable {
        let id: String
        let name: String
    }

    @MainActor
    static func named(_ userIds: [String], from login: ContactsLoginModel) -> [Person] {
        let books = Set(login.books.filter(SharedItemsScope.isSystemAddressBook).compactMap(\.id))
        return named(userIds, entries: login.entries.filter { books.contains($0.record.addressBookId) })
    }

    /// By name.
    static func named(_ userIds: [String], entries: [ContactEntry]) -> [Person] {
        let names = Dictionary(
            entries.compactMap { entry in entry.record.uid.map { ($0, entry.displayName(order: .displayName)) } },
            uniquingKeysWith: { first, _ in first })
        return userIds.map { id in
            Person(id: id, name: names[id].flatMap { $0.isEmpty ? nil : $0 } ?? id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
