// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
public import NCMailCore
internal import NCMailStore

/// The families of `serverResult` row (ADR-0067) and the key each one is filed under.
///
/// Keys are built only through the static helpers below, so the actor writing a row and
/// the view observing it cannot disagree about a format.
public enum ServerResultKind: String, Sendable, CaseIterable {
    /// `GET /api/thread/{id}/summary`. Key: local message id.
    case threadSummary
    /// `GET /api/messages/{id}/smartreply`. Key: local message id.
    case smartReply
    /// `POST /ocs/v2.php/translation/translate` over the stored body. Key:
    /// ``translationKey(messageId:to:)``.
    case translation
    /// `GET /api/messages/{id}/itineraries`. Key: local message id.
    case itinerary
    /// `GET /api/thread/{id}/eventdata`. Key: local message id.
    case eventData
    /// `GET /api/autoComplete?term=`; the suggestions are in `recipientSuggestion`, this row
    /// says when they were fetched and whether the fetch worked. Key: the term.
    case autoComplete
    /// `GET /api/accounts/{id}/quota`. Key: local account id.
    case quota
    /// `POST /api/follow-up/check-message-ids`. Key: local message id; data
    /// `{"wasFollowedUp": Bool}`.
    case followUp
    /// `GET /api/messages/{id}/source`. Key: local message id; data `{"source": String}`.
    case messageSource
    /// `GET /ocs/v2.php/apps/files_sharing/api/v1/sharees` for users and groups. Key: the
    /// search term; data `[{"shareWith", "type": "user"|"group", "displayName"}]`, exact
    /// matches first.
    case sharees
    /// The login's Teams (Circles): `GET /ocs/v2.php/cloud/capabilities`, then
    /// `GET /ocs/v2.php/apps/circles/circles` and each team's `…/members`, written into
    /// `team` / `teamMember`. Key: ``teamsKey``; data `{"count": Int}`. `empty` means the
    /// server has no `circles` capability — every Teams surface stays hidden (ADR-0097).
    case teams
    /// The files shared between the login and one user of the system address book (web
    /// Contacts' "Shared items"), from the two files_sharing listings. Key: the user id (the
    /// system card's UID); data `[{"id", "name", "path", "itemType", "mimeType",
    /// "fileId", "time", "direction": "incoming"|"outgoing"}]`, newest first.
    case sharedItems
    /// Whether one user of the server is away right now: `GET …/outOfOffice/{userId}/now`. Key: the user
    /// id; data a `CurrentAbsence`. `empty` means that they are not away.
    case absence
    /// The login's open invitations to people on other servers: `GET …/contacts/ocm/invitations`. Key:
    /// ``invitationsKey``; data `[{"key", "email", "name", "createdAt", "expiresAt"}]`, newest first.
    /// `empty` means that the server does not offer them, `[]` that none is open. The token is not in
    /// it: `key` is its fingerprint (ADR-0285).
    case invitations
    /// What accepting an invitation sends to the other server: `GET /ocs/v2.php/cloud/user`. Key:
    /// ``ownDetailsKey``; data `{"id", "name", "email"}`.
    case ownDetails
    /// Who could be added to a team. Key: the search term, or nothing for the people the server
    /// recommends; data `[TeamCandidate]`.
    case teamCandidates
    /// The files, conversations and collectives of a team. Key: the team id; data `[TeamResourceItem]`.
    case teamResources
    /// Key: the team id; data a ``TeamPicture``. `empty` means that the team has none.
    case teamPicture
    /// The groups an administrator put the login in. Key: ``teamsKey``; data `[UserGroup]`.
    case userGroups
    /// Key: the group id; data the user ids, `[String]`.
    case groupMembers
    /// Talk conversations, calendar events and Deck cards shared between the login and one user. Key: the
    /// user id; data ``RelatedItems``. `empty` means that the server does not have the app.
    case relatedItems

    /// How long a `ready` row answers a request without asking again, in seconds. Each
    /// kind's owner set it from how often the answer can change. An `empty` row is capped
    /// at ``emptyRetryAfter``.
    public var expiry: Int64 {
        switch self {
        case .threadSummary, .eventData: 7 * 86_400
        case .smartReply: 86_400
        // A body never changes once delivered, so neither does what it says.
        case .translation, .itinerary, .messageSource: 30 * 86_400
        case .autoComplete, .quota, .sharees, .absence, .teamCandidates, .teamPicture: 3_600
        // A team or a share changed in the web client should show up the next time the
        // section is opened, not an hour later.
        case .teams, .sharedItems, .teamResources, .userGroups, .groupMembers, .relatedItems, .invitations: 300
        // Read by somebody about to send it.
        case .ownDetails: 0
        // Asked only while the follow-up section is on screen, and the whole point is to
        // notice a reply as soon as it lands.
        case .followUp: 0
        }
    }

