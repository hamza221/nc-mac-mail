// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync

/// Whether the Teams surfaces show at all (ADR-0097): only when the login's `teams` row is
/// `ready`. No row yet, `empty` (the server has no Circles app) and a failure with no earlier
/// answer all hide them — "nothing shows" is the default, not something a server must earn.
nonisolated enum TeamsGate {
    static func isAvailable(_ row: ServerResultRecord?) -> Bool {
        guard let row, let payload = try? ServerResultPayload(payloadJSON: row.payloadJSON) else { return false }
        return payload.isReady
    }
}

/// One team, read out of `team.rawJSON` (the Circles object as the server sent it).
nonisolated struct TeamSummary: Sendable, Equatable, Identifiable {
    let remoteId: String
    let name: String
    let description: String
    let config: TeamConfig
    /// Everybody once, the members of nested teams and groups included.
    let memberCount: Int
    /// The login's own level in the team (the circle's `initiator`); 0 when it is not in it.
    let myLevel: Int
    let standing: Standing
    /// The login's `singleId`, which a member row carries too: how "this row is me" is told.
    let mySingleId: String?
    let ownerName: String?
    /// The server's page of the team: an address, or before Nextcloud 36 only a path.
    let page: String?
    /// Files shared with the team need a password.
    let enforcesPassword: Bool
    /// All of them have the same one.
    let usesOnePassword: Bool
    /// One was set. What it is stays on the server.
    let hasPassword: Bool
    /// What the Collectives app knows the team by.
    let collectiveName: String
    let members: [TeamMemberSummary]

    var id: String { remoteId }

    /// How the login relates to the team.
    enum Standing: Sendable, Equatable {
        case member
        /// Waits for a moderator.
        case requesting
        case invited
        /// The team is visible to everyone, and the login has nothing to do with it.
        case outside
    }

    init(record: TeamRecord, members: [TeamMemberRecord]) {
        let raw = (try? JSONDecoder().decode(RawTeam.self, from: Data(record.rawJSON.utf8))) ?? RawTeam()
        remoteId = record.remoteId
        name = record.displayName
        description = raw.description ?? ""
        config = TeamConfig(rawValue: raw.config ?? 0)
        memberCount = raw.populationInherited ?? raw.population ?? members.count
        myLevel = raw.initiator?.level ?? 0
        standing =
            switch (myLevel, raw.initiator?.status) {
            case (1..., _): .member
            case (_, "Requesting"): .requesting
            case (_, "Invited"): .invited
            default: .outside
            }
        mySingleId = raw.initiator?.singleId
        ownerName = raw.owner?.displayName
        page = raw.url
        // An empty PHP array where there are none.
        let settings = raw.settings?.objectValue ?? [:]
        func isOn(_ setting: TeamSetting) -> Bool { ["1", "true"].contains(settings[setting.rawValue]?.stringValue) }
        enforcesPassword = isOn(.enforcePassword)
        usesOnePassword = isOn(.onePassword)
        hasPassword = settings["hasPassword"] == .bool(true)
        collectiveName = raw.sanitizedName.flatMap { $0.isEmpty ? nil : $0 } ?? record.displayName
        self.members = members.compactMap(TeamMemberSummary.init(record:)).sorted(by: TeamMemberSummary.precedes)
    }

    func webURL(server: URL?) -> URL? { WebAddress.url(page, on: server) }

    /// The web client's order: the login's own teams, highest level first, then the others.
    static func precedes(_ lhs: TeamSummary, _ rhs: TeamSummary) -> Bool {
        if lhs.myLevel != rhs.myLevel { return lhs.myLevel > rhs.myLevel }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    // The rules below are web Contacts' (`Circle` model, `MemberListItem.vue`), kept as they
    // are so a person sees the same buttons in both clients; the server enforces them anyway.

    var isOwner: Bool { myLevel == TeamMemberLevel.owner.rawValue }
    /// Rename, description and options: the owner or an admin, never on a personal team.
    var canEditSettings: Bool {
        (isOwner || myLevel == TeamMemberLevel.admin.rawValue) && !config.contains(.personal)
    }
    /// Add and remove members: moderators and up, or anyone when members may invite.
    var canManageMembers: Bool {
        myLevel >= TeamMemberLevel.moderator.rawValue || (isMember && config.contains(.friend))
    }
    var isMember: Bool { standing == .member }
    /// Whether **Request to join** can do something. Somebody who is not in the team is not told whether
    /// a moderator has to agree.
    var canJoin: Bool { standing == .invited || (standing == .outside && config.contains(.open)) }
    var canDelete: Bool { isOwner }
    /// The owner cannot leave; ownership has to move first.
    var canLeave: Bool { myLevel > 0 && !isOwner }

    func isSelf(_ member: TeamMemberSummary) -> Bool {
        mySingleId != nil && member.singleId == mySingleId
    }

    /// The levels the login may move a member to: below its own; an admin may also make
    /// admins; the owner may hand over ownership. Never the member's current level.
    func availableLevels(for member: TeamMemberSummary) -> [TeamMemberLevel] {
        var levels = TeamMemberLevel.allCases.filter { $0.rawValue < myLevel }
        if myLevel == TeamMemberLevel.admin.rawValue { levels.append(.admin) }
        if isOwner { levels.append(.owner) }
        return levels.filter { $0.rawValue != member.levelValue }
    }

    func canChangeLevel(of member: TeamMemberSummary) -> Bool {
        member.levelValue > 0 && !availableLevels(for: member).isEmpty && myLevel >= member.levelValue
            && canManageMembers && !(isOwner && isSelf(member))
    }

    func canRemove(_ member: TeamMemberSummary) -> Bool {
        canManageMembers && member.levelValue <= myLevel && !isSelf(member)
    }

    /// A join request a moderator can answer.
    func canAccept(_ member: TeamMemberSummary) -> Bool {
        member.isRequesting && canManageMembers
    }

    /// Web Contacts' team options, grouped and worded as its `PUBLIC_CIRCLE_CONFIG`.
    static let optionGroups: [(title: String, options: [(TeamConfig, String)])] = [
        (
            String(localized: "Invites"),
            [
                (.open, String(localized: "Anyone can request membership")),
                (.invite, String(localized: "Members need to accept invitation")),
                (
                    .request,
                    String(
                        localized:
                            "Memberships must be confirmed/accepted by a Moderator (requires \"Anyone can request membership\")"
                    )
                ),
                (.friend, String(localized: "Members can also invite")),
            ]
        ),
        (
            String(localized: "Membership"),
            [(.root, String(localized: "Prevent teams from being a member of another team"))]
        ),
        (String(localized: "Federation"), [(.federated, String(localized: "Allow federated members"))]),
        (String(localized: "Privacy"), [(.visible, String(localized: "Visible to everyone"))]),
    ]

    private struct RawTeam: Decodable {
        var description: String?
        var config: Int?
        var population: Int?
        var populationInherited: Int?
        var initiator: RawMember?
        var owner: RawMember?
        var url: String?
        var sanitizedName: String?
        var settings: AnyJSON?
    }

    struct RawMember: Decodable {
        var level: Int?
        var displayName: String?
        var singleId: String?
        var status: String?
    }
}

/// An address a server or a card names, for the browser. Nothing but the web is opened.
nonisolated enum WebAddress {
    static func url(_ address: String?, on server: URL?) -> URL? {
        guard let address, !address.isEmpty, let url = URL(string: address, relativeTo: server)?.absoluteURL,
            ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil
        else { return nil }
        return url
    }
}

/// One member, read out of `teamMember.rawJSON`.
nonisolated struct TeamMemberSummary: Sendable, Equatable, Identifiable {
    /// The Circles member id the level and removal routes take.
    let memberId: String
    /// The user id, address, or the name of a group or team.
    let userId: String
    /// The id behind a group's name.
    let groupId: String?
    /// Where a user of another server is.
    let instance: String?
    let kind: TeamMemberType
    /// The raw level: 0 for a join request or an invitation not yet accepted.
    let levelValue: Int
    let singleId: String?
    let displayName: String
    /// `Member`, `Invited`, `Requesting`.
    let status: String

    var id: String { memberId }

    init?(record: TeamMemberRecord) {
        guard let raw = try? JSONDecoder().decode(RawMember.self, from: Data(record.rawJSON.utf8)), let id = raw.id
        else { return nil }
        memberId = id
        userId = raw.userId ?? ""
        kind = TeamMemberType(rawValue: raw.basedOn?.source ?? raw.userType ?? 1) ?? .user
        groupId = raw.basedOn?.name.flatMap { $0.hasPrefix("group:") ? String($0.dropFirst(6)) : nil }
        instance = raw.local == false ? raw.instance : nil
        levelValue = raw.level ?? 1
        singleId = raw.singleId
        displayName = record.displayName ?? raw.displayName ?? userId
        status = raw.status ?? "Member"
    }

    /// Whether adding `candidate` would add this member.
    func isSame(as candidate: TeamCandidate) -> Bool {
        guard kind == candidate.type else { return false }
        switch kind {
        case .user: return (instance.map { "\(userId)@\($0)" } ?? userId) == candidate.id
        case .group: return (groupId ?? userId) == candidate.id
        case .team: return singleId == candidate.id
        // The server keeps addresses in lower case.
        case .mail: return userId.caseInsensitiveCompare(candidate.id) == .orderedSame
        case .contact: return false
        }
    }

    var level: TeamMemberLevel? { TeamMemberLevel(rawValue: levelValue) }
    var isRequesting: Bool { status == "Requesting" }
    var isInvited: Bool { status == "Invited" }

    /// "Owner", "Moderator", … or the pending state.
    var levelTitle: String {
        if isRequesting { return String(localized: "Requesting to join") }
        if isInvited { return String(localized: "Invited") }
        return level?.title ?? String(localized: "Member")
    }

    var kindTitle: String {
        switch kind {
        case .user: String(localized: "User")
        case .group: String(localized: "Group")
        case .mail: String(localized: "Email")
        case .contact: String(localized: "Contact")
        case .team: String(localized: "Team")
        }
    }

    /// Owner first, then by level, then by name.
    static func precedes(_ lhs: TeamMemberSummary, _ rhs: TeamMemberSummary) -> Bool {
        if lhs.levelValue != rhs.levelValue { return lhs.levelValue > rhs.levelValue }
        return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
    }

    private struct RawMember: Decodable {
        var id: String?
        var userId: String?
        var userType: Int?
        var level: Int?
        var singleId: String?
        var status: String?
        var displayName: String?
        var instance: String?
        var local: Bool?
        var basedOn: Source?
        struct Source: Decodable {
            var source: Int?
            var name: String?
        }
    }
}

extension TeamMemberLevel {
    nonisolated var title: String {
        switch self {
        case .member: String(localized: "Member")
        case .moderator: String(localized: "Moderator")
        case .admin: String(localized: "Admin")
        case .owner: String(localized: "Owner")
        }
    }
}

/// Which of the people the server found can be chosen for a team.
nonisolated enum TeamCandidates {
    /// Not who is in the team already, and users of other servers only as the team and the
    /// administrator allow. The server accepts an untrusted one and nothing works afterwards.
    static func offered(_ found: [TeamCandidate], for team: TeamSummary) -> [TeamCandidate] {
        found.filter { candidate in
            if candidate.isRemote, !(team.config.contains(.federated) && candidate.isTrusted) { return false }
            if candidate.type == .team, candidate.id == team.remoteId { return false }
            return !team.members.contains { $0.isSame(as: candidate) }
        }
    }

    /// Who was chosen and is not in the team after all: the server leaves them out without a word.
    static func missing(_ chosen: [TeamCandidate], in team: TeamSummary) -> [TeamCandidate] {
        chosen.filter { candidate in !team.members.contains { $0.isSame(as: candidate) } }
    }
}

extension TeamCandidate {
    nonisolated var kindTitle: String {
        if isRemote { return String(localized: "User of another server") }
        return switch type {
        case .user: String(localized: "User")
        case .group: String(localized: "Group")
        case .mail: String(localized: "Email")
        case .contact: String(localized: "Contact")
        case .team: String(localized: "Team")
        }
    }
}

/// One "Shared items" entry, from the `sharedItems` row.
nonisolated struct SharedItem: Sendable, Equatable, Identifiable {
    let id: String
    let name: String
    let path: String
    let isFolder: Bool
    let mimeType: String?
    let fileId: Int?
    let date: Date
    let isIncoming: Bool

    static func items(_ row: ServerResultRecord?) -> [SharedItem]? {
        guard let row, let payload = try? ServerResultPayload(payloadJSON: row.payloadJSON) else { return nil }
        switch payload {
        case .empty: return []
        case .failed: return nil
        case .ready(let data):
            guard case .array(let entries) = data else { return [] }
            return entries.compactMap { entry in
                guard let fields = entry.objectValue, case .string(let name)? = fields["name"] else { return nil }
                let id = fields["id"]?.stringValue ?? name
                let time: Int = if case .int(let value)? = fields["time"] { value } else { 0 }
                return SharedItem(
                    id: id,
                    name: name,
                    path: fields["path"]?.stringValue ?? name,
                    isFolder: fields["itemType"]?.stringValue == "folder",
                    mimeType: fields["mimeType"]?.stringValue,
                    fileId: { if case .int(let value)? = fields["fileId"] { value } else { nil } }(),
                    date: Date(timeIntervalSince1970: TimeInterval(time)),
                    isIncoming: fields["direction"]?.stringValue == "incoming"
                )
            }
        }
    }

    /// The file in the web Files app (`/index.php/f/{fileId}`), the link web Contacts' panel
    /// opens.
    func webURL(server: URL) -> URL? {
        fileId.map { server.appending(path: "index.php/f/\($0)") }
    }
}

/// Which cards "Shared items" applies to: the system address book's, whose UID is the user
/// id (verified live: `UID:alice` in `z-server-generated--system`), and never the login's own.
nonisolated enum SharedItemsScope {
    static func userId(of record: ContactRecord, book: AddressBookRecord?, loginName: String) -> String? {
        guard let book, isSystemAddressBook(book), let uid = record.uid, !uid.isEmpty,
            uid.caseInsensitiveCompare(loginName) != .orderedSame
        else { return nil }
        return uid
    }

    static func isSystemAddressBook(_ book: AddressBookRecord) -> Bool {
        book.url.hasSuffix("/z-server-generated--system/") || book.url.hasSuffix("/z-server-generated--system")
    }
}
