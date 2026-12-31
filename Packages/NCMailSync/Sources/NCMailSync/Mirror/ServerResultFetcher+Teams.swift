// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
internal import NCMailCore
internal import NCMailNet
internal import NCMailStore

/// Teams (the Circles app) and "Shared items", the ADR-0067 way
/// ([ADR-0097](../../../../docs/decisions/0097-teams-are-mirrored-rows-and-online-commands.md)).
///
/// - The ``ServerResultKind/teams`` row is the gate *and* the refresh: it reads the
///   capabilities first and, without a `circles` entry, empties `team` and answers `empty`,
///   which is what keeps every Teams surface hidden. With one, it replaces `team` and
///   `teamMember` from `GET …/circles` and each `GET …/circles/{id}/members`.
/// - The other rows of a team, its resources and picture among them, are in
///   ServerResultFetcher+TeamRows.swift.
/// - ``run(_:)`` performs one ``TeamCommand`` online (ADR-0068's shape): the server validates
///   membership rules a queued replay could not fix hours later. On success the rows are
///   refreshed before the outcome returns, so the view that awaited it already sees the
///   change in the store.
/// - ``ServerResultKind/sharedItems`` filters the two files_sharing listings down to the user
///   shares between the login and one user.
extension ServerResultFetcher {
    /// Runs one team edit and, when it worked, refreshes the rows it changed. Offline the request
    /// fails like any other; nothing is queued.
    public func run(_ command: TeamCommand) async -> CommandOutcome {
        do {
            try await perform(command)
        } catch let error as MailError {
            MirrorLog.mirror.info(
                "team command \(command.name, privacy: .public) failed: \(error.description, privacy: .public)")
            return .failure(error)
        } catch {
            MirrorLog.mirror.info("team command \(command.name, privacy: .public) failed: transport")
            return .failure(.transport(error))
        }
        switch command {
        case .setPicture(let teamId, _), .removePicture(let teamId):
            await refreshNow(.teamPicture, key: teamId)
        case .make(_, let teamId):
            // A collective also changes the options of its team.
            await refreshNow(.teamResources, key: teamId)
            await refreshNow(.teams, key: ServerResultKind.teamsKey)
        default:
            await refreshNow(.teams, key: ServerResultKind.teamsKey)
        }
        return .success
    }

    /// A forced fetch, awaited. A fetch already in flight started before the edit and may have read the
    /// old state, so it is waited out first.
    private func refreshNow(_ kind: ServerResultKind, key: String) async {
        let id = "\(kind.rawValue)|\(key)"
        if let running = inFlight[id] { await running.value }
        request(kind: kind, key: key, force: true)
        await inFlight[id]?.value
    }

    private func perform(_ command: TeamCommand) async throws {
        switch command {
        case .create(let name, let isLocal):
            _ = try await client.post(
                .createTeam,
                body: ["name": AnyJSON.string(name), "personal": .bool(false), "local": .bool(isLocal)])
        case .rename(let teamId, let name):
            _ = try await client.put(.teamProperty(teamId: teamId, "name"), body: ["value": AnyJSON.string(name)])
        case .setDescription(let teamId, let description):
            _ = try await client.put(
                .teamProperty(teamId: teamId, "description"), body: ["value": AnyJSON.string(description)])
        case .setConfig(let teamId, let config):
            _ = try await client.put(.teamProperty(teamId: teamId, "config"), body: ["value": AnyJSON.int(config)])
        case .setSetting(let teamId, let setting, let value):
            _ = try await client.put(
                .teamSetting(teamId: teamId),
                body: ["setting": AnyJSON.string(setting.rawValue), "value": .string(value)])
        case .setPicture(let teamId, let jpeg):
            _ = try await client.upload(
                .setTeamPicture(teamId: teamId),
                multipart: MultipartForm(parts: [
                    .file(name: "file", filename: "picture.jpg", contentType: "image/jpeg", data: jpeg)
                ]))
        case .removePicture(let teamId):
            _ = try await client.delete(.removeTeamPicture(teamId: teamId))
        case .addMembers(let teamId, let members):
            _ = try await client.post(
                .addTeamMembers(teamId: teamId),
                body: [
                    "members": AnyJSON.array(
                        members.map { .object(["id": .string($0.id), "type": .int($0.type.rawValue)]) })
                ])
        case .setLevel(let teamId, let memberId, let level):
            // Verified live: the body key is `level`, not the `value` the other PUTs take.
            _ = try await client.put(
                .teamMemberLevel(teamId: teamId, memberId: memberId), body: ["level": AnyJSON.int(level.rawValue)])
        case .removeMember(let teamId, let memberId):
            _ = try await client.delete(.removeTeamMember(teamId: teamId, memberId: memberId))
        case .acceptMember(let teamId, let memberId):
            _ = try await client.put(.acceptTeamMember(teamId: teamId, memberId: memberId))
        case .join(let teamId):
            _ = try await client.put(.joinTeam(teamId: teamId))
        case .leave(let teamId):
            _ = try await client.put(.leaveTeam(teamId: teamId))
        case .delete(let teamId):
            _ = try await client.delete(.deleteTeam(teamId: teamId))
        case .make(let thing, let teamId):
            try await make(thing, for: teamId)
        }
    }