    /// A `failed` row stops looking fresh after this long, so a view re-requesting after a
    /// failure gets one retry per five minutes and never a request loop.
    public static let failureRetryAfter: Int64 = 300

    /// An `empty` row stops looking fresh after this long, or after the kind's
    /// ``expiry`` if that is shorter. "Nothing" is the answer most likely to change, and
    /// the AI kinds answer it for a whole instance at once: with LLM processing off every
    /// summary and smart reply is a 204. Fifteen minutes lets the admin turning it on reach
    /// a reader on the next open of the message instead of a week (summary) or a month
    /// (translation) later, while a message with genuinely nothing to say is still asked at
    /// most four times an hour.
    public static let emptyRetryAfter: Int64 = 900

    /// How long a row holding `payload` answers a request by itself.
    func freshness(of payload: ServerResultPayload) -> Int64 {
        switch payload {
        case .ready: expiry
        case .empty: min(expiry, Self.emptyRetryAfter)
        case .failed: Self.failureRetryAfter
        }
    }

    public static func messageKey(_ messageId: Int64) -> String { String(messageId) }

    public static func accountKey(_ accountId: Int64) -> String { String(accountId) }

    /// The one `teams` row of a login.
    public static let teamsKey = "all"

    /// The one `invitations` row of a login.
    public static let invitationsKey = "all"

    /// The one `ownDetails` row of a login.
    public static let ownDetailsKey = "me"

    /// `<local message id>:<target language>`, plus the source language in the middle when
    /// the user picked one rather than letting the server detect it.
    public static func translationKey(messageId: Int64, to target: String, from source: String? = nil) -> String {
        guard let source else { return "\(messageId):\(target)" }
        return "\(messageId):\(source):\(target)"
    }
}

/// What a `serverResult.payloadJSON` holds: `{"status": "ready"|"empty"|"failed", …}`.
///
/// Three states rather than "a row exists": a view needs to stop its pending indicator when
/// the server answered "nothing" (the 204 of an instance with no LLM provider) or when the
/// request failed, and to tell those apart from an answer.
public enum ServerResultPayload: Sendable, Equatable {
    /// The server's answer, as JSON, under `data`.
    case ready(AnyJSON)
    /// The server answered and had nothing to say.
    case empty
    /// The request failed; the associated value is a short error name, never a message
    /// body or anything user-supplied.
    case failed(String)

    public init(payloadJSON: String) throws {
        let fields = try JSONDecoder().decode(AnyJSON.self, from: Data(payloadJSON.utf8)).objectValue ?? [:]
        switch fields.string("status") {
        case "ready": self = .ready(fields["data"] ?? .null)
        case "empty": self = .empty
        default: self = .failed(fields.string("error") ?? "unknown")
        }
    }

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    func jsonText() throws -> String {
        let object: [String: AnyJSON] =
            switch self {
            case .ready(let data): ["status": .string("ready"), "data": data]
            case .empty: ["status": .string("empty")]
            case .failed(let error): ["status": .string("failed"), "error": .string(error)]
            }
        return try MirrorMapping.jsonText(AnyJSON.object(object))
    }
}

/// The one place a `serverResult` row is written, so the fetcher and the state mirror apply
/// the same rule: a failure never overwrites an answer.
struct ServerResultWriter: Sendable {
    let store: MailStore
    let loginId: Int64

    func write(_ payload: ServerResultPayload, kind: ServerResultKind, key: String, at now: Int64) async throws {
        if case .failed = payload,
            let existing = try await store.serverResult(kind: kind.rawValue, key: key, loginId: loginId),
            let previous = try? ServerResultPayload(payloadJSON: existing.payloadJSON), previous.isReady
        {
            // A stale answer beats an error, and offline is not the moment to lose one.
            return
        }
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: loginId,
                kind: kind.rawValue,
                key: key,
                payloadJSON: try payload.jsonText(),
                fetchedAt: now
            )
        )
    }

    /// Whether the row for `(kind, key)` is young enough to answer a request by itself.
    func isFresh(kind: ServerResultKind, key: String, at now: Int64) async -> Bool {
        guard
            let row = try? await store.serverResult(kind: kind.rawValue, key: key, loginId: loginId),
            let payload = try? ServerResultPayload(payloadJSON: row.payloadJSON)
        else { return false }
        return now - row.fetchedAt < kind.freshness(of: payload)
    }
}

/// `ready` with the answer, or `empty` when the server sent nothing.
func readyOrEmpty(_ value: some Encodable) throws -> ServerResultPayload {
    let json = try JSONDecoder().decode(AnyJSON.self, from: JSONEncoder().encode(value))
    switch json {
    case .null: return .empty
    case .array(let items) where items.isEmpty: return .empty
    case .string(let text) where text.isEmpty: return .empty
    default: return .ready(json)
    }
}
