// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

/// The `invitations` row and the invitation commands (ADR-0157, ADR-0285), over recorded answers.
@Suite("External invitations: fetcher")
struct InvitationsFetcherTests {
    typealias Fixture = ServerResultFetcherTests.Fixture

    static let first = "00000000-0000-4000-8000-000000000001"
    static let second = "00000000-0000-4000-8000-000000000002"
    static let list = RequestMatcher.method("GET") && .pathSuffix("/apps/contacts/ocm/invitations")

    static func fixture(apps: [String]? = ["contacts"]) async throws -> Fixture {
        let f = try await ServerResultFetcherTests.fixture()
        if let apps {
            try await f.seeded.store.save(
                serverSnapshot: ServerSnapshotRecord(
                    loginId: f.loginId, serverVersion: "36.0.0", apps: apps, capabilitiesJSON: "{}",
                    refusedFeatures: [], checkedAt: 1))
        }
        return f
    }

    static func ask(_ f: Fixture) async throws -> ServerResultPayload? {
        await f.fetcher.request(kind: .invitations, key: ServerResultKind.invitationsKey, force: true)
        await f.fetcher.settle()
        return try await f.payload(.invitations, ServerResultKind.invitationsKey)
    }

    private static func rows(_ payload: ServerResultPayload?) throws -> [[String: AnyJSON]] {
        guard case .ready(.array(let items))? = payload else { throw MissingRows() }
        return items.compactMap(\.objectValue)
    }

    private struct MissingRows: Error {}

    private static func key(ofAddress address: String?, in f: Fixture) async throws -> String {
        let rows = try rows(try await f.payload(.invitations, ServerResultKind.invitationsKey))
        return try #require(rows.first { $0.string("email") == address }?.string("key"))
    }

    // MARK: - The list

    @Test("the row has what a list shows, and not the token")
    func listIsMirroredWithoutTokens() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(Self.list, with: try .fixture("invitations-ws68.json"))

        let rows = try Self.rows(try await Self.ask(f))

