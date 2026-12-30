// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore

// External invitations: the Contacts app's own routes, from 8.9.0 (ADR-0157). Each was called on
// Nextcloud 36 with Contacts 8.11, and the answers are the `…-ws68.json` fixtures.

/// One invitation that is still open.
public struct ExternalInvitation: Decodable, Sendable, Hashable {
    public let token: InvitationToken
    public let recipientEmail: String?
    public let recipientName: String?
    /// Seconds since 1970.
    public let createdAt: Int
    public let expiredAt: Int?
}

/// `POST …/ocm/invitations`: where web Contacts shows the new invitation.
public struct InvitationCreated: Decodable, Sendable {
    /// The token is the last part of the address.
    public let token: InvitationToken

    private enum CodingKeys: CodingKey {
        case invite
    }

    public init(from decoder: any Decoder) throws {
        let link = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .invite)
        token = InvitationToken(link.split(separator: "/").last.map(String.init) ?? "")
    }
}

/// `PATCH …/accept`: where web Contacts shows the new contact.
public struct InvitationAccepted: Decodable, Sendable {
    /// UID of the new contact. The address ends in Base64 of `UID~address book`. Nil when it does
    /// not, which only costs the button that shows the contact.
    public let contactUID: String?

    private enum CodingKeys: CodingKey {
        case contact
    }

    public init(from decoder: any Decoder) throws {
        let link = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .contact)
        contactUID = link.split(separator: "/").last
            .flatMap { Data(base64Encoded: String($0)) }
            .flatMap { String(data: $0, encoding: .utf8) }
            .flatMap { $0.split(separator: "~").first.map(String.init) }
    }
}

/// The part of `GET /ocs/v2.php/cloud/user` that accepting an invitation sends to the other server.
public struct OwnDetails: Decodable, Sendable, Hashable {
    public let id: String
    public let displayName: String
    public let email: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display-name"
        case email
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? id
        email = try container.decodeIfPresent(String.self, forKey: .email).flatMap { $0.isEmpty ? nil : $0 }
    }
}

private func invitationsPath(_ token: InvitationToken? = nil, _ action: String = "") -> String {
    "index.php/apps/contacts/ocm/invitations" + (token.map { "/" + Endpoint<EmptyResponse>.escape($0.value) } ?? "")
        + action
}

/// The server allows 60 or 30 of each in an hour, and does not say how long to wait.
private let invitationLimitWindow = Duration.seconds(3_600)

extension Endpoint where Response == [ExternalInvitation] {
    /// `GET …/ocm/invitations`: neither accepted nor expired. 403 when an administrator left the
    /// feature off, 404 before Contacts 8.9.
    ///
    /// - Parameter isRetryable: false inside a command somebody is waiting for.
    public static func invitations(isRetryable: Bool = true) -> Self {
        Endpoint(
            name: "invitations", method: .get, base: .server, encodedPath: invitationsPath(), isRetryable: isRetryable)
    }
}

extension Endpoint where Response == InvitationCreated {
    /// `POST …/ocm/invitations` `{email, message}`. An empty address sends nothing, and some servers
    /// refuse that with 400.
    public static var createInvitation: Self {
        Endpoint(
            name: "invitations.create", method: .post, base: .server, encodedPath: invitationsPath(),
            isRetryable: false, rateLimitWindow: invitationLimitWindow)
    }
}

extension Endpoint where Response == EmptyResponse {
    /// `PATCH …/{token}/email` `{email, message}`: for one made without an address. Starts its thirty
    /// days again.
    public static func sendInvitation(_ token: InvitationToken) -> Self {
        Endpoint(
            name: "invitations.email", method: .patch, base: .server, encodedPath: invitationsPath(token, "/email"),
            isRetryable: false, rateLimitWindow: invitationLimitWindow)
    }

    /// `PATCH …/{token}/resend`. 410 once it has expired.
    public static func resendInvitation(_ token: InvitationToken) -> Self {
        Endpoint(
            name: "invitations.resend", method: .patch, base: .server, encodedPath: invitationsPath(token, "/resend"),
            isRetryable: false, rateLimitWindow: invitationLimitWindow)
    }

    /// `DELETE …/{token}`.
    public static func revokeInvitation(_ token: InvitationToken) -> Self {
        Endpoint(
            name: "invitations.revoke", method: .delete, base: .server, encodedPath: invitationsPath(token),
            isRetryable: false)
    }
}

extension Endpoint where Response == InvitationAccepted {
    /// `PATCH …/{token}/accept` `{provider}`. Our server then sends the user's id, name and address to
    /// the other one, and makes a contact of the answer.
    public static func acceptInvitation(_ invitation: InvitationReference) -> Self {
        Endpoint(
            name: "invitations.accept", method: .patch, base: .server,
            encodedPath: invitationsPath(invitation.token, "/accept"),
            isRetryable: false, rateLimitWindow: invitationLimitWindow)
    }
}

extension Endpoint where Response == OCSResponse<OwnDetails> {
    /// `GET /ocs/v2.php/cloud/user`.
    public static var ownDetails: Self {
        Endpoint(
            name: "ownDetails", method: .get, base: .server, encodedPath: "ocs/v2.php/cloud/user", isRetryable: true)
    }
}

extension InvitationToken {
    /// The page where the invited person says which server they are on, as web Contacts copies it.
    public func link(server: URL) throws -> String {
        let page = Endpoint<EmptyResponse>(
            name: "invitations.page", method: .get, base: .server, encodedPath: "index.php/apps/contacts/wayf",
            query: [
                URLQueryItem(name: "token", value: value),
                URLQueryItem(name: "providerDomain", value: Self.host(of: server)),
            ],
            isRetryable: false)
        return try page.url(relativeTo: server).absoluteString
    }

    /// `token@server`, for a server that is not in anybody's list.
    public func code(server: URL) -> String { "\(value)@\(Self.host(of: server))" }

    /// The code in Base64, which the server's own emails have as "Encoded invite". It hides nothing.
    public func encodedCode(server: URL) -> String { Data(code(server: server).utf8).base64EncodedString() }

    private static func host(of server: URL) -> String {
        let host = server.host(percentEncoded: true) ?? ""
        return server.port.map { "\(host):\($0)" } ?? host
    }
}
