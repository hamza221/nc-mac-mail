// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailCore
public import NCMailNet
internal import NCMailStore

/// Invitations to people on other servers
/// ([ADR-0157](../../../../docs/decisions/0157-external-invitations-are-online-commands.md)).
///
/// The list is a row like every other result. The token in it is a secret and is left out
/// ([ADR-0285](../../../../docs/decisions/0285-the-invitation-token-is-not-stored.md)): a row carries
/// the token's fingerprint, and a command that needs the token reads the list again and finds it by
/// that. It also means that nobody copies the link of an invitation that is no longer open.
extension ServerResultFetcher {
    /// Runs one command and reads the list again before it answers, so the view that awaited it finds
    /// the change in the store. Nothing is queued. A refusal can mean that the list was old, so it is
    /// read again then too.
    public func run(_ command: InvitationCommand) async -> Result<InvitationAnswer, MailError> {
        let result: Result<InvitationAnswer, MailError>
        do {
            result = .success(try await perform(command))
        } catch {
            result = .failure(withoutAddress(error))
        }
        if case .failure(let error) = result {
            MirrorLog.mirror.info(
                "invitation command \(command.name, privacy: .public) failed: \(error.description, privacy: .public)")
            // The list would only wait for the same connection.
            if case .transport = error { return result }
        }
        await refresh(.invitations, key: ServerResultKind.invitationsKey)
        return result
    }

    /// The link or the code of an open invitation, for the pasteboard and nowhere else. It is an
    /// answer and not a row, because a row would keep the token.
    public func copy(_ form: InvitationForm, of key: String) async -> Result<String, MailError> {
        do {
            let token = try await openToken(key)
            guard let server = URL(string: identity.serverURL) else { throw URLError(.badURL) }
            switch form {
            case .link: return .success(try token.link(server: server))
            case .code: return .success(token.code(server: server))
            case .encodedCode: return .success(token.encodedCode(server: server))
            }
        } catch {
            let error = withoutAddress(error)
            MirrorLog.mirror.info("invitation not copied: \(error.description, privacy: .public)")
            if case .notFound = error { await refresh(.invitations, key: ServerResultKind.invitationsKey) }
            return .failure(error)
        }
    }

    /// Reads ``ServerResultKind/ownDetails`` now. The row says how it went.
    public func refreshOwnDetails() async {
        await refresh(.ownDetails, key: ServerResultKind.ownDetailsKey)
    }

    /// A forced fetch, awaited. One in flight may have read the state from before a command, so it is
    /// waited out first.
    private func refresh(_ kind: ServerResultKind, key: String) async {
        let id = "\(kind.rawValue)|\(key)"
        if let running = inFlight[id] { await running.value }
        request(kind: kind, key: key, force: true)
        await inFlight[id]?.value
    }

    private func perform(_ command: InvitationCommand) async throws -> InvitationAnswer {
        switch command {
        case .create(let email, let message):
            let created = try await client.post(.createInvitation, body: ["email": email, "message": message])
            return .created(key: created.token.fingerprint)
        case .send(let key, let email, let message):
            _ = try await client.patch(
                .sendInvitation(try await openToken(key)), body: ["email": email, "message": message])
            return .done
        case .resend(let key):
            _ = try await client.patch(.resendInvitation(try await openToken(key)), body: [String: String]())
            return .done
        case .revoke(let key):
            _ = try await client.delete(.revokeInvitation(try await openToken(key)))
            return .done
        case .accept(let invitation):
            let accepted = try await client.patch(
                .acceptInvitation(invitation), body: ["provider": invitation.server])
            return .accepted(contactUID: accepted.contactUID)
        }
    }

    private func openToken(_ key: String) async throws -> InvitationToken {
        let open = try await client.get(.invitations(isRetryable: false))
        guard let found = open.first(where: { $0.token.fingerprint == key }) else { throw MailError.notFound }
        return found.token
    }

    /// `URLError` carries the address it failed on, and here the address holds the token. A decoding error
    /// can quote the answer, which has every token of the list.
    private func withoutAddress(_ error: any Error) -> MailError {
        switch error {
        case MailError.transport(let cause): .transport(URLError((cause as? URLError)?.code ?? .unknown))
        case MailError.decoding(_, let endpoint):
            .decoding(URLError(.cannotParseResponse), endpoint: endpoint)
        case let error as MailError: error
        default: .transport(URLError((error as? URLError)?.code ?? .unknown))
        }
    }

    // MARK: - The rows

    func openInvitations(loginId: Int64) async throws -> ServerResultPayload {
        let snapshot = try await store.serverSnapshot(loginId: loginId)?.snapshot
        guard ServerFeature.externalInvitations.isAvailable(on: snapshot) else { return .empty }
        do {
            return invitationsPayload(try await client.get(.invitations()))
        } catch MailError.forbidden, MailError.notFound {
            return .empty
        }
    }
}

func invitationsPayload(_ invitations: [ExternalInvitation]) -> ServerResultPayload {
    .ready(
        .array(
            invitations.sorted { $0.createdAt > $1.createdAt }.map { invitation in
                .object([
                    "key": .string(invitation.token.fingerprint),
                    "email": invitation.recipientEmail.json,
                    "name": invitation.recipientName.json,
                    "createdAt": .int(invitation.createdAt),
                    "expiresAt": invitation.expiredAt.map(AnyJSON.int) ?? .null,
                ])
            }))
}

func ownDetailsPayload(_ details: OwnDetails) -> ServerResultPayload {
    .ready(
        .object(["id": .string(details.id), "name": .string(details.displayName), "email": details.email.json]))
}

/// One thing to do with an invitation. `key` is the one in the ``ServerResultKind/invitations`` row.
public enum InvitationCommand: Sendable, Equatable {
    /// With an empty address the server sends nothing.
    case create(email: String, message: String)
    /// Gives an address to one that was made without, and sends it there.
    case send(key: String, email: String, message: String)
    case resend(key: String)
    case revoke(key: String)
    case accept(InvitationReference)

    /// For the log: the case, never an address.
    var name: String {
        switch self {
        case .create: "create"
        case .send: "send"
        case .resend: "resend"
        case .revoke: "revoke"
        case .accept: "accept"
        }
    }
}

public enum InvitationAnswer: Sendable, Equatable {
    case done
    /// The `key` of the new invitation, which the list has by now.
    case created(key: String)
    /// The new contact is on the server. A contacts sync brings it here.
    case accepted(contactUID: String?)
}

/// How an invitation is passed on without an email from the server.
public enum InvitationForm: Sendable {
    /// Opens a page where the invited person picks their server.
    case link
    case code
    /// The code in Base64, for a server that asks for it like that.
    case encodedCode
}
