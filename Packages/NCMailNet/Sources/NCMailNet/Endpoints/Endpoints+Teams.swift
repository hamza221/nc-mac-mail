// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore

// Teams (the Circles app), what belongs to a team, and the groups an administrator manages. All but the
// Talk and `related_resources` routes were tried on Nextcloud 36; docs/reference/api-payloads.md has the
// answers.

private let teamsRoot = "ocs/v2.php/apps/circles/circles"

extension Endpoint where Response == OCSResponse<AnyJSON> {
    private static func team(
        _ name: String, _ method: Method, _ path: String = "", query: [URLQueryItem] = []
    ) -> Endpoint<OCSResponse<AnyJSON>> {
        Endpoint(
            name: name, method: method, base: .server, encodedPath: teamsRoot + path, query: query,
            isRetryable: method == .get)
    }

    private static func ocs(
        _ name: String, _ path: String, query: [URLQueryItem] = []
    ) -> Endpoint<OCSResponse<AnyJSON>> {
        Endpoint(
            name: name, method: .get, base: .server, encodedPath: "ocs/v2.php/" + path, query: query, isRetryable: true)
    }

    /// The capabilities as JSON: `Capabilities` names only the entries Mail reads, and the
    /// gate needs to know whether `circles` is there at all.
    public static var capabilitiesJSON: Endpoint<OCSResponse<AnyJSON>> { ocs("capabilities", "cloud/capabilities") }

    /// The teams the login belongs to, asked to join or was invited to, and those visible to everyone.
    public static var teams: Endpoint<OCSResponse<AnyJSON>> { team("teams", .get) }

    /// Only for a member: anybody else gets a 403 that also counts as an attack, and slows down the
    /// next requests from this address.
    public static func teamMembers(teamId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        team("teams.members", .get, "/\(escape(teamId))/members")
    }

    /// `{name, personal, local}`.
    public static var createTeam: Endpoint<OCSResponse<AnyJSON>> { team("teams.create", .post) }

    /// `{name|description|config}` with `{value}`.
    public static func teamProperty(teamId: String, _ property: String) -> Endpoint<OCSResponse<AnyJSON>> {
        team("teams.\(property)", .put, "/\(escape(teamId))/\(property)")
    }

    /// `{setting, value}`. The answer has the settings, a password's hash among them.
    public static func teamSetting(teamId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        team("teams.setting", .put, "/\(escape(teamId))/setting")
    }

    /// `{members: [{id, type}]}`. Answers with those it added, and leaves out the rest without a word.
    public static func addTeamMembers(teamId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        team("teams.addMembers", .post, "/\(escape(teamId))/members/multi")
    }

    /// `{level}`.
    public static func teamMemberLevel(teamId: String, memberId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        team("teams.level", .put, "/\(escape(teamId))/members/\(escape(memberId))/level")
    }

    public static func removeTeamMember(teamId: String, memberId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        team("teams.removeMember", .delete, "/\(escape(teamId))/members/\(escape(memberId))")
    }

    /// Accepts a join request.
    public static func acceptTeamMember(teamId: String, memberId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        team("teams.acceptMember", .put, "/\(escape(teamId))/members/\(escape(memberId))")
    }

    /// Joins, asks to join, or accepts an invitation: the team's options and the login's state decide.
    public static func joinTeam(teamId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        team("teams.join", .put, "/\(escape(teamId))/join")
    }

    /// Leaves, or takes a request to join back.
    public static func leaveTeam(teamId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        team("teams.leave", .put, "/\(escape(teamId))/leave")
    }

    public static func deleteTeam(teamId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        team("teams.delete", .delete, "/\(escape(teamId))")
    }

    /// Multipart, field `file`, a JPEG or PNG.
    public static func setTeamPicture(teamId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        team("teams.setPicture", .post, "/\(escape(teamId))/avatar")
    }

    public static func removeTeamPicture(teamId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        team("teams.removePicture", .delete, "/\(escape(teamId))/avatar")
    }

    // MARK: - What belongs to a team

    /// The answer for a team that does not exist is an empty list.
    public static func teamResources(teamId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        ocs("teams.resources", "teams/\(escape(teamId))/resources")
    }

    /// `{name}`. With the name of a team the login administers, the collective is that team's.
    public static var createCollective: Endpoint<OCSResponse<AnyJSON>> {
        Endpoint(
            name: "createCollective", method: .post, base: .server,
            encodedPath: "ocs/v2.php/apps/collectives/api/v1.0/collectives", isRetryable: false)
    }

