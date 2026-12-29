// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailStore
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_CONTACT_GROUPS_RENDER=1 xcodebuild … test \
///   -only-testing:NextcloudMailTests/ContactGroupsRenderingTests
/// ```
///
/// The files go to `ncmail-contact-groups` in the sandbox's temporary directory.
@Suite(
    "Contact groups: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_CONTACT_GROUPS_RENDER"] != nil))
@MainActor
struct ContactGroupsRenderingTests {
    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-contact-groups")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save(_ name: String, _ host: ShellHost) throws {
        let picture = try host.image()
        try #require(picture.representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    @Test func window() async throws {
        for (suffix, look) in Self.looks {
            let fixture = try await ContactGroupsFixture()
            let host = try await fixture.host(look: look)
            try save("window\(suffix)", host)
            fixture.browser.selection = Set(fixture.ids("Lane Kim", "Luke Danes", "Paris Geller"))
            try await host.settle(.milliseconds(500))
            try save("batch\(suffix)", host)
            fixture.browser.selection = Set(fixture.ids("Lane Kim", "Luke Danes", "Gil"))
            try await host.settle(.milliseconds(500))
            try save("batch-read-only\(suffix)", host)
            host.close()
        }
    }

    @Test func sheets() async throws {
        for (suffix, look) in Self.looks {
            let f = try await ContactGroupsFixture()
            try await f.loaded()
            let hepAlien = try #require(f.model.groups.first { $0.name == "Hep Alien" })
            let selected = f.model.entries.filter {
                ["Lane Kim", "Luke Danes", "Gil"].contains($0.formattedName ?? "")
            }
            let sheets: [(String, AnyView)] = [
                ("sheet-new", AnyView(ContactGroupPeopleSheet(model: f.model, group: nil))),
                ("sheet-add", AnyView(ContactGroupPeopleSheet(model: f.model, group: "Dragonfly"))),
                ("sheet-rename", AnyView(ContactGroupRenameSheet(model: f.model, group: hepAlien))),
                (
                    "sheet-batch",
                    AnyView(
                        ContactAddToGroupsSheet(
                            model: f.model, contacts: ContactsByRight(selected, books: f.model.books)))
                ),
            ]
            for (name, sheet) in sheets {
                let host = try ShellHost(f.mirror, size: CGSize(width: 440, height: 520), look: look, takesClicks: true)
                {
                    _ in AnyView(sheet.environment(f.browser).background(.background))
                }
                try await host.settle(.seconds(1))
                try save(name + suffix, host)
                if name == "sheet-rename" || name == "sheet-new" {
                    let field = try #require(host.views(NSTextField.self).first { $0.isEditable })
                    host.window.makeFirstResponder(field)
                    (field.currentEditor() as? NSTextView)?.selectAll(nil)
                    (field.currentEditor() as? NSTextView)?.insertText(
                        "Friends",
                        replacementRange: NSRange(location: 0, length: (field.stringValue as NSString).length))
                    try await host.settle(.milliseconds(500))
                    try save("\(name)-existing\(suffix)", host)
                }
                host.close()
            }
        }
    }

    /// The questions, what is said afterwards, and the scope without groups.
    @Test func moments() async throws {
        let f = try await ContactGroupsFixture()
        let host = try await f.host(.notGrouped)
        defer { host.close() }
        try save("not-grouped", host)

        await f.browser.drop(
            [.init(contactIds: f.ids("Luke Danes", "Gil", "Taylor Doose"), sessionId: f.sessionId)], on: "Friends",
            sessionId: f.sessionId)
        try await host.settle(.seconds(1))
        try save("notice", host)

        for (name, title) in [("question-delete", "Delete…"), ("question-email", "Send email")] {
            let menu = try #require(host.groupMenus().last)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: title))
            #expect(await waitUntil { host.window.attachedSheet != nil })
            try await host.settle(.seconds(1))
            let sheet = try #require(host.window.attachedSheet)
            // An alert on no display is transparent to the window server.
            let content = try #require(sheet.contentView)
            let picture = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: picture)
            try #require(picture.representation(using: .png, properties: [:]))
                .write(to: folder.appending(path: "\(name).png"))
            host.window.endSheet(sheet)
            try await host.settle(.seconds(1))
        }
    }

    /// 200 writes under way, and 200 the server refused: the main window's own footer.
    @Test func manyWrites() async throws {
        let people = (0..<200).map { ContactGroupsFixture.Person(name: "Person\($0) Kim", groups: "Band") }
        let f = try await ContactGroupsFixture(people)
        let host = try await f.host(.group("Band"))
        try await host.settle(.seconds(1))
        async let rename: Void = f.browser.renameGroup(
            "Band", to: "Hep Alien", sessionId: f.sessionId, navigation: host.session.navigation)
        if await waitUntil({ f.browser.groupWork.progress?.isShown == true }) { try save("progress", host) }
        await rename
        host.close()

        let shell = try ShellHost(f.mirror, size: CGSize(width: 1_200, height: 720))
        defer { shell.close() }
        shell.session.navigation.select(.contacts(sessionId: f.sessionId, scope: .group("Hep Alien")))
        try await shell.settle(.seconds(2))
        try save("footer-200-waiting", shell)
        shell.session.status.isOffline = true
        try await shell.settle(.seconds(1))
        try save("footer-200-offline", shell)
        shell.session.status.isOffline = false
        shell.session.status.pendingFailures = 200
        try await shell.settle(.seconds(1))
        try save("footer-200-failing", shell)
    }
}

extension ShellHost {
    /// The menus of the groups in the sidebar, from the top.
    func groupMenus() -> [NSMenu] {
        views(NSPopUpButton.self).compactMap { button -> NSMenu? in
            let willShow = NSSelectorFromString("popUpButtonCell:willShowMenu:")
            if let menu = button.menu, let filler = menu.delegate as? NSObject, filler.responds(to: willShow) {
                _ = filler.perform(willShow, with: button.cell, with: menu)
            }
            return button.menu.flatMap { $0.indexOfItem(withTitle: "Add contacts…") >= 0 ? $0 : nil }
        }
    }
}
