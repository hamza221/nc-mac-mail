// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailNet
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

@Suite("External invitations", .serialized)
@MainActor
struct InvitationsModelTests {
    // MARK: - What shows

    @Test func nothingShowsBeforeTheServerWasChecked() async throws {
        let f = try await InvitationsFixture(apps: nil)
        // A list that some earlier version, or another server at this address, left behind.
        try await f.keepOpen()
        f.model.start()
        #expect(await waitUntil { !f.model.invitations.isEmpty })
        #expect(f.model.visibility == .unknown)
        #expect(await f.server.sent.isEmpty)
    }

    @Test func aServerWithoutTheAppIsNotAsked() async throws {
        let f = try await InvitationsFixture(apps: ["mail"])
        f.model.start()
        #expect(await waitUntil { f.model.visibility == .hidden })
        #expect(await f.server.sent.isEmpty)
    }

    @Test(arguments: [
        ("invitations-disabled-ws68.json", 403), ("invitation-gone-ws68.json", 404), ("absence-ws60.json", 200),
    ])
    func aRefusalHides(_ fixture: String, _ status: Int) async throws {
        let f = try await InvitationsFixture()
        await f.server.answer("GET invitations", fixture, status: status)
        f.model.start()
        #expect(await waitUntil { f.model.visibility == .hidden })
    }

    @Test func theListShowsAndLeavesWithTheApp() async throws {
        let f = try await InvitationsFixture()
        await f.load()
        #expect(f.model.invitations.count == 2)
        try await f.check(apps: [])
        #expect(await waitUntil { f.model.visibility == .hidden })
    }

    @Test func oneThatExpiredSinceIsNotShown() async throws {
        let f = try await InvitationsFixture()
        // Whether or not it is asked, the row stays.
        await f.server.answer("GET invitations", "invitation-gone-ws68.json", status: 500)
        try await f.keep(
            """
            {"status":"ready","data":[
            {"key":"a","email":"a@example.com","name":null,"createdAt":1,"expiresAt":2},
            {"key":"b","email":null,"name":null,"createdAt":1,"expiresAt":null}]}
            """)
        f.model.start()
        #expect(await waitUntil { f.model.visibility == .shown })
        #expect(f.model.invitations.map(\.key) == ["b"])
    }

    /// Removed and signed in again without a relaunch: the model is the same and the row is another.
    @Test func anAccountThatComesAgainShowsItsList() async throws {
        let f = try await InvitationsFixture()
        await f.load()
        f.model.selection = f.model.invitations.first?.key
        try await f.signInAgain {
            #expect(await waitUntil { f.model.visibility == .unknown })
            #expect(f.model.invitations.isEmpty && f.model.selection == nil)
        }
        #expect(await waitUntil { f.model.invitations.count == 2 })
        #expect(f.model.visibility == .shown)
        #expect(await f.model.sender()?.name == "Fixture inviter")
    }

    // MARK: - Commands

    @Test func aNewOneIsSelected() async throws {
        let f = try await InvitationsFixture()
        await f.server.answer("GET invitations", "invitations-none-ws68.json")
        await f.load()
        await f.server.answer("GET invitations", "invitations-ws68.json")
        try await f.model.create(email: "", message: "not sent without an address")
        #expect(await waitUntil { f.model.selected != nil })
        #expect(f.model.selected?.title == "Link only")
    }

    @Test func revokingClearsTheSelection() async throws {
        let f = try await InvitationsFixture()
        await f.load()
        let invitation = try #require(f.model.invitations.first)
        f.model.selection = invitation.key
        try await f.model.revoke(invitation)
        #expect(f.model.selection == nil)
    }