    /// `{path, shareType, shareWith, permissions}`.
    public static var createShare: Endpoint<OCSResponse<AnyJSON>> {
        Endpoint(
            name: "createShare", method: .post, base: .server,
            encodedPath: "ocs/v2.php/apps/files_sharing/api/v1/shares", isRetryable: false)
    }

    // MARK: - Who can be a member

    /// Users, groups, email addresses, users of other servers, teams.
    private static var memberTypes: [URLQueryItem] {
        ["0", "1", "4", "6", "7"].map { URLQueryItem(name: "shareType[]", value: $0) }
    }

    /// People the login shared with lately.
    public static var recommendedSharees: Endpoint<OCSResponse<AnyJSON>> {
        ocs(
            "sharees.recommended", "apps/files_sharing/api/v1/sharees_recommended",
            query: [URLQueryItem(name: "itemType", value: "contacts")] + memberTypes)
    }

    /// `lookup` would ask Nextcloud's public directory about every letter typed.
    public static func teamSharees(search: String) -> Endpoint<OCSResponse<AnyJSON>> {
        ocs(
            "sharees.team", "apps/files_sharing/api/v1/sharees",
            query: [
                URLQueryItem(name: "itemType", value: "teams"), URLQueryItem(name: "search", value: search),
                URLQueryItem(name: "perPage", value: "25"), URLQueryItem(name: "lookup", value: "false"),
            ] + memberTypes)
    }

    // MARK: - Groups

    /// Who the login is. The login name can be an email address, which other routes do not take.
    public static var currentUser: Endpoint<OCSResponse<AnyJSON>> { ocs("currentUser", "cloud/user") }

    public static func userGroups(userId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        ocs("userGroups", "cloud/users/\(escape(userId))/groups/details")
    }

    /// The server decodes the name twice, so it is escaped twice. That also gets a slash past the web
    /// server.
    public static func groupMembers(groupId: String) -> Endpoint<OCSResponse<AnyJSON>> {
        ocs("groupMembers", "cloud/groups/\(escape(escape(groupId)))/users")
    }

    // MARK: - Shared with a user

    /// The login's own shares, or with `shared_with_me=true` the ones it received.
    public static func shares(sharedWithMe: Bool) -> Endpoint<OCSResponse<AnyJSON>> {
        ocs(
            sharedWithMe ? "shares.withMe" : "shares.mine", "apps/files_sharing/api/v1/shares",
            query: sharedWithMe ? [URLQueryItem(name: "shared_with_me", value: "true")] : [])
    }

    /// What one kind of app shares between exactly the login and `userId`: conversations, calendars and
    /// boards. Without the app the route is not there, which is a 404. The app as released answers with an
    /// empty list for every user (6.0.0 on Nextcloud 35 and the one on 31): it looks for an app called
    /// `account` first. The recordings are from a server without that line.
    ///
    /// - Parameter type: `talk`, `calendar`, `deck`.
    public static func relatedItems(userId: String, type: String) -> Endpoint<OCSResponse<AnyJSON>> {
        ocs(
            "relatedItems", "apps/related_resources/related/account",
            query: [
                URLQueryItem(name: "itemId", value: userId), URLQueryItem(name: "resourceType", value: type),
                URLQueryItem(name: "limit", value: "5"),
            ])
    }
}

extension Endpoint where Response == Data {
    /// 404 when the team has none.
    public static func teamPicture(teamId: String) -> Endpoint<Data> {
        Endpoint(
            name: "teams.picture", method: .get, base: .server, encodedPath: teamsRoot + "/\(escape(teamId))/avatar",
            isRetryable: true)
    }
}

extension Endpoint where Response == EmptyResponse {
    /// Makes a folder at the top of a user's files, or takes it away. 405 when something has the name.
    public static func folder(_ name: String, userId: String, _ method: Method) -> Endpoint<EmptyResponse> {
        Endpoint(
            name: method == .delete ? "deleteFolder" : "createFolder", method: method, base: .server,
            encodedPath: "remote.php/dav/files/\(escape(userId))/\(escape(name))", isRetryable: false)
    }

    /// Not recorded, like the other Talk routes.
    public static func deleteTalkRoom(token: String) -> Endpoint<EmptyResponse> {
        Endpoint(
            name: "deleteTalkRoom", method: .delete, base: .server,
            encodedPath: "ocs/v2.php/apps/spreed/api/v4/room/\(escape(token))", isRetryable: false)
    }
}