    /// Makes something and shares it with the team. When sharing fails, what was made goes away again:
    /// otherwise a second try finds the name taken by something nobody asked for (ADR-0281).
    private func make(_ thing: TeamResource, for teamId: String) async throws {
        switch thing {
        case .folder(let name):
            let user = try await currentUserId()
            _ = try await client.post(.folder(name, userId: user, .mkcol))
            do {
                _ = try await client.post(
                    .createShare,
                    body: [
                        "path": AnyJSON.string("/" + name), "shareType": .int(7), "shareWith": .string(teamId),
                        // All of them, as the web client gives a team.
                        "permissions": .int(31),
                    ])
            } catch {
                _ = try? await client.delete(.folder(name, userId: user, .delete))
                throw error
            }
        case .conversation(let name):
            let room = try await client.post(
                .createTalkRoom, body: ["roomName": AnyJSON.string(name), "roomType": .int(2)]
            ).data
            do {
                _ = try await client.post(
                    .addTalkParticipant(token: room.token), body: AddTalkParticipantRequest(teamId, source: .circles))
            } catch {
                _ = try? await client.delete(.deleteTalkRoom(token: room.token))
                throw error
            }
        case .collective(let teamName):
            // Shared by its name: the server ties it to the team that has it.
            _ = try await client.post(.createCollective, body: ["name": AnyJSON.string(teamName)])
        }
    }

    // MARK: - The teams row

    func refreshTeams(loginId: Int64) async throws -> ServerResultPayload {
        let capabilities = try await client.get(.capabilitiesJSON).data
        guard hasCirclesCapability(capabilities) else {
            try await store.replaceTeams([], loginId: loginId)
            return .empty
        }
        let circles = teamObjects(try await client.get(.teams).data)
        // One members request per team, all at once: a person is in a handful of teams, and
        // each request is a third of a second on the test server (measured), so serial
        // requests are what the user would wait for.
        let client = client
        let members = try await withThrowingTaskGroup(of: (String, [AnyJSON]).self) { group in
            // Anybody else is refused, and each refusal slows the server's next answers down.
            for id in circles.filter(isMember).compactMap({ $0.string("id") }) {
                group.addTask {
                    do {
                        guard case .array(let list) = try await client.get(.teamMembers(teamId: id)).data else {
                            return (id, [])
                        }
                        return (id, list)
                    } catch MailError.forbidden, MailError.notFound {
                        // Removed from it, or it was deleted, since the list was read.
                        return (id, [])
                    }
                }
            }
            var members: [String: [AnyJSON]] = [:]
            for try await (id, list) in group { members[id] = list }
            return members
        }
        let fetchedAt = now()
        let rows = try await store.replaceTeams(
            try circles.compactMap { circle in
                guard let id = circle.string("id") else { return nil }
                return TeamRecord(
                    loginId: loginId,
                    remoteId: id,
                    displayName: circle.string("displayName") ?? circle.string("name") ?? id,
                    rawJSON: try MirrorMapping.jsonText(AnyJSON.object(withoutSecrets(circle))),
                    fetchedAt: fetchedAt
                )
            },
            loginId: loginId
        )
        for row in rows {
            guard let teamId = row.id else { continue }
            try await store.replaceTeamMembers(
                try teamMemberRecords(members[row.remoteId] ?? [], teamId: teamId), teamId: teamId)
        }
        return .ready(.object(["count": .int(rows.count)]))
    }

    // MARK: - Shared items

