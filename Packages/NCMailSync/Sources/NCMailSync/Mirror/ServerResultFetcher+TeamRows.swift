// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
internal import NCMailCore
internal import NCMailNet
internal import NCMailStore

/// Somebody or something a team can take in, as the server's search names it.
public struct TeamCandidate: Codable, Sendable, Hashable, Identifiable {
    /// A user id, `user@server`, a group id, a team id or an address, as ``type`` says.
    public var id: String
    public var type: TeamMemberType
    public var name: String
    /// What tells two of the same name apart: an address, a server, a team's owner.
    public var detail: String?
    /// A user of another server.
    public var isRemote: Bool
    /// The administrator trusts that server, or the server does not say.
    public var isTrusted: Bool

    public init(
        id: String, type: TeamMemberType, name: String, detail: String? = nil, isRemote: Bool = false,
        isTrusted: Bool = true
    ) {
        self.id = id
        self.type = type
        self.name = name
        self.detail = detail
        self.isRemote = isRemote
        self.isTrusted = isTrusted
    }
}

/// Something that belongs to a team.
public struct TeamResourceItem: Codable, Sendable, Hashable, Identifiable {
    public var itemId: String
    public var name: String
    public var url: String?
    public var emoji: String?
    /// `files`, `collectives`, `talk`, `deck`, `groupfolders`, or what an app of the future is called.
    public var provider: String
    /// In the user's language.
    public var providerName: String

    public var id: String { "\(provider)/\(itemId)" }

    public init(
        itemId: String, name: String, url: String? = nil, emoji: String? = nil, provider: String, providerName: String
    ) {
        self.itemId = itemId
        self.name = name
        self.url = url
        self.emoji = emoji
        self.provider = provider
        self.providerName = providerName
    }
}

public struct TeamPicture: Codable, Sendable, Equatable {
    public var data: Data

    public init(data: Data) { self.data = data }

    /// The web client sends up to 512 pixels a side. A picture beyond this is not worth a database row.
    static let maximumBytes = 5 * 1_024 * 1_024
}

/// A group an administrator manages.
public struct UserGroup: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var count: Int

    public init(id: String, name: String, count: Int) {
        self.id = id
        self.name = name
        self.count = count
    }
}

/// What apps other than Files share between the login and one user.
public struct RelatedItems: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Hashable, Identifiable {
        public var id: String
        public var title: String
        public var detail: String?
        public var url: String?

        public init(id: String, title: String, detail: String? = nil, url: String? = nil) {
            self.id = id
            self.title = title
            self.detail = detail
            self.url = url
        }
    }

    public var talk: [Item] = []
    public var calendar: [Item] = []
    public var deck: [Item] = []

    public init(talk: [Item] = [], calendar: [Item] = [], deck: [Item] = []) {
        self.talk = talk
        self.calendar = calendar
        self.deck = deck
    }
}

extension ServerResultFetcher {
    /// How long the answers to a search are kept: they are other people's names and addresses.
    private static let searchLife: Int64 = 3_600

    func teamCandidates(_ term: String, loginId: Int64) async throws -> ServerResultPayload {
        let data = try await client.get(term.isEmpty ? .recommendedSharees : .teamSharees(search: term)).data
        try await store.deleteServerResults(
            kind: ServerResultKind.teamCandidates.rawValue, olderThan: now() - Self.searchLife, loginId: loginId)
        return try ready(teamCandidatesFound(data))
    }

    func teamResources(_ teamId: String) async throws -> ServerResultPayload {
        let data = try await client.get(.teamResources(teamId: teamId)).data
        return try ready(teamResourceItems(data))
    }

    func teamPicture(_ teamId: String) async throws -> ServerResultPayload {
        do {
            let (data, _) = try await client.bytes(.teamPicture(teamId: teamId))
            guard !data.isEmpty, data.count <= TeamPicture.maximumBytes else { return .empty }
            return try ready(TeamPicture(data: data))
        } catch MailError.notFound {
            return .empty
        }
    }

    // MARK: - Groups

    /// The user id, which the login name need not be.
    func currentUserId() async throws -> String {
        if let userId { return userId }
        guard let id = try await client.get(.currentUser).data.objectValue?.string("id"), !id.isEmpty else {
            throw ServerResultError.unknownKey
        }
        userId = id
        return id
    }

    func userGroups() async throws -> ServerResultPayload {
        let data = try await client.get(.userGroups(userId: try await currentUserId())).data
        return try ready(
            items(data.objectValue?["groups"]).compactMap { group -> UserGroup? in
                guard let id = group.string("id") else { return nil }
                // An LDAP group may not know its size.
                return UserGroup(id: id, name: group.string("displayname") ?? id, count: group.int("usercount") ?? 0)
            })
    }

