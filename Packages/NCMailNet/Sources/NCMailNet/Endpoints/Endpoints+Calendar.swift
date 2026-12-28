// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore

// The Calendar app, Talk, and what a server says about itself. Everything else the calendar
// does is DAV, in `DAV/`.
//
// The Calendar app limits some routes per user and answers a bare 429, so those endpoints
// carry their window (ADR-0175). The windows are the `UserRateLimit` attributes of its
// controllers at 6.8.0-dev.1.

// MARK: - Server snapshot

extension Endpoint where Response == OCSResponse<ServerCapabilities> {
    public static var serverCapabilities: Endpoint<OCSResponse<ServerCapabilities>> {
        Endpoint(
            name: "serverCapabilities",
            method: .get,
            base: .server,
            encodedPath: "ocs/v2.php/cloud/capabilities",
            isRetryable: true
        )
    }
}

extension Endpoint where Response == OCSResponse<[NavigationApp]> {
    public static var userApps: Endpoint<OCSResponse<[NavigationApp]>> {
        Endpoint(
            name: "userApps",
            method: .get,
            base: .server,
            encodedPath: "ocs/v2.php/core/navigation/apps",
            isRetryable: true
        )
    }
}

extension MailClient {
    /// Both answers ``ServerFeature`` needs, asked at the same time. Throws when either fails,
    /// so a caller never holds half a snapshot and has nothing to overwrite the last one with.
    public func serverSnapshot(checkedAt: Date = .now) async throws -> ServerSnapshot {
        async let capabilities = get(.serverCapabilities)
        async let apps = get(.userApps)
        let (server, navigation) = try await (capabilities.data, apps.data)
        return ServerSnapshot(
            version: server.version,
            apps: Set(navigation.map(\.app)),
            capabilities: server.capabilities,
            checkedAt: checkedAt
        )
    }
}

// MARK: - Appointments

private let calendarApp = "index.php/apps/calendar/v1/"

extension Endpoint where Response == JSONEnvelope<[AppointmentConfig]> {
    public static var appointmentConfigs: Endpoint<JSONEnvelope<[AppointmentConfig]>> {
        Endpoint(
            name: "appointmentConfigs",
            method: .get,
            base: .server,
            encodedPath: calendarApp + "appointment_configs",
            isRetryable: true
        )
    }
}

extension Endpoint where Response == JSONEnvelope<AppointmentConfig> {
    /// POST ``AppointmentSettings``. Ten in twenty minutes.
    public static var createAppointmentConfig: Endpoint<JSONEnvelope<AppointmentConfig>> {
        Endpoint(
            name: "createAppointmentConfig",
            method: .post,
            base: .server,
            encodedPath: calendarApp + "appointment_configs",
            isRetryable: false,
            rateLimitWindow: .seconds(1200)
        )
    }

    /// PUT the whole ``AppointmentSettings``: what is left out goes back to its default.
    public static func updateAppointmentConfig(id: Int) -> Endpoint<JSONEnvelope<AppointmentConfig>> {
        Endpoint(
            name: "updateAppointmentConfig",
            method: .put,
            base: .server,
            encodedPath: calendarApp + "appointment_configs/\(id)",
            isRetryable: false
        )
    }
}

extension Endpoint where Response == EmptyResponse {
    /// Existing bookings go with it.
    public static func deleteAppointmentConfig(id: Int) -> Endpoint<EmptyResponse> {
        Endpoint(
            name: "deleteAppointmentConfig",
            method: .delete,
            base: .server,
            encodedPath: calendarApp + "appointment_configs/\(id)",
            isRetryable: false
        )
    }
}

// MARK: - Attendees

extension Endpoint where Response == [TeamAttendee] {
    /// The members of a team who have an account here, with the addresses the Teams app does not
    /// tell. Empty for a team the login may not see.
    public static func teamAttendees(teamId: String) -> Endpoint<[TeamAttendee]> {
        Endpoint(
            name: "teamAttendees",
            method: .get,
            base: .server,
            encodedPath: calendarApp + "circles/getmembers",
            query: [URLQueryItem(name: "circleId", value: teamId)],
            isRetryable: true
        )
    }
}

extension Endpoint where Response == OCSResponse<PersonAbsence> {
    /// The absence a user has set, past, present or to come. 404 when there is none.
    public static func absence(userId: String) -> Endpoint<OCSResponse<PersonAbsence>> {
        Endpoint(
            name: "absence",
            method: .get,
            base: .server,
            encodedPath: "ocs/v2.php/apps/dav/api/v1/outOfOffice/\(escape(userId))",
            isRetryable: true
        )
    }
}