    @Test func aRefusalIsInTheServersWords() async throws {
        let f = try await InvitationsFixture()
        await f.load()
        await f.server.answer("POST invitations", "invitation-duplicate-ws68.json", status: 409)
        await #expect(throws: InvitationRefusal("An open invite already exists.")) {
            try await f.model.create(email: "lane@example.com", message: "")
        }
    }

    @Test func otherFailuresHaveASentence() {
        let gone = "This invitation is no longer open. It was accepted or revoked, or it has expired."
        #expect(InvitationRefusal(MailError.notFound).text == gone)
        #expect(InvitationRefusal(MailError.notFound, accepting: true).text != gone)
        let errors: [MailError] = [
            .transport(URLError(.timedOut)), .forbidden, .rateLimited(retryAfter: nil), .unauthorized,
            .server(status: 500, message: nil),
        ]
        #expect(Set(errors.map { InvitationRefusal($0).text }).count == errors.count)
    }

    @Test func acceptingSyncsTheContacts() async throws {
        let f = try await InvitationsFixture()
        await f.load()
        let invitation = try #require(InvitationReference(pasted: "abc@cloud.example.org"))
        try await f.model.accept(invitation)
        #expect(f.contactSyncs == 1)
        #expect(
            f.model.accepted
                == .init(server: "cloud.example.org", contactUID: "bec05192-c2e5-4a12-8804-7b2860c4240b"))
    }

    @Test func aRefusedAcceptSyncsNothing() async throws {
        let f = try await InvitationsFixture()
        await f.load()
        await f.server.answer("PATCH accept", "invitation-own-ws68.json", status: 400)
        let invitation = try #require(InvitationReference(pasted: "abc@cloud.example.org"))
        await #expect(throws: InvitationRefusal.self) { try await f.model.accept(invitation) }
        #expect(f.contactSyncs == 0)
        #expect(f.model.accepted == nil)
    }

    // MARK: - What an accept sends

    @Test func theSenderIsWhatTheServerSends() async throws {
        let f = try await InvitationsFixture()
        await f.load()
        let sender = try #require(await f.model.sender())
        #expect(sender.cloudId == "ws68-inviter@cloud0.example.invalid")
        #expect(sender.name == "Fixture inviter")
        #expect(sender.email == "user@example.com")
    }

    @Test func aPortIsNotPartOfTheCloudId() throws {
        let row = try ServerResultPayload(
            payloadJSON: #"{"status":"ready","data":{"id":"lane","name":"Lane Kim","email":null}}"#)
        let sender = try #require(InvitationSender(row, server: "https://cloud.example.org:8443/nextcloud"))
        #expect(sender.cloudId == "lane@cloud.example.org")
        #expect(sender.email == nil)
    }

    @Test func theEmailPreviewHasTheMessageOnlyWhenThereIsOne() {
        let plain = InvitationEmailPreview.text(name: "Lane Kim", message: " \n")
        #expect(plain.hasPrefix("Lane Kim invites you to exchange contact information."))
        #expect(!plain.contains("Message:"))
        #expect(
            InvitationEmailPreview.text(name: "Lane Kim", message: "Hi\nthere\n").contains("Message: Hi\nthere\n\n"))
    }

    // MARK: - On screen

    private func host(_ content: some View) async throws -> ShellHost {
        try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: CGSize(width: 520, height: 520),
            takesClicks: true
        ) { _ in AnyView(content.frame(width: 520, height: 520, alignment: .top)) }
    }

    @Test func acceptingAsksBeforeItSends() async throws {
        let f = try await InvitationsFixture()
        await f.load()
        let pasted = "\(InvitationServer.firstToken)@cloud.example.org"
        let host = try await host(AcceptInvitationSheet(model: f.model, pasted: pasted))
        defer { host.close() }
        try await host.settle()
        try host.pressButton("Continue")
        #expect(await waitUntil { host.says("ws68-inviter@cloud0.example.invalid") })
        for words in ["cloud.example.org", "Fixture inviter", "user@example.com"] { #expect(host.says(words)) }
        #expect(!host.says(InvitationServer.firstToken))
        #expect(await !f.server.sent.contains("PATCH accept"))

        try host.pressButton("Accept")
        #expect(await waitUntil { f.model.accepted != nil })
        #expect(await f.server.sent.contains("PATCH accept"))
    }

    @Test func aPasteThatIsNoneIsRefusedHere() async throws {
        let f = try await InvitationsFixture()
        await f.load()
        let before = await f.server.sent
        let host = try await host(
            AcceptInvitationSheet(model: f.model, pasted: "ftp://example.org/?token=a&provider=b"))
        defer { host.close() }
        try await host.settle()
        try host.pressButton("Continue")
        #expect(await waitUntil { host.says("This is not an invitation.") })
        #expect(await f.server.sent == before)
    }

    @Test func copyingPutsItOnThePasteboardOnly() async throws {
        let f = try await InvitationsFixture()
        await f.load()
        let invitation = try #require(f.model.invitations.first { $0.email == nil })
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ws68-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let host = try await host(InvitationDetail(model: f.model, invitation: invitation, pasteboard: pasteboard))
        defer { host.close() }
        try await host.settle()
        try host.pressButton("Copy code")
        #expect(await waitUntil { pasteboard.string(forType: .string) != nil })
        #expect(
            pasteboard.string(forType: .string) == "\(InvitationServer.firstToken)@cloud0.example.invalid")
        #expect(await waitUntil { host.says("Code copied") })
        #expect(!host.says(InvitationServer.firstToken))
    }

    @Test func theNewContactCanBeShown() async throws {
        let f = try await InvitationsFixture()
        try await f.keepOpen()
        let host = try ShellHost(f.mirror)
        defer { host.close() }
        let navigation = host.session.navigation
        navigation.select(.contacts(sessionId: f.sessionId, scope: .invitations))
        InvitationsModels.model(f.sessionId, session: host.session).accepted = .init(
            server: "cloud.example.org", contactUID: "ws68-card")
        #expect(await waitUntil { Spoken.has("The new contact arrives with the next sync.", in: host.window) })
        try await f.addContact(uid: "ws68-card", name: "Lane Kim")
        #expect(await waitUntil { Spoken.has("Lane Kim is in your contacts now.", in: host.window) })
        try Spoken.press("Show contact", in: host.window)
        #expect(await waitUntil { navigation.selection == .contacts(sessionId: f.sessionId, scope: .all) })
        #expect(
            await waitUntil {
                Spoken.has("Lane Kim", in: host.window) && !Spoken.has("No contact selected", in: host.window)
            })
    }

    @Test func theWindowGoesToAllContactsWhenTheyAreSwitchedOff() async throws {
        let f = try await InvitationsFixture()
        try await f.keepOpen()
        let host = try ShellHost(f.mirror)
        defer { host.close() }
        let navigation = host.session.navigation
        navigation.select(.contacts(sessionId: f.sessionId, scope: .invitations))
        #expect(await waitUntil { Spoken.has("lane.kim@example.com", in: host.window) })
        #expect(navigation.selection == .contacts(sessionId: f.sessionId, scope: .invitations))
        try await f.keep(#"{"status":"empty"}"#)
        #expect(await waitUntil { navigation.selection == .contacts(sessionId: f.sessionId, scope: .all) })
        #expect(await waitUntil { !Spoken.has("External invitations", in: host.window) })
    }
}