    func groupMembers(_ groupId: String) async throws -> ServerResultPayload {
        let data = try await client.get(.groupMembers(groupId: groupId)).data
        guard case .array(let users)? = data.objectValue?["users"] else { return try ready([String]()) }
        return try ready(users.compactMap(\.stringValue))
    }

    // MARK: - Related items

    /// The app that answers has no capability and no navigation entry. Its route takes no object, so a 404
    /// says that it is not there: it is not asked again before the next server check (ADR-0280).
    func relatedItems(with userId: String, loginId: Int64) async throws -> ServerResultPayload {
        guard !userId.isEmpty else { throw ServerResultError.unknownKey }
        let snapshot = try await store.serverSnapshot(loginId: loginId)?.snapshot
        // Before the first check there is no snapshot, and the route itself says.
        guard snapshot == nil || ServerFeature.relatedItems.isAvailable(on: snapshot) else { return .empty }
        var found = RelatedItems()
        var failure: (any Error)?
        for (type, items) in [
            ("talk", \RelatedItems.talk), ("calendar", \.calendar), ("deck", \.deck),
        ] as [(String, WritableKeyPath<RelatedItems, [RelatedItems.Item]>)] {
            do {
                found[keyPath: items] = relatedItemsFound(
                    try await client.get(.relatedItems(userId: userId, type: type)).data)
            } catch MailError.notFound {
                try await store.markFeatureRefused(ServerFeature.relatedItems.rawValue, loginId: loginId)
                return .empty
            } catch MailError.server(let status, let message) {
                // One kind that fails does not hide the others, as in the web client.
                failure = MailError.server(status: status, message: message)
            }
        }
        if let failure, found == RelatedItems() { throw failure }
        return try ready(found)
    }

    private func ready(_ value: some Encodable) throws -> ServerResultPayload {
        .ready(try JSONDecoder().decode(AnyJSON.self, from: JSONEncoder().encode(value)))
    }
}

private func items(_ list: AnyJSON?) -> [[String: AnyJSON]] {
    guard case .array(let items)? = list else { return [] }
    return items.compactMap(\.objectValue)
}

/// The search's answer as one list, exact matches first, then by kind as the web client orders them:
/// users, groups, addresses, users elsewhere, teams.
func teamCandidatesFound(_ data: AnyJSON) -> [TeamCandidate] {
    guard let fields = data.objectValue else { return [] }
    var seen = Set<String>()
    return [fields["exact"]?.objectValue ?? [:], fields].flatMap { part in
        [
            ("users", TeamMemberType.user), ("groups", .group), ("emails", .mail), ("remotes", .user),
            ("circles", .team),
        ].flatMap { kind, type in
            items(part[kind]).compactMap { item -> TeamCandidate? in
                guard let value = item["value"]?.objectValue, let id = value.string("shareWith"), !id.isEmpty,
                    seen.insert("\(kind)/\(id)").inserted
                else { return nil }
                let isRemote = kind == "remotes"
                let name =
                    [item.string(isRemote ? "name" : "label"), item.string("label")]
                    .compactMap { $0 }.first { !$0.isEmpty } ?? id
                let detail =
                    [
                        item.string("shareWithDescription"), item.string("shareWithDisplayNameUnique"),
                        type == .group || type == .team ? nil : id,
                    ].compactMap { $0 }.first { !$0.isEmpty && $0 != name }
                return TeamCandidate(
                    id: id, type: type, name: name, detail: detail, isRemote: isRemote,
                    isTrusted: value["isTrustedServer"] != .bool(false))
            }
        }
    }
}

func teamResourceItems(_ data: AnyJSON) -> [TeamResourceItem] {
    items(data.objectValue?["resources"]).compactMap { item in
        guard let provider = item["provider"]?.objectValue, let providerId = provider.string("id"),
            let id = item.string("id") ?? item.int("id").map(String.init)
        else { return nil }
        return TeamResourceItem(
            itemId: id, name: item.string("label") ?? id, url: item.string("url"), emoji: item.string("iconEmoji"),
            provider: providerId, providerName: provider.string("name") ?? providerId)
    }
}

/// `RelatedResource::cleanData` of nextcloud/related_resources.
func relatedItemsFound(_ data: AnyJSON) -> [RelatedItems.Item] {
    items(data).compactMap { item in
        guard let title = item.string("title"), !title.isEmpty else { return nil }
        let id = item.string("itemId") ?? item.int("itemId").map(String.init) ?? title
        return RelatedItems.Item(
            id: id, title: title, detail: item.string("tooltip").flatMap { $0.isEmpty ? nil : $0 },
            url: item.string("url").flatMap { $0.isEmpty ? nil : $0 })
    }
}
