// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import NCMailTestSupport
import Testing

@testable import NCMailNet

/// External invitations: what the server answers, what somebody can paste, and that the token stays
/// where it belongs.
@Suite("External invitations")
struct InvitationTests {
    private static let token = "00000000-0000-4000-8000-000000000001"

    private func decoded<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try JSONDecoder().decode(type, from: try FixtureBytes.data(name))
    }

    // MARK: - Answers

    @Test func list() throws {
        let open = try decoded([ExternalInvitation].self, "invitations-ws68.json")
        #expect(open.map(\.recipientEmail) == [nil, "lane@example.com"])
        #expect(open[0].token.value == Self.token)
        #expect(open[0].createdAt == 1_798_470_073)
        #expect(open[0].expiredAt == 1_801_062_073)
        #expect(try decoded([ExternalInvitation].self, "invitations-none-ws68.json").isEmpty)
    }

    @Test func createdNamesTheSameTokenAsTheList() throws {
        let created = try decoded(InvitationCreated.self, "invitation-created-ws68.json")
        #expect(created.token == (try decoded([ExternalInvitation].self, "invitations-ws68.json"))[0].token)
    }

    @Test func acceptedNamesTheContact() throws {
        let accepted = try decoded(InvitationAccepted.self, "invitation-accepted-ws68.json")
        #expect(accepted.contactUID == "bec05192-c2e5-4a12-8804-7b2860c4240b")
        let odd = try JSONDecoder().decode(InvitationAccepted.self, from: Data(#"{"contact":"/a/b?c"}"#.utf8))
        #expect(odd.contactUID == nil)
    }

    @Test func ownDetails() throws {
        let details = try decoded(OCSResponse<OwnDetails>.self, "own-details-ws68.json").data
        #expect(details.id == "ws68-inviter")
        #expect(details.displayName == "Fixture inviter")
        #expect(details.email == "user@example.com")
    }

    // MARK: - Pasting

    @Test(arguments: [
        "https://cloud.example.org/index.php/apps/contacts/wayf?token=\(token)&providerDomain=cloud.example.org",
        "  https://hub.example.net/wayf?providerDomain=cloud.example.org&token=\(token)\n",
        "https://hub.example.net/wayf?token=\(token)&provider=https%3A%2F%2FCloud.Example.org%2F",
        "\(token)@cloud.example.org",
        "\(token)@https://cloud.example.org",
        Data("\(token)@cloud.example.org".utf8).base64EncodedString(),
        Data("\(token)@cloud.example.org".utf8).base64EncodedString().trimmingCharacters(in: ["="]),
        Data("https://hub.example.net/?token=\(token)&providerDomain=cloud.example.org".utf8).base64EncodedString(),
    ])
    func readsLinksAndCodes(_ text: String) throws {
        let invitation = try #require(InvitationReference(pasted: text))
        #expect(invitation.server == "cloud.example.org")
        #expect(invitation.token.value == Self.token)
    }

    @Test(arguments: [
        ("abc@http://cloud.example.org", "http://cloud.example.org"),
        ("abc@cloud.example.org:8443", "cloud.example.org:8443"),
        ("abc@cloud.example.org/nextcloud/", "cloud.example.org/nextcloud"),
        // Two letters of this one are Cyrillic.
        ("abc@\u{0430}pple.example.\u{043E}rg", "xn--pple-43d.example.xn--rg-emc"),
    ])
    func showsTheServerAsItIs(_ text: String, _ server: String) throws {
        #expect(InvitationReference(pasted: text)?.server == server)
    }

    @Test(arguments: [
        "", "   ", "hello", "@", "abc@", "@cloud.example.org", "abc", "not base64 at all!",
        // A link without a token, and one that does not say whose it is.
        "https://cloud.example.org/index.php/apps/contacts/wayf?providerDomain=cloud.example.org",
        "https://cloud.example.org/index.php/apps/contacts/wayf?token=abc",
        "https://cloud.example.org/?token=&providerDomain=cloud.example.org",
        // Not the web.
        "ftp://cloud.example.org/?token=abc&providerDomain=cloud.example.org",
        "javascript://cloud.example.org/?token=abc&providerDomain=cloud.example.org",
        "file:///etc/passwd?token=abc&providerDomain=cloud.example.org",
        "abc@ftp://cloud.example.org", "abc@javascript:alert(1)", "abc@file:///etc/passwd",
        // Not a server, or more than one.
        "abc@https://", "abc@cloud example.org", "abc@cloud.example.org?x=1", "abc@cloud.example.org#x",
        "https://hub.example.net/?token=abc&providerDomain=user%3Asecret%40cloud.example.org",
        // Would be another path on our own server.
        "..@cloud.example.org", "a/../../b@cloud.example.org", "a b@cloud.example.org", "a\\b@cloud.example.org",
    ])
    func refusesTheRest(_ text: String) {
        #expect(InvitationReference(pasted: text) == nil)
    }

    // MARK: - Passing on

    @Test func copiesWhatWebContactsCopies() throws {
        let token = InvitationToken(Self.token)
        let server = try #require(URL(string: "https://cloud.example.org:8443/nextcloud"))
        #expect(
            try token.link(server: server)
                == "https://cloud.example.org:8443/nextcloud/index.php/apps/contacts/wayf?token=\(Self.token)"
                + "&providerDomain=cloud.example.org%3A8443")
        #expect(token.code(server: server) == "\(Self.token)@cloud.example.org:8443")
        #expect(
            token.encodedCode(server: server)
                == Data("\(Self.token)@cloud.example.org:8443".utf8).base64EncodedString())
        // Whoever gets them can read them.
        for text in [try token.link(server: server), token.code(server: server), token.encodedCode(server: server)] {
            let read = try #require(InvitationReference(pasted: text))
            #expect(read.token == token)
            #expect(read.server == "cloud.example.org:8443")
        }
    }

    // MARK: - The secret

    @Test func nothingPrintsTheToken() throws {
        let open = try decoded([ExternalInvitation].self, "invitations-ws68.json")
        let pasted = try #require(InvitationReference(pasted: "\(Self.token)@cloud.example.org"))
        for value in [open[0].token, open[0], open, pasted] as [Any] {
            var dumped = ""
            dump(value, to: &dumped)
            for text in ["\(value)", String(reflecting: value), dumped] {
                #expect(!text.contains(Self.token))
            }
        }
        #expect(!open[0].token.fingerprint.contains(Self.token))
        #expect(open[0].token.fingerprint != open[1].token.fingerprint)
    }

    @Test func theEndpointNameHasNoToken() throws {
        let token = InvitationToken("a+b c")
        let endpoint = Endpoint<EmptyResponse>.resendInvitation(token)
        #expect(endpoint.name == "invitations.resend")
        #expect(endpoint.encodedPath == "index.php/apps/contacts/ocm/invitations/a%2Bb%20c/resend")
    }
}
