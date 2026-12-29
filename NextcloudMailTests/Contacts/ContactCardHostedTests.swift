// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailStore
import SwiftUI
import Testing

@testable import NextcloudMail

/// The detail pane in a window, pressed and typed into, over a queue without a network.
@Suite("Contact card and editor, hosted", .serialized)
@MainActor
struct ContactCardHostedTests {
    private func open(
        _ id: Int64, in fixture: ContactCardFixture, showing text: String
    ) async throws -> (host: ShellHost, browser: ContactsBrowser) {
        let (host, browser) = try fixture.detail(size: CGSize(width: 620, height: 1_600))
        browser.selection = [id]
        try #require(await waitUntil { browser.login(fixture.sessionId).hasLoaded && host.says(text) })
        return (host, browser)
    }

    private func editor(_ id: Int64, in fixture: ContactCardFixture) async throws -> ShellHost {
        let (host, _) = try await open(id, in: fixture, showing: "Edit")
        try Spoken.press("Edit", in: host.window)
        try #require(await waitUntil { host.says("Add more info") })
        return host
    }

    /// The text being edited, which has the keyboard.
    private func typing(_ host: ShellHost) -> NSTextView? { host.window.firstResponder as? NSTextView }

    // MARK: - The card

    @Test func aRowIsHeardWithItsTitleTypeAndValue() async throws {
        let fixture = try await ContactCardFixture()
        let (host, _) = try await open(
            try await fixture.add(ContactCardFixture.ada), in: fixture, showing: "Phone, Work mobile")
        defer { host.close() }
        let words = host.elements().map(\.words)
        for row in [
            "Phone, Work mobile, +49 30 1234567", "Email, Boat house, ada@boat.example", "Birthday, 14 February",
            "Website, dragonfly.example", "Pronouns, she/her", "Location, 52.52, 13.405",
        ] { #expect(words.contains { $0.contains(row) }, "\(row)") }
        #expect(host.says("Last modified"))
        #expect(host.says("View profile") && !host.says("Talk"))
    }

    @Test func pagesOfTheServerAreForItsAccounts() async throws {
        let fixture = try await ContactCardFixture()
        let sookie = try await fixture.add(["UID:sookie", "FN:Sookie", "TEL:1"], to: fixture.system)
        let me = try await fixture.add(["UID:lorelai", "FN:Lorelai"], to: fixture.system)
        let (host, browser) = try await open(sookie, in: fixture, showing: "Sookie")
        defer { host.close() }
        #expect(await waitUntil { host.says("Talk") })
        #expect(!host.says("Edit profile"))
        browser.selection = [me]
        #expect(await waitUntil { host.says("Edit profile") })
        #expect(!host.says("Talk") && !host.says("read-only"))

        // A server without Talk.
        try await fixture.mirror.store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: fixture.loginId, serverVersion: "36.0.0", apps: ["dav"], capabilitiesJSON: "{}", checkedAt: 1))
        browser.selection = [sookie]
        #expect(await waitUntil { host.says("Sookie") && !host.says("Talk") })
    }

    @Test func aRepairIsOfferedAndSavedOnlyWhenAsked() async throws {
        let fixture = try await ContactCardFixture()
        let id = try await fixture.add(["UID:broken", "N:Danes;Luke;;;", "TEL;TYPE=CELL,CELL:1"])
        let (host, _) = try await open(id, in: fixture, showing: "This contact can be repaired")
        defer { host.close() }
        try await host.settle(.milliseconds(500))
        #expect(try await fixture.queue.pendingDAVWrites(loginId: fixture.loginId).isEmpty)
        #expect(try await fixture.card(id).formattedName == nil)

        try Spoken.press("Save the repaired contact", in: host.window)
        #expect(await waitUntil { !host.says("This contact can be repaired") })
        let card = try await fixture.card(id)
        #expect(card.formattedName == "Luke Danes")
        #expect(card.property("TEL")?.serializedLine == "TEL;TYPE=CELL:1")
        #expect(try await fixture.queue.pendingDAVWrites(loginId: fixture.loginId).count == 1)
    }

    @Test func aReadOnlyCardIsNotOfferedARepair() async throws {
        let fixture = try await ContactCardFixture()
        let id = try await fixture.add(["UID:broken", "N:Danes;Luke;;;"], to: fixture.shared)
        let (host, _) = try await open(id, in: fixture, showing: "shared read-only by Sookie")
        defer { host.close() }
        #expect(!host.says("This contact can be repaired"))
    }

    // MARK: - The editor

    @Test func aContactIsEditedByKeyboardAlone() async throws {
        let fixture = try await ContactCardFixture()
        let id = try await fixture.add(["UID:a", "FN:Ada"])
        let host = try await editor(id, in: fixture)
        defer { host.close() }
        // The name has the keyboard.
        try #require(
            await waitUntil { typing(host)?.string == "Ada" },
            "\(String(describing: host.window.firstResponder)) \(typing(host)?.string ?? "-")")
        typing(host)?.insertText("Ada Forty", replacementRange: NSRange(location: 0, length: 3))

        // Return adds the group that was typed, and does not save.
        let group = try #require(
            host.views(NSTextField.self).filter(\.isEditable)
                .min { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY })
        host.window.makeFirstResponder(group)
        typing(host)?.insertText("Inn", replacementRange: NSRange(location: 0, length: 0))
        try host.key(36, "\r")
        #expect(await waitUntil { host.says("Inn") && group.stringValue.isEmpty })
        #expect(try await fixture.queue.pendingDAVWrites(loginId: fixture.loginId).isEmpty)

        // A field that is added gets the keyboard.
        try host.menu(with: "Federated Cloud ID").choose("Website")
        try #require(await waitUntil { typing(host).map { $0.string.isEmpty && $0.delegate !== group } == true })
        typing(host)?.insertText("not a site", replacementRange: NSRange(location: 0, length: 0))
        #expect(await waitUntil { host.says("This is not a web address") })
        try host.key(36, "\r")
        try await host.settle()
        #expect(try await fixture.queue.pendingDAVWrites(loginId: fixture.loginId).isEmpty)

        let text = try #require(typing(host))
        text.insertText("ada.example", replacementRange: NSRange(location: 0, length: text.string.utf16.count))
        #expect(await waitUntil { !host.says("This is not a web address") })
        try host.key(36, "\r")
        #expect(await waitUntil { !host.says("Add more info") })
        let card = try await fixture.card(id)
        #expect(card.formattedName == "Ada Forty" && card.property("URL")?.rawValue == "https://ada.example")
        #expect(card.categories == ["Inn"])
        #expect(try await fixture.queue.pendingDAVWrites(loginId: fixture.loginId).count == 1)
    }

    @Test func aLineIsHeardWithItsTypeInTheEditor() async throws {
        let fixture = try await ContactCardFixture()
        let host = try await editor(try await fixture.add(ContactCardFixture.ada), in: fixture)
        defer { host.close() }
        let words = host.elements().map(\.words)
        for row in [
            "Type of Phone", "Phone, Work mobile, +49 30 1234567", "Label of Email", "Email, Boat house",
            "Address, Home, City, Stars Hollow", "Remove Phone, Work mobile", "Birthday without a year",
            "Line manager, Mia Thermopolis",
        ] { #expect(words.contains { $0.contains(row) }, "\(row)") }
    }

    /// A sync can bring another version while the editor is open. Saving goes out over the version the edit
    /// was made from, so the server refuses it and the queue joins the two.
    @Test func savingGoesOverTheCardTheEditStartedFrom() async throws {
        let fixture = try await ContactCardFixture()
        let id = try await fixture.add(["UID:a", "FN:Ada", "TITLE:Cook"])
        let host = try await editor(id, in: fixture)
        defer { host.close() }
        try #require(
            await waitUntil { typing(host)?.string == "Ada" },
            "\(String(describing: host.window.firstResponder)) \(typing(host)?.string ?? "-")")
        typing(host)?.insertText(" F.", replacementRange: NSRange(location: 3, length: 0))
        var newer = try #require(try await fixture.mirror.store.contact(id: id))
        newer.etag = "2"
        newer.vcard = newer.vcard.replacingOccurrences(of: "TITLE:Cook", with: "TITLE:Chef")
        try await fixture.mirror.store.upsert(contact: newer)
        try await host.settle()
        try Spoken.press("Save", in: host.window)
        #expect(await waitUntil { !host.says("Add more info") })
        let write = try #require(try await fixture.queue.pendingDAVWrites(loginId: fixture.loginId).first)
        #expect(write.payload.etag == "1" && write.payload.editedProperties == ["FN"])
        #expect(write.payload.before.body?.contains("TITLE:Cook") == true)
    }

    // MARK: - In mail

    @Test func thePersonInMailShowsTheSameDetailsReadOnly() async throws {
        let fixture = try await ContactCardFixture()
        try await fixture.add(ContactCardFixture.ada)
        let (host, _) = try fixture.host(size: CGSize(width: 320, height: 800)) {
            ContactCardPopover(email: "ada@dragonfly.example")
        }
        defer { host.close() }
        try #require(await waitUntil { host.says("Show details") })
        #expect(!host.says("Pronouns"))
        try Spoken.press("Show details", in: host.window)
        #expect(await waitUntil { host.says("Pronouns, she/her") && host.says("Coffee, always.") })
        #expect(host.views(NSTextField.self).allSatisfy { !$0.isEditable })
    }
}