extension Endpoint where Response == OCSResponse<ServerUserDetails> {
    /// What the login may know about a user: everything for an administrator, and nothing, which is
    /// an error, for most others.
    public static func serverUser(id: String) -> Endpoint<OCSResponse<ServerUserDetails>> {
        Endpoint(
            name: "serverUser",
            method: .get,
            base: .server,
            encodedPath: "ocs/v2.php/cloud/users/\(escape(id))",
            isRetryable: true
        )
    }
}

// MARK: - Settings and publishing

/// The body of ``Endpoint/saveCalendarSetting(_:)``.
public struct CalendarSettingRequest: Encodable, Sendable {
    public var value: String

    public init(value: String) {
        self.value = value
    }
}

/// The body of ``Endpoint/emailPublicCalendarLink``.
public struct PublicCalendarLinkRequest: Encodable, Sendable {
    public var recipient: String
    /// The last path component of ``RemoteCalendar/publishURL``.
    public var token: String

    public init(recipient: String, token: String) {
        self.recipient = recipient
        self.token = token
    }
}

extension Endpoint where Response == EmptyResponse {
    /// POST only; there is no way to read a setting. A value the app does not accept is 422.
    public static func saveCalendarSetting(_ setting: CalendarSetting) -> Endpoint<EmptyResponse> {
        Endpoint(
            name: "saveCalendarSetting",
            method: .post,
            base: .server,
            encodedPath: calendarApp + "config/" + setting.rawValue,
            isRetryable: false
        )
    }

    /// The server sends the mail itself, from its own address. Five in a hundred seconds.
    public static var emailPublicCalendarLink: Endpoint<EmptyResponse> {
        Endpoint(
            name: "emailPublicCalendarLink",
            method: .post,
            base: .server,
            encodedPath: calendarApp + "public/sendmail",
            isRetryable: false,
            rateLimitWindow: .seconds(100)
        )
    }
}

// MARK: - Meeting proposals

// OCS routes by address only: the body is the bare value, without the `ocs` wrapper. All of
// them are POST, and each allows ten calls a minute.

/// The body of ``Endpoint/createProposal`` and ``Endpoint/modifyProposal``.
public struct ProposalRequest: Encodable, Sendable {
    public let proposal: MeetingProposal

    public init(_ proposal: MeetingProposal) {
        self.proposal = proposal.withoutVotes
    }
}

/// The body of ``Endpoint/deleteProposal``.
public struct DeleteProposalRequest: Encodable, Sendable {
    public var id: Int

    public init(id: Int) {
        self.id = id
    }
}

/// The body of ``Endpoint/convertProposal``.
public struct ConvertProposalRequest: Encodable, Sendable {
    public struct Options: Encodable, Sendable {
        /// An identifier such as `Europe/Berlin`. Without one the meeting is in UTC.
        public var timezone: String?
        /// Whether votes become the participants' answers. Otherwise everyone is asked again.
        public var attendancePreset: Bool
        /// Replaces the location.
        public var talkRoomUri: String?
    }

    public var proposalId: Int
    public var dateId: Int
    public var options: Options

    public init(
        proposalId: Int,
        dateId: Int,
        timezone: String?,
        attendancePreset: Bool,
        talkRoomUri: String? = nil
    ) {
        self.proposalId = proposalId
        self.dateId = dateId
        options = Options(timezone: timezone, attendancePreset: attendancePreset, talkRoomUri: talkRoomUri)
    }
}

extension Endpoint {
    fileprivate static func proposal(_ name: String, _ action: String, isRetryable: Bool = false) -> Endpoint {
        Endpoint(
            name: name,
            method: .post,
            base: .server,
            encodedPath: "ocs/v2.php/calendar/proposal/" + action,
            isRetryable: isRetryable,
            rateLimitWindow: .seconds(60)
        )
    }
}

extension Endpoint where Response == [MeetingProposal] {
    /// The login's own proposals, with every vote. 404 on a Calendar app older than 6.0.
    public static var proposals: Endpoint<[MeetingProposal]> {
        proposal("proposals", "list", isRetryable: true)
    }
}

extension Endpoint where Response == MeetingProposal {
    /// Emails every participant.
    public static var createProposal: Endpoint<MeetingProposal> { proposal("createProposal", "create") }

    /// The whole proposal: a participant or date left out is removed.
    public static var modifyProposal: Endpoint<MeetingProposal> { proposal("modifyProposal", "modify") }
}

