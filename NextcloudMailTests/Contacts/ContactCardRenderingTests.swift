// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_CONTACT_CARD_RENDER=1 xcodebuild … test \
///   -only-testing:NextcloudMailTests/ContactCardRenderingTests
/// ```
///
/// The files go to `ncmail-contact-card` in the sandbox's temporary directory.
@Suite(
    "Contact card: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_CONTACT_CARD_RENDER"] != nil))
@MainActor
struct ContactCardRenderingTests {
    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-contact-card")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save(_ host: ShellHost, _ name: String) async throws {
        try await host.settle(.seconds(1))
        try #require(try host.image().representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    @Test func cards() async throws {
        let fixture = try await ContactCardFixture()
        try await fixture.add(["UID:mia", "FN:Mia Thermopolis", "EMAIL:mia@dragonfly.example"])
        let cards: [(String, Int64)] = [
            ("full", try await fixture.add(ContactCardFixture.ada)),
            ("broken", try await fixture.add(["UID:broken", "N:Danes;Luke;;;", "TEL;TYPE=CELL,CELL:+1 555 0100"])),
            (
                "read-only",
                try await fixture.add(["UID:ro", "FN:Michel Gerard", "EMAIL:michel@inn.example"], to: fixture.shared)
            ),
            (
                "own-account",
                try await fixture.add(["UID:lorelai", "FN:Lorelai", "EMAIL:l@inn.example"], to: fixture.system)
            ),
            (
                "account",
                try await fixture.add(
                    ["UID:sookie", "FN:Sookie", "EMAIL:s@inn.example", "TEL:+1 555 0111"], to: fixture.system)
            ),
        ]
        for (suffix, look) in Self.looks {
            for (name, id) in cards {
                let size = CGSize(width: 620, height: name == "full" ? 1_500 : 620)
                let (host, browser) = try fixture.detail(size: size, look: look)
                defer { host.close() }
                browser.selection = [id]
                #expect(await waitUntil { browser.login(fixture.sessionId).hasLoaded })
                try await save(host, "card-\(name)\(suffix)")
            }
        }
    }

    @Test func editor() async throws {
        let fixture = try await ContactCardFixture()
        try await fixture.add(["UID:mia", "FN:Mia Thermopolis"])
        let id = try await fixture.add(ContactCardFixture.ada)
        for (suffix, look) in Self.looks {
            let (host, browser) = try fixture.detail(size: CGSize(width: 620, height: 2_700), look: look)
            defer { host.close() }
            browser.selection = [id]
            #expect(await waitUntil { browser.login(fixture.sessionId).hasLoaded })
            #expect(await waitUntil { Spoken.has("Edit", in: host.window) })
            try Spoken.press("Edit", in: host.window)
            try await save(host, "editor\(suffix)")

            let (new, newBrowser) = try fixture.detail(size: CGSize(width: 620, height: 900), look: look)
            defer { new.close() }
            newBrowser.beginNewContact(sessionId: fixture.sessionId, scope: .all)
            try await save(new, "new\(suffix)")
        }
    }

    /// Menus that a person opens, what Save waits for, and the sheets.
    @Test func parts() async throws {
        let fixture = try await ContactCardFixture()
        for (suffix, look) in Self.looks {
            let (new, browser) = try fixture.detail(size: CGSize(width: 620, height: 1_500), look: look)
            defer { new.close() }
            browser.beginNewContact(sessionId: fixture.sessionId, scope: .all)
            #expect(await waitUntil { Spoken.has("Add more info", in: new.window) })
            try await new.settle()
            for title in ["Website", "Location", "Line manager", "Birthday", "Spoken languages", "Time zone"] {
                let field = try #require(ContactField.allCases.first { $0.title == title })
                let menu = try new.menu(with: "Federated Cloud ID")
                if ContactField.common.contains(field) {
                    try menu.choose(title)
                } else {
                    let more = try #require(try menu.item(titled: "More Fields").submenu)
                    ShellHost.open(more)
                    try more.choose(title)
                }
                try await new.settle()
                if [.website, .location].contains(field) {
                    (new.window.firstResponder as? NSTextView)?
                        .insertText("not one", replacementRange: NSRange(location: 0, length: 0))
                }
            }
            try await save(new, "new-more\(suffix)")

            let card = try #require(
                try VCardParser.parse(
                    "BEGIN:VCARD\r\nVERSION:3.0\r\n\(ContactCardFixture.ada.joined(separator: "\r\n"))\r\nEND:VCARD\r\n"
                ).first)
            var large = card
            large.setText(String(repeating: "Long note. ", count: 300), for: "NOTE")
            for (name, card, height) in [("qr", card, 580.0), ("qr-too-large", large, 220.0)] {
                let (sheet, _) = try fixture.host(size: CGSize(width: 440, height: height), look: look) {
                    ContactQRCodeSheet(card: card, name: "Ada Forty")
                }
                defer { sheet.close() }
                try await save(sheet, "\(name)\(suffix)")
            }
            let people = ["Luke Danes", "Mia Thermopolis", "Sookie St. James"].map { ContactPerson(uid: $0, name: $0) }
            let (chooser, _) = try fixture.host(size: CGSize(width: 280, height: 180), look: look) {
                ContactPersonChooser(people: people) { _ in }
            }
            defer { chooser.close() }
            try await save(chooser, "manager\(suffix)")
        }
    }

    @Test func inMail() async throws {
        let fixture = try await ContactCardFixture()
        try await fixture.add(ContactCardFixture.ada)
        for (suffix, look) in Self.looks {
            let (host, _) = try fixture.host(size: CGSize(width: 320, height: 720), look: look) {
                ContactCardPopover(email: "ada@dragonfly.example")
            }
            defer { host.close() }
            #expect(await waitUntil { Spoken.has("Show details", in: host.window) })
            try await save(host, "popover\(suffix)")
            try Spoken.press("Show details", in: host.window)
            try await save(host, "popover-details\(suffix)")
        }
    }
}