    func sharedItems(with userId: String) async throws -> ServerResultPayload {
        guard !userId.isEmpty else { throw ServerResultError.unknownKey }
        let mine = try await client.get(.shares(sharedWithMe: false)).data
        let withMe = try await client.get(.shares(sharedWithMe: true)).data
        let items = sharedItemsPayload(mine: mine, withMe: withMe, userId: userId)
        return items.isEmpty ? .empty : .ready(.array(items))
    }
}

/// One team edit. Team and member ids are the server's strings (Circles has no integer ids).
public enum TeamCommand: Sendable, Equatable {
    /// - Parameter isLocal: not shared with the other servers of a global scale; refused elsewhere.
    case create(name: String, isLocal: Bool = false)
    case rename(teamId: String, name: String)
    case setDescription(teamId: String, description: String)
    /// The whole `config` bit field (``TeamConfig``), as the web client sends it.
    case setConfig(teamId: String, config: Int)
    case setSetting(teamId: String, TeamSetting, value: String)
    case setPicture(teamId: String, jpeg: Data)
    case removePicture(teamId: String)
    /// All of them in one request. The server leaves out who it cannot add and still says yes, so
    /// afterwards the team's rows tell who is in.
    case addMembers(teamId: String, [TeamCandidate])
    case setLevel(teamId: String, memberId: String, level: TeamMemberLevel)
    case removeMember(teamId: String, memberId: String)
    /// Confirms a join request (a member at level 0, status `Requesting`). Rejecting one is
    /// ``removeMember(teamId:memberId:)``, as in web Contacts.
    case acceptMember(teamId: String, memberId: String)
    /// Joins an open team, asks to join one whose moderators decide, or accepts an invitation.
    case join(teamId: String)
    /// Also takes a request to join back.
    case leave(teamId: String)
    case delete(teamId: String)
    /// Makes something new that belongs to the team.
    case make(TeamResource, teamId: String)

    /// For the log: the case, never an id or a name.
    var name: String {
        switch self {
        case .create: "create"
        case .rename: "rename"
        case .setDescription: "setDescription"
        case .setConfig: "setConfig"
        case .setSetting: "setSetting"
        case .setPicture: "setPicture"
        case .removePicture: "removePicture"
        case .addMembers: "addMembers"
        case .setLevel: "setLevel"
        case .removeMember: "removeMember"
        case .acceptMember: "acceptMember"
        case .join: "join"
        case .leave: "leave"
        case .delete: "delete"
        case .make(.folder, _): "makeFolder"
        case .make(.conversation, _): "makeConversation"
        case .make(.collective, _): "makeCollective"
        }
    }
}

/// What a team can be given. A calendar is not here: it goes through `CalendarWriter` and
/// `CalendarManager` like every other calendar.
public enum TeamResource: Sendable, Equatable {
    /// At the top of the user's files.
    case folder(name: String)
    case conversation(name: String)
    case collective(teamName: String)
}

/// The Circles settings about passwords of files shared with a team.
public enum TeamSetting: String, Sendable {
    /// `true` or `false`.
    case enforcePassword = "enforce_password"
    /// One password for all of them: `true` or `false`.
    case onePassword = "password_single_enabled"
    case password = "password_single"
}

/// Circles' member types (`Member::TYPE_*`), the values web Contacts sends.
public enum TeamMemberType: Int, Sendable, Codable, CaseIterable {
    case user = 1
    case group = 2
    case mail = 4
    case contact = 8
    case team = 16
}

/// Circles' member levels (`Member::LEVEL_*`).
public enum TeamMemberLevel: Int, Sendable, CaseIterable, Comparable {
    case member = 1
    case moderator = 4
    case admin = 8
    case owner = 9

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Circles' `config` bits that web Contacts offers in a team's settings, plus the ones that
/// decide whether a team is editable at all.
public struct TeamConfig: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let personal = TeamConfig(rawValue: 2)
    /// Managed by an app or the server, not the Teams UI; web Contacts does not edit it.
    public static let system = TeamConfig(rawValue: 4)
    public static let visible = TeamConfig(rawValue: 8)
    public static let open = TeamConfig(rawValue: 16)
    public static let invite = TeamConfig(rawValue: 32)
    public static let request = TeamConfig(rawValue: 64)
    public static let friend = TeamConfig(rawValue: 128)
    public static let root = TeamConfig(rawValue: 8192)
    public static let federated = TeamConfig(rawValue: 32768)
}