extension Endpoint where Response == EmptyResponse {
    public static var deleteProposal: Endpoint<EmptyResponse> { proposal("deleteProposal", "destroy") }

    /// Turns one date into a meeting in the login's primary calendar, invites everyone and
    /// deletes the proposal. The meeting arrives by sync, with the proposal's `uuid` as UID.
    public static var convertProposal: Endpoint<EmptyResponse> { proposal("convertProposal", "convert") }
}

// MARK: - Talk

// Not recorded: the development server has no Talk. Requests follow `docs/conversation.md`
// and `docs/participant.md` of nextcloud/spreed, and the web client's `talkService.ts`.

/// The body of ``Endpoint/createTalkRoom``.
public struct CreateTalkRoomRequest: Encodable, Sendable {
    private let roomType: Int
    public var roomName: String
    public var description: String
    private let objectType = "event"
    public var objectId: String

    /// - Parameters:
    ///   - isPublic: anyone with the link can join, which attendees without an account need.
    ///     Adding someone by email makes a private conversation public anyway.
    ///   - objectId: ties the conversation to its event. Talk only stores it; the web client
    ///     sends something random.
    public init(roomName: String, isPublic: Bool, description: String = "", objectId: String) {
        roomType = isPublic ? 3 : 2
        self.roomName = roomName
        self.description = description
        self.objectId = objectId
    }
}

/// The body of ``Endpoint/addTalkParticipant(token:)``.
public struct AddTalkParticipantRequest: Encodable, Sendable {
    /// A user, group or team id, or an address, as `source` says.
    public var newParticipant: String
    public var source: TalkParticipantSource

    public init(_ newParticipant: String, source: TalkParticipantSource) {
        self.newParticipant = newParticipant
        self.source = source
    }
}

extension Endpoint where Response == OCSResponse<[TalkRoom]> {
    /// `noStatusUpdate` keeps a background request from showing the user as online.
    public static var talkRooms: Endpoint<OCSResponse<[TalkRoom]>> {
        Endpoint(
            name: "talkRooms",
            method: .get,
            base: .server,
            encodedPath: "ocs/v2.php/apps/spreed/api/v4/room",
            query: [URLQueryItem(name: "noStatusUpdate", value: "1")],
            isRetryable: true
        )
    }
}

/// The body of ``Endpoint/promoteTalkParticipant(token:)``.
public struct PromoteTalkParticipantRequest: Encodable, Sendable {
    public var attendeeId: Int

    public init(attendeeId: Int) {
        self.attendeeId = attendeeId
    }
}

extension Endpoint where Response == OCSResponse<[TalkParticipant]> {
    public static func talkParticipants(token: String) -> Endpoint<OCSResponse<[TalkParticipant]>> {
        Endpoint(
            name: "talkParticipants",
            method: .get,
            base: .server,
            encodedPath: "ocs/v2.php/apps/spreed/api/v4/room/\(escape(token))/participants",
            isRetryable: true
        )
    }
}

extension Endpoint where Response == OCSResponse<TalkRoom> {
    public static func talkRoom(token: String) -> Endpoint<OCSResponse<TalkRoom>> {
        Endpoint(
            name: "talkRoom",
            method: .get,
            base: .server,
            encodedPath: "ocs/v2.php/apps/spreed/api/v4/room/\(escape(token))",
            isRetryable: true
        )
    }

    public static var createTalkRoom: Endpoint<OCSResponse<TalkRoom>> {
        Endpoint(
            name: "createTalkRoom",
            method: .post,
            base: .server,
            encodedPath: "ocs/v2.php/apps/spreed/api/v4/room",
            isRetryable: false
        )
    }
}

extension Endpoint where Response == EmptyResponse {
    /// Makes a participant a moderator, named by ``TalkParticipant/attendeeId``.
    public static func promoteTalkParticipant(token: String) -> Endpoint<EmptyResponse> {
        Endpoint(
            name: "promoteTalkParticipant",
            method: .post,
            base: .server,
            encodedPath: "ocs/v2.php/apps/spreed/api/v4/room/\(escape(token))/moderators",
            isRetryable: false
        )
    }

    /// Adding someone who is already in is a success. 403 unless
    /// ``TalkRoom/canAddParticipants``.
    public static func addTalkParticipant(token: String) -> Endpoint<EmptyResponse> {
        Endpoint(
            name: "addTalkParticipant",
            method: .post,
            base: .server,
            encodedPath: "ocs/v2.php/apps/spreed/api/v4/room/\(escape(token))/participants",
            isRetryable: false
        )
    }
}
