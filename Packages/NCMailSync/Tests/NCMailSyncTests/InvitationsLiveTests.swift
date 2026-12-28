// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import Testing

@testable import NCMailSync

/// WS-68's live acceptance, over the app's own commands and two users of one server. A server does not
/// accept its own invitations under its own name, so the second one accepts under another host name of
/// the same server, which has to be among its trusted domains. Off by default. Needs
/// `ocm_invites_enabled` and `ocm_invites_optional_mail` of the `contacts` app, and two throwaway users
/// with an email address: both get the other as a contact.
///
/// ```
/// NCMAIL_LIVE_INVITATIONS=http://nextcloud.local NCMAIL_LIVE_OTHER_NAME=http://nextcloud \
///   NCMAIL_LIVE_USER=… NCMAIL_LIVE_SECOND_USER=… NCMAIL_LIVE_PASSWORD=<of both> \
///   swift test --build-system native --filter InvitationsLive
/// ```
@Suite("External invitations against a live server", .serialized)
struct InvitationsLiveTests {
    private static let environment = ProcessInfo.processInfo.environment

    private struct Login {
        let store: MailStore
        let id: Int64
        let fetcher: ServerResultFetcher
        let contacts: ContactsSync

        init(server: URL, user: String, password: String) async throws {
            store = try MailStore.inMemory()
            let identity = ServerIdentity(serverURL: server, loginName: user)
            id = try #require(try await store.ensureLogin(identity).id)
            let credentials = BasicCredentials(loginName: user, appPassword: password)
            let client = MailClient(server: server, credentials: credentials)
            #expect(await ServerFeatureCheck(store: store, client: client, loginId: id).check())
            fetcher = ServerResultFetcher(store: store, client: client, identity: identity)
            contacts = ContactsSync(
                store: store, client: DAVClient(server: server, credentials: credentials), loginId: id,
                pendingWrites: { [] })
        }

        func open() async throws -> [[String: AnyJSON]]? {
            let row = try await store.serverResult(
                kind: ServerResultKind.invitations.rawValue, key: ServerResultKind.invitationsKey, loginId: id)
            guard let row, case .ready(.array(let items)) = try ServerResultPayload(payloadJSON: row.payloadJSON) else {
                return nil
            }
            return items.compactMap(\.objectValue)
        }

        func invitation(to address: String?) async throws -> String {
            try #require(try await open()?.first { $0.string("email") == address }?.string("key"))
        }

        func syncedContacts() async throws -> [ContactRecord] {
            _ = try #require(await contacts.syncNow(), "the contacts sync failed")
            for try await rows in store.observeContacts(loginId: id) { return rows }
            return []
        }
    }

    @Test(.enabled(if: environment["NCMAIL_LIVE_INVITATIONS"] != nil))
    func inviteAndAccept() async throws {
        let server = try #require(Self.environment["NCMAIL_LIVE_INVITATIONS"].flatMap(URL.init(string:)))
        let otherName = try #require(Self.environment["NCMAIL_LIVE_OTHER_NAME"])
        let password = try #require(Self.environment["NCMAIL_LIVE_PASSWORD"])
        let user = try #require(Self.environment["NCMAIL_LIVE_USER"])
        let guest = try #require(Self.environment["NCMAIL_LIVE_SECOND_USER"])
        let inviter = try await Login(server: server, user: user, password: password)
        let invited = try await Login(server: server, user: guest, password: password)

        await inviter.fetcher.request(kind: .invitations, key: ServerResultKind.invitationsKey)
        await inviter.fetcher.settle()
        #expect(try await inviter.open()?.isEmpty == true)

        // With an address, again to the same one, and without.
        _ = try await inviter.fetcher.run(InvitationCommand.create(email: "ws68-lane@example.com", message: "Hello"))
            .get()
        let refused = await inviter.fetcher.run(
            InvitationCommand.create(email: "ws68-lane@example.com", message: ""))
        guard case .failure(.server(409, let words)) = refused else {
            Issue.record("a second invitation to the same address has to be refused")
            return
        }
        #expect(words?.isEmpty == false)
        let created = try await inviter.fetcher.run(InvitationCommand.create(email: "", message: "")).get()
        let linkOnly = try await inviter.invitation(to: nil)
        #expect(created == .created(key: linkOnly))
        let sent = try await inviter.invitation(to: "ws68-lane@example.com")

        _ = try await inviter.fetcher.run(InvitationCommand.resend(key: sent)).get()
        _ = try await inviter.fetcher.run(
            InvitationCommand.send(key: linkOnly, email: "ws68-rory@example.com", message: "")
        ).get()
        #expect(try await inviter.invitation(to: "ws68-rory@example.com") == linkOnly)
        _ = try await inviter.fetcher.run(InvitationCommand.revoke(key: sent)).get()
        #expect(try await inviter.open()?.count == 1)

        // The server's own name first, then its other one.
        let code = try await inviter.fetcher.copy(.code, of: linkOnly).get()
        let link = try await inviter.fetcher.copy(.link, of: linkOnly).get()
        #expect(InvitationReference(pasted: link) == InvitationReference(pasted: code))
        let own = try #require(
            InvitationReference(pasted: code.replacing("@", with: "@\(server.scheme ?? "https")://")))
        guard case .failure(.server(400, let own?)) = await invited.fetcher.run(InvitationCommand.accept(own)) else {
            Issue.record("the server has to refuse its own invitation")
            return
        }
        report("its own invitation: \(own)")
        let token = try #require(code.split(separator: "@").first)
        let foreign = try #require(InvitationReference(pasted: "\(token)@\(otherName)"))
        guard
            case .accepted(let uid?) = try await invited.fetcher.run(InvitationCommand.accept(foreign)).get()
        else {
            Issue.record("the new contact has no UID")
            return
        }
        report("accepted, new contact \(uid.count) characters of UID")

        let new = try #require(try await invited.syncedContacts().first { $0.uid == uid })
        #expect(new.displayName == user)
        // The address book of the server's own users has them too.
        #expect(try await inviter.syncedContacts().filter { $0.displayName == guest }.count == 2)
        let after = await inviter.fetcher.copy(.link, of: linkOnly)
        guard case .failure(.notFound) = after else {
            Issue.record("an accepted invitation is not open any more")
            return
        }
        #expect(try await inviter.open()?.isEmpty == true)
    }

    private func report(_ text: String) { FileHandle.standardError.write(Data("[ws68-live] \(text)\n".utf8)) }
}