/// Whether `GET /ocs/v2.php/cloud/capabilities` (the OCS `data`) names the Circles app.
func hasCirclesCapability(_ data: AnyJSON) -> Bool {
    guard case .object(let capabilities)? = data.objectValue?["capabilities"] else { return false }
    return capabilities["circles"] != nil
}

/// The circles list's objects, each id once. A real server never repeats an id; a scrubbed
/// fixture does, and one duplicate must not fail the whole refresh on `UNIQUE(loginId,
/// remoteId)`.
func teamObjects(_ data: AnyJSON) -> [[String: AnyJSON]] {
    guard case .array(let items) = data else { return [] }
    var seen: Set<String> = []
    return items.compactMap { item in
        guard case .object(let fields) = item, let id = fields.string("id"), seen.insert(id).inserted else {
            return nil
        }
        return fields
    }
}

/// The login is in the team. A request or an invitation is level 0, and a team that is only visible has
/// no initiator.
private func isMember(_ circle: [String: AnyJSON]) -> Bool {
    (circle["initiator"]?.objectValue?.int("level") ?? 0) > 0
}

/// The settings carry the password of the team's shares, hashed or on old servers plain, and the
/// invitation code lets anybody in. This Mac needs neither, only whether there is a password.
func withoutSecrets(_ circle: [String: AnyJSON]) -> [String: AnyJSON] {
    var circle = circle
    circle["invitationCode"] = nil
    if var settings = circle["settings"]?.objectValue, let password = settings["password_single"] {
        settings["password_single"] = nil
        settings["hasPassword"] = .bool(password.stringValue?.isEmpty == false)
        circle["settings"] = .object(settings)
    }
    return circle
}

/// `teamMember` rows for one team. `userId` holds `"<source>:<id>"` — the member's kind
/// (``TeamMemberType``, from `basedOn.source`, which says "group" where `userType` says
/// "team") and its user id, group id, address or team name — because a user and a group can
/// share a name inside one team. A user of another server has it appended. The Circles member id the edit routes need stays in
/// `rawJSON`.
func teamMemberRecords(_ members: [AnyJSON], teamId: Int64) throws -> [TeamMemberRecord] {
    var seen: Set<String> = []
    return try members.compactMap { member in
        guard case .object(let fields) = member, let userId = fields.string("userId") else { return nil }
        let source = fields["basedOn"]?.objectValue?.int("source") ?? fields.int("userType") ?? 0
        var key = "\(source):\(userId)"
        if fields["local"] == .bool(false), let instance = fields.string("instance") { key += "@" + instance }
        guard seen.insert(key).inserted else { return nil }
        return TeamMemberRecord(
            teamId: teamId,
            userId: key,
            displayName: fields.string("displayName"),
            email: source == TeamMemberType.mail.rawValue ? userId : nil,
            rawJSON: try MirrorMapping.jsonText(AnyJSON.object(fields))
        )
    }
}

/// The user shares between the login and `userId`, newest first: what the login shared with
/// them (`share_with`) and what they shared with the login (`uid_owner`).
func sharedItemsPayload(mine: AnyJSON, withMe: AnyJSON, userId: String) -> [AnyJSON] {
    func items(_ list: AnyJSON, direction: String, match: String, pathKey: String) -> [(Int, AnyJSON)] {
        guard case .array(let shares) = list else { return [] }
        return shares.compactMap { share in
            guard case .object(let fields) = share, fields.int("share_type") == 0,
                fields.string(match) == userId, let path = fields.string(pathKey) ?? fields.string("path")
            else { return nil }
            let time = fields.int("stime") ?? 0
            let name = path.split(separator: "/").last.map(String.init) ?? path
            return (
                time,
                .object([
                    "id": fields["id"].flatMap(\.stringValue).map(AnyJSON.string) ?? .null,
                    "name": .string(name),
                    "path": .string(path),
                    "itemType": fields.string("item_type").map(AnyJSON.string) ?? .null,
                    "mimeType": fields.string("mimetype").map(AnyJSON.string) ?? .null,
                    "fileId": fields.int("file_source").map(AnyJSON.int) ?? .null,
                    "time": .int(time),
                    "direction": .string(direction),
                ])
            )
        }
    }
    let all =
        items(mine, direction: "outgoing", match: "share_with", pathKey: "path")
        + items(withMe, direction: "incoming", match: "uid_owner", pathKey: "file_target")
    return all.sorted { $0.0 > $1.0 }.map(\.1)
}