        #expect(rows.count == 2)
        #expect(Set(rows.map { $0.string("email") }) == [nil, "lane@example.com"])
        #expect(rows.allSatisfy { $0.int("expiresAt") == 1_801_062_073 })
        #expect(Set(rows[0].keys) == ["key", "email", "name", "createdAt", "expiresAt"])
        let stored = try await f.seeded.store.serverResult(
            kind: ServerResultKind.invitations.rawValue, key: ServerResultKind.invitationsKey, loginId: f.loginId)
        let text = try #require(stored?.payloadJSON)
        #expect(!text.contains(Self.first))
        #expect(!text.contains(Self.second))
    }

    @Test("no open invitation is an answer, not the lack of the feature")
    func noneIsReady() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(Self.list, with: try .fixture("invitations-none-ws68.json"))
        #expect(try await Self.ask(f) == .ready(.array([])))
    }

    @Test("without the Contacts app, or before the first server check, the route is not called")
    func gate() async throws {
        for apps in [["mail"], nil] {
            let f = try await Self.fixture(apps: apps)
            #expect(try await Self.ask(f) == .empty)
            #expect(await f.transport.sendCount == 0)
        }
    }

    @Test("switched off, or missing, hides it even after a list")
    func refusalHides() async throws {
        for refusal in [try StubResponse.fixture("invitations-disabled-ws68.json", status: 403), .status(404)] {
            let f = try await Self.fixture()
            await f.transport.stubSequence(Self.list, [try .fixture("invitations-ws68.json"), refusal])
            #expect(try await Self.ask(f)?.isReady == true)
            #expect(try await Self.ask(f) == .empty)
        }
    }

    @Test("a failure keeps the last list, and hides it when there is none")
    func failure() async throws {
        // Contacts before 8.9 answers the route with its own page.
        for broken in [StubResponse.status(500), StubResponse(body: Data("<!DOCTYPE html>".utf8))] {
            let f = try await Self.fixture()
            await f.transport.stubSequence(Self.list, [try .fixture("invitations-ws68.json"), broken])
            let before = try await Self.ask(f)
            #expect(try await Self.ask(f) == before)

            let fresh = try await Self.fixture()
            await fresh.transport.stub(Self.list, with: broken)
            #expect(try await Self.ask(fresh)?.isReady == false)
        }
    }

    // MARK: - Commands

    @Test("create sends the address and the message, and the new one is in the list by then")
    func create() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(.method("POST"), with: try .fixture("invitation-created-ws68.json"))
        await f.transport.stub(Self.list, with: try .fixture("invitations-ws68.json"))

        let answer = try await f.fetcher.run(InvitationCommand.create(email: "", message: "")).get()

        #expect(answer == .created(key: try await Self.key(ofAddress: nil, in: f)))
        let body = try #require(await f.transport.requests.first?.httpBody)
        #expect(try JSONDecoder().decode([String: String].self, from: body) == ["email": "", "message": ""])
    }

    @Test("resend, send and revoke find the token by its fingerprint")
    func commandsOnOne() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(Self.list, with: try .fixture("invitations-ws68.json"))
        await f.transport.stub(.pathSuffix("/resend"), with: try .fixture("invitation-resent-ws68.json"))
        await f.transport.stub(.pathSuffix("/email"), with: try .fixture("invitation-attached-ws68.json"))
        await f.transport.stub(.method("DELETE"), with: try .fixture("invitation-revoked-ws68.json"))
        _ = try await Self.ask(f)
        let sent = try await Self.key(ofAddress: "lane@example.com", in: f)
        let linkOnly = try await Self.key(ofAddress: nil, in: f)

        #expect(try await f.fetcher.run(InvitationCommand.resend(key: sent)).get() == .done)
        #expect(
            try await f.fetcher.run(InvitationCommand.send(key: linkOnly, email: "michel@example.com", message: "Hi"))
                .get() == .done)
        #expect(try await f.fetcher.run(InvitationCommand.revoke(key: sent)).get() == .done)

        let writes = await f.transport.requests.filter { $0.httpMethod != "GET" }
        #expect(
            writes.map { "\($0.httpMethod ?? "") \($0.url?.path.split(separator: "invitations/").last ?? "")" } == [
                "PATCH \(Self.second)/resend", "PATCH \(Self.first)/email", "DELETE \(Self.second)",
            ])
        let body = try #require(writes[1].httpBody)
        #expect(
            try JSONDecoder().decode([String: String].self, from: body)
                == ["email": "michel@example.com", "message": "Hi"])
    }

    @Test("one that is no longer open is refused without touching another, and the list is read again")
    func goneInTheMeantime() async throws {
        let f = try await Self.fixture()
        await f.transport.stubSequence(
            Self.list, [try .fixture("invitations-ws68.json"), try .fixture("invitations-none-ws68.json")])
        _ = try await Self.ask(f)
        let key = try await Self.key(ofAddress: nil, in: f)

        guard case .failure(.notFound) = await f.fetcher.run(InvitationCommand.revoke(key: key)) else {
            Issue.record("expected notFound")
            return
        }
        #expect(await f.transport.requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(try await f.payload(.invitations, ServerResultKind.invitationsKey) == .ready(.array([])))
    }

    @Test("accept sends the server from the invitation, and names the new contact")
    func accept() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(.pathSuffix("/accept"), with: try .fixture("invitation-accepted-ws68.json"))
        await f.transport.stub(Self.list, with: try .fixture("invitations-none-ws68.json"))
        let invitation = try #require(InvitationReference(pasted: "\(Self.first)@http://cloud.example.org"))

        let answer = try await f.fetcher.run(InvitationCommand.accept(invitation)).get()

        #expect(answer == .accepted(contactUID: "bec05192-c2e5-4a12-8804-7b2860c4240b"))
        let request = try #require(await f.transport.requests.first)
        #expect(request.url?.path.hasSuffix("/ocm/invitations/\(Self.first)/accept") == true)
        #expect(
            try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
                == ["provider": "http://cloud.example.org"])
    }

    @Test(
        "the server's own words reach the caller",
        arguments: [
            ("invitation-address-required-ws68.json", 400, "Email address is required."),
            ("invitation-duplicate-ws68.json", 409, "An open invite already exists."),
            ("invitation-address-invalid-ws68.json", 422, "Recipient email address is invalid."),
        ])
    func serverMessage(_ fixture: String, _ status: Int, _ message: String) async throws {
        let f = try await Self.fixture()
        await f.transport.stub(.method("POST"), with: try .fixture(fixture, status: status))
        await f.transport.stub(Self.list, with: try .fixture("invitations-none-ws68.json"))

        guard
            case .failure(.server(status, let said)) = await f.fetcher.run(
                InvitationCommand.create(email: "x", message: ""))
        else {
            Issue.record("expected the server's refusal")
            return
        }
        #expect(said == message)
    }

    // MARK: - The secret

    @Test("copying answers the link and the code, and stores neither")
    func copy() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(Self.list, with: try .fixture("invitations-ws68.json"))
        _ = try await Self.ask(f)
        let key = try await Self.key(ofAddress: nil, in: f)

        let link = try await f.fetcher.copy(.link, of: key).get()
        let code = try await f.fetcher.copy(.code, of: key).get()
        let encoded = try await f.fetcher.copy(.encodedCode, of: key).get()

        #expect(Data(base64Encoded: encoded) == Data(code.utf8))
        #expect(InvitationReference(pasted: link) == InvitationReference(pasted: code))
        #expect(code.hasPrefix("\(Self.first)@"))
        let row = try await f.seeded.store.serverResult(
            kind: ServerResultKind.invitations.rawValue, key: ServerResultKind.invitationsKey, loginId: f.loginId)
        #expect(row?.payloadJSON.contains(Self.first) == false)
    }

    /// Fails as the real transport does, with the address in the error.
    private struct BrokenConnection: MailTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            throw URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: request.url as Any])
        }
    }

    @Test("a broken connection keeps its reason and loses the address, which has the token in it")
    func transportErrorHasNoToken() async throws {
        let f = try await Self.fixture()
        let fetcher = ServerResultFetcher(
            store: f.seeded.store, client: try ServerStateTest.client(BrokenConnection()),
            identity: MirrorTest.identity)
        let command = InvitationCommand.accept(
            try #require(InvitationReference(pasted: "\(Self.first)@cloud.example.org")))

        guard case .failure(let error) = await fetcher.run(command), case .transport(let cause) = error else {
            Issue.record("expected a transport failure")
            return
        }
        #expect((cause as? URLError)?.code == .timedOut)
        for text in ["\(command)", "\(error)", String(reflecting: error), "\((cause as NSError).userInfo)"] {
            #expect(!text.contains(Self.first))
        }
    }

    @Test(
        "an answer that cannot be read says so without quoting itself",
        arguments: [
            #"[{"token":18446744073709551616999,"createdAt":1}]"#, #"[{"token":"18446744073709551616999"#,
            #"{"18446744073709551616999":[{"token":1}]}"#, #"["18446744073709551616999"]"#,
        ])
    func malformedAnswerHasNoToken(_ answer: String) async throws {
        let f = try await Self.fixture()
        await f.transport.stub(Self.list, with: StubResponse(body: Data(answer.utf8)))
        for result in [
            await f.fetcher.copy(.link, of: "key").map { _ in },
            await f.fetcher.run(InvitationCommand.revoke(key: "key")).map { _ in },
        ] {
            guard case .failure(let error) = result, case .decoding(let cause, _) = error else {
                Issue.record("expected a decoding failure")
                return
            }
            for text in ["\(error)", String(reflecting: error), "\(cause)", "\((cause as NSError).userInfo)"] {
                #expect(!text.contains("18446744073709551616999"))
            }
        }
        let row = try await Self.ask(f)
        #expect(!String(describing: row).contains("18446744073709551616999"))
    }

    @Test("what an accept sends is read from the server")
    func ownDetails() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(.pathSuffix("/cloud/user"), with: try .fixture("own-details-ws68.json"))
        await f.fetcher.refreshOwnDetails()
        #expect(
            try await f.payload(.ownDetails, ServerResultKind.ownDetailsKey)
                == .ready(
                    .object([
                        "id": .string("ws68-inviter"), "name": .string("Fixture inviter"),
                        "email": .string("user@example.com"),
                    ])))
    }
}
