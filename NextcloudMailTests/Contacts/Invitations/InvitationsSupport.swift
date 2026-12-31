// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailFixtures
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The recorded answers of a server that has external invitations, by method and end of the path.
actor InvitationServer: MailTransport {
    static let firstToken = "00000000-0000-4000-8000-000000000001"

    private var answers: [String: (status: Int, fixture: String)] = [
        "GET invitations": (200, "invitations-ws68.json"),
        "POST invitations": (200, "invitation-created-ws68.json"),
        "PATCH resend": (200, "invitation-resent-ws68.json"),
        "PATCH email": (200, "invitation-attached-ws68.json"),
        "PATCH accept": (200, "invitation-accepted-ws68.json"),
        "GET user": (200, "own-details-ws68.json"),
    ]
    /// `METHOD last-part` of every request, oldest first.
    private(set) var sent: [String] = []

    func answer(_ route: String, _ fixture: String, status: Int = 200) { answers[route] = (status, fixture) }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        let last = url.lastPathComponent
        let route = "\(request.httpMethod ?? "") \(last)"
        sent.append(route)
        // The only DELETE names a token, which stays out of what a failing test prints.
        let answer = answers[route] ?? (request.httpMethod == "DELETE" ? (200, "invitation-revoked-ws68.json") : nil)
        guard let answer else { throw URLError(.unsupportedURL) }
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: nil)
        return (try FixtureBytes.data(answer.fixture), try #require(response))
    }
}

/// A mirror of one login whose server has the Contacts app, and that server.
@MainActor
final class InvitationsFixture {
    let mirror: ShellMirror
    let server = InvitationServer()
    private(set) var loginId: Int64
    let sessionId: String
    let model: InvitationsModel
    private(set) var contactSyncs = 0
    private var fetcher: ServerResultFetcher?

    private final class Box { weak var fixture: InvitationsFixture? }

    /// - Parameter apps: nil for a login whose server was not checked yet.
    init(apps: [String]? = ["contacts"]) async throws {
        // `InvitationsModels` keeps a model per login for as long as the process runs.
        mirror = try await ShellMirror.seed(
            calendars: false, messages: 1, names: ["ws68-\(UUID().uuidString.prefix(8).lowercased())"])
        let identity = mirror.identities[0]
        loginId = try #require(try await mirror.store.ensureLogin(identity).id)
        sessionId = AccountSession.identifier(server: identity.serverURL, loginName: identity.loginName)
        let box = Box()
        model = InvitationsModel(
            sessionId: sessionId, store: mirror.store, fetcher: { box.fixture?.fetcher },
            syncContacts: { box.fixture?.contactSyncs += 1 })
        box.fixture = self
        fetcher = try makeFetcher()
        if let apps { try await check(apps: apps) }
    }

    private func makeFetcher() throws -> ServerResultFetcher {
        let identity = mirror.identities[0]
        let client = MailClient(
            server: try #require(URL(string: identity.serverURL)),
            credentials: BasicCredentials(loginName: identity.loginName, appPassword: "secret"),
            transport: server, retryPolicy: .none)
        return ServerResultFetcher(store: mirror.store, client: client, identity: identity)
    }

    /// Signs out with the local copies, which ends the login's engines, and in again.
    func signInAgain(whileOut: () async throws -> Void) async throws {
        fetcher = nil
        try await mirror.store.deleteLogin(mirror.identities[0])
        try await whileOut()
        let loginId = try #require(try await mirror.store.ensureLogin(mirror.identities[0]).id)
        #expect(loginId != self.loginId)
        self.loginId = loginId
        fetcher = try makeFetcher()
        try await check(apps: ["contacts"])
    }

    func check(apps: [String]) async throws {
        try await mirror.store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: loginId, serverVersion: "36.0.0", apps: apps, capabilitiesJSON: "{}", checkedAt: 1))
    }

    /// Starts the model and waits for the recorded list.
    func load() async {
        model.start()
        #expect(await waitUntil { self.model.visibility == .shown })
    }

    func keep(_ payload: String) async throws {
        try await mirror.store.upsert(
            serverResult: ServerResultRecord(
                loginId: loginId, kind: ServerResultKind.invitations.rawValue, key: ServerResultKind.invitationsKey,
                payloadJSON: payload, fetchedAt: Int64(Date.now.timeIntervalSince1970)))
    }

    func addContact(uid: String, name: String) async throws {
        let books = try await mirror.store.syncAddressBooks(
            [AddressBookRecord(loginId: loginId, url: "/books/contacts/", displayName: "Contacts")], loginId: loginId)
        try await mirror.store.upsert(
            contact: ContactRecord(
                addressBookId: try #require(books.first?.id), href: "\(uid).vcf", uid: uid,
                vcard: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:\(uid)\r\nFN:\(name)\r\nEND:VCARD\r\n", displayName: name,
                syncedAt: 1),
            emails: [])
    }

    /// Two that are open for some weeks, one with an address.
    func keepOpen() async throws {
        let now = Int(Date.now.timeIntervalSince1970)
        try await keep(
            """
            {"status":"ready","data":[
            {"key":"a","email":"lane.kim@example.com","name":null,"createdAt":\(now - 86_400),"expiresAt":\(now + 2_505_600)},
            {"key":"b","email":null,"name":null,"createdAt":\(now - 400_000),"expiresAt":\(now + 2_192_000)}]}
            """)
    }
}

extension ShellHost {
    /// Presses the button that says `words`, as VoiceOver does.
    func pressButton(_ words: String) throws {
        let press = #selector(NSView.accessibilityPerformPress)
        let button = try #require(
            elements().first { $0.words == words && $0.element.responds(to: press) }?.element, "no \(words)")
        _ = button.perform(press)
    }
}
