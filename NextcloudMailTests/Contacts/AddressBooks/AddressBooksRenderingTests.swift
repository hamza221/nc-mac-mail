// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_BOOKS_RENDER=1 xcodebuild … test -only-testing:NextcloudMailTests/AddressBooksRenderingTests
/// ```
///
/// The files go to `ncmail-books` in the sandbox's temporary directory.
@Suite(
    "Address books: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_BOOKS_RENDER"] != nil))
@MainActor
struct AddressBooksRenderingTests {
    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-books")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save(_ host: ShellHost, _ name: String) throws {
        try #require(try host.image().representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    private func save(
        _ name: String, _ look: ShellHost.Look, _ scene: BooksScene, size: CGSize,
        _ content: some View, then: (ShellHost) async throws -> Void = { _ in }
    ) async throws {
        try await scene.ready()
        let host = try ShellHost(scene.mirror, size: size, look: look, takesClicks: true) { _ in
            AnyView(
                content.environment(scene.browser).frame(width: size.width, height: size.height, alignment: .top)
                    .background(.background))
        }
        defer { host.close() }
        try await host.settle(.milliseconds(700))
        try await then(host)
        try save(host, name)
    }

    @Test func books() async throws {
        for (suffix, look) in Self.looks {
            let scene = try await BooksScene()
            for person in ["sookie", "luke"] {
                try await scene.queue.contacts.share(
                    try #require(scene.books[1].id), with: "principal:principals/users/\(person)", canWrite: false)
            }
            try await save(
                "books\(suffix)", look, scene, size: CGSize(width: 560, height: 560),
                AddressBooksSheet(sessionId: scene.sessionId))
        }
    }

    @Test func sharing() async throws {
        for (suffix, look) in Self.looks {
            let scene = try await BooksScene()
            let (store, id) = (scene.mirror.store, try #require(scene.books[1].id))
            let rows: [(String, String, Bool, AddressBookShareRecord.PendingChange?)] = [
                ("users/luke", "Luke Danes", true, nil), ("groups/kitchen", "Kitchen", false, nil),
                ("users/michel", "Michel Gerard", false, .removing), ("users/kirk", "Kirk Gleason", false, .saving),
            ]
            for row in rows {
                try await store.setAddressBookShare(
                    AddressBookShareRecord(
                        addressBookId: id, principal: "principal:principals/\(row.0)", displayName: row.1,
                        canWrite: row.2, pendingChange: row.3),
                    principal: "principal:principals/\(row.0)", addressBookId: id)
            }
            let refused = "principal:principals/users/taylor"
            try await scene.queue.contacts.share(id, with: refused, displayName: "Taylor Doose", canWrite: false)
            let operation = try #require(try await store.pendingOperations(loginId: scene.loginId).last?.id)
            try await store.reschedule(ids: [operation], attempts: 5, nextAttemptAt: .max, lastError: "refused")
            let model = AddressBookSharing(scene.books[1], store: store, queue: scene.queue, drainer: nil)
            try await save(
                "sharing\(suffix)", look, scene, size: CGSize(width: 520, height: 380),
                AddressBookShareSheet(sessionId: scene.sessionId, model: model))
        }
        let scene = try await BooksScene()
        let model = AddressBookSharing(scene.books[0], store: scene.mirror.store, queue: scene.queue, drainer: nil)
        try await save(
            "sharing-nobody", .init(), scene, size: CGSize(width: 520, height: 200),
            AddressBookShareSheet(sessionId: scene.sessionId, model: model))
    }

    @Test func importing() async throws {
        let size = CGSize(width: 540, height: 460)
        let inbox = folder.appending(path: "files")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        func file(_ name: String, _ text: String) throws -> URL {
            let url = inbox.appending(path: name)
            try Data(text.utf8).write(to: url)
            return url
        }
        for (suffix, look) in Self.looks {
            let scene = try await BooksScene()
            let urls = [
                try file(
                    "Town meeting.vcf",
                    ["luke-danes", "lane-kim", "miss-patty", "babette"].map { BooksScene.card($0, $0) }.joined()
                        + "BEGIN:VCARD\r\nbroken\r\nEND:VCARD\r\n"),
                try file("Suppliers 2026.json", #"["vcard",[["fn",{},"text","Fran Weston"],["uid",{},"text","f"]]]"#),
                try file("menu.xml", "<menu/>"),
            ]
            let queue = scene.queue
            let model = ContactImportModel(
                logins: ContactImportLogin.all([
                    AccountSession(
                        server: try #require(URL(string: scene.mirror.identities[0].serverURL)),
                        credentials: Credentials(
                            server: try #require(URL(string: scene.mirror.identities[0].serverURL)),
                            loginName: "lorelai", appPassword: "x"))
                ]), preferred: scene.sessionId, store: scene.mirror.store, queue: { _ in queue })
            try await save(
                "import\(suffix)", look, scene, size: size, ContactImportView(model: model, files: urls)
            ) { host in
                try await model.choose(.new(login: scene.sessionId), for: #require(model.files.dropFirst().first?.id))
                try await host.settle(.milliseconds(400))
                try self.save(host, "import-files\(suffix)")
                model.start()
                await model.finish()
                try await host.settle(.milliseconds(400))
            }
        }
    }

    @Test func merging() async throws {
        for (suffix, look) in Self.looks {
            let scene = try await BooksScene()
            let (one, two) = try await scene.pair()
            // Taller than the sheet, so that the picture shows all of it.
            try await save(
                "merge\(suffix)", look, scene, size: CGSize(width: 580, height: 620),
                ContactMergeSheet(sessionId: scene.sessionId, first: one, second: two)
            ) { host in
                try self.save(host, "merge-top\(suffix)")
                for scroll in host.views(NSScrollView.self) {
                    guard let document = scroll.documentView else { continue }
                    let end = max(0, document.frame.height - scroll.contentView.bounds.height)
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? end : 0))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
                try await host.settle(.milliseconds(300))
            }
        }
    }

    @Test func settings() async throws {
        for (suffix, look) in Self.looks {
            let scene = try await BooksScene()
            try await scene.mirror.store.save(
                serverSnapshot: ServerSnapshotRecord(
                    loginId: scene.loginId, serverVersion: "36.0.0", apps: ["contacts"], capabilitiesJSON: "{}",
                    checkedAt: 1))
            try await scene.mirror.store.setPreference(
                key: ContactWriter.socialPicturesKey, value: "yes", loginId: scene.loginId, fetchedAt: 1)
            try await save(
                "settings\(suffix)", look, scene, size: CGSize(width: 440, height: 180),
                ContactsSettingsView(sessionId: scene.sessionId))
        }
        let scene = try await BooksScene()
        try await save(
            "settings-without-the-app", .init(), scene, size: CGSize(width: 440, height: 140),
            ContactsSettingsView(sessionId: scene.sessionId))
    }

    @Test func waiting() async throws {
        for (suffix, look) in Self.looks {
            let scene = try await BooksScene()
            let store = scene.mirror.store
            let contacts = try await store.contacts(addressBookId: try #require(scene.books[0].id))
            let suppliers = try #require(scene.books[1].id)
            _ = try await scene.queue.contacts.move(contacts.compactMap(\.id), to: suppliers)
            for name in ["Taylor Doose", "Jackson Belleville"] {
                let contact = try #require(
                    try await store.contacts(addressBookId: suppliers)
                        .first { $0.displayName == name })
                try await ContactsActions(loginId: scene.loginId, store: store, queue: scene.queue)
                    .delete([contact], books: scene.books)
            }
            let rows = try await store.pendingOperations(loginId: scene.loginId)
            for (row, reason) in zip(rows, ["duplicate", "duplicate", "refused", "changedSinceCopied"]) {
                try await store.reschedule(
                    ids: [try #require(row.id)], attempts: 5, nextAttemptAt: .max, lastError: reason)
            }
            let changes = ContactChanges(store: store, patience: .zero) { _ in nil }
            try await save(
                "waiting\(suffix)", look, scene, size: CGSize(width: 500, height: 440),
                ContactChangesSheet(changes: changes))
            let host = try ShellHost(scene.mirror, look: look)
            defer { host.close() }
            host.session.navigation.select(.contacts(sessionId: scene.sessionId, scope: .all))
            try await host.settle(.milliseconds(4_500))
            try save(host, "window-waiting\(suffix)")
        }
    }
}

/// A login with the books, contacts and shares the pictures show. Nothing is sent.
@MainActor
struct BooksScene {
    let mirror: ShellMirror
    let browser: ContactsBrowser
    let queue: MutationQueue
    let sessionId: String
    let loginId: Int64
    var books: [AddressBookRecord]

    static func card(_ uid: String, _ name: String, _ lines: [String] = []) -> String {
        (["BEGIN:VCARD", "VERSION:3.0", "UID:\(uid)", "FN:\(name)"] + lines + ["END:VCARD", ""])
            .joined(separator: "\r\n")
    }

    init() async throws {
        mirror = try await ShellMirror.seed(calendars: false, messages: 3)
        let identity = mirror.identities[0]
        let store = mirror.store
        loginId = try #require(try await store.ensureLogin(identity).id)
        sessionId = AccountSession.identifier(server: identity.serverURL, loginName: identity.loginName)
        let home = "\(identity.serverURL)/remote.php/dav/addressbooks/users/lorelai/"
        books = try await store.syncAddressBooks(
            [
                AddressBookRecord(loginId: loginId, url: home + "contacts/", displayName: "Contacts", position: 0),
                AddressBookRecord(
                    loginId: loginId, url: home + "suppliers/", displayName: "Suppliers", position: 1,
                    bookDescription: "Everybody who brings something to the inn"),
                AddressBookRecord(
                    loginId: loginId, url: home + "band_shared_by_lane/", displayName: "Hep Alien",
                    sharedBy: "principals/users/lane.kim", position: 2),
                AddressBookRecord(
                    loginId: loginId, url: home + "old/", displayName: "Old guests", isEnabled: false, position: 3),
                AddressBookRecord(
                    loginId: loginId, url: home + "z-app-generated--contactsinteraction--recent/",
                    displayName: "Recently contacted", isReadOnly: true, canRemoveCards: true, position: 4),
            ], loginId: loginId)
        let client = DAVClient(
            server: try #require(URL(string: identity.serverURL)),
            credentials: BasicCredentials(loginName: "lorelai", appPassword: "x"))
        let queue = MutationQueue(
            store: store, configuration: .init(dav: ContactWriteHandler(store: store, client: client)))
        self.queue = queue
        browser = ContactsBrowser(store: store, queue: { _ in queue })
        let people: [(Int, String, [String])] = [
            (0, "Luke Danes", ["CATEGORIES:Diner,Friends"]), (0, "Lane Kim", ["CATEGORIES:Friends"]),
            (0, "Kirk Gleason", []), (1, "Jackson Belleville", ["ORG:Belleville Farm"]), (1, "Taylor Doose", []),
            (2, "Zack Van Gerbig", ["CATEGORIES:Band"]), (2, "Brian Fuller", ["CATEGORIES:Band"]),
            (4, "Christopher Hayden", []),
        ]
        for (book, name, lines) in people {
            try await add(name, to: book, lines)
        }
    }

    @discardableResult
    func add(_ name: String, to book: Int, _ lines: [String]) async throws -> ContactRecord {
        let uid = name.lowercased().replacingOccurrences(of: " ", with: "-")
        let bookId = try #require(books[book].id)
        let href = "/remote.php/dav/addressbooks/users/lorelai/\(book)/\(uid).vcf"
        try await mirror.store.upsert(
            contact: ContactRecord(
                addressBookId: bookId, href: href, etag: "\"1\"", uid: uid, vcard: Self.card(uid, name, lines),
                displayName: name, syncedAt: 1), emails: [])
        return try #require(try await mirror.store.contact(addressBookId: bookId, href: href))
    }

    func ready() async throws {
        while !browser.login(sessionId).hasLoaded || browser.login(sessionId).books.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The two cards the merge is about.
    func pair() async throws -> (ContactRecord, ContactRecord) {
        let picture = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let png = NSBitmapImageRep(data: picture.tiffRepresentation ?? Data())?.representation(
            using: .png, properties: [:])
        return (
            try await add(
                "Sookie St. James", to: 0,
                [
                    "N:St. James;Sookie;;;", "ORG:Dragonfly Inn", "TITLE:Chef", "item1.EMAIL:sookie@dragonfly.example",
                    "item1.X-ABLABEL:Kitchen", "TEL;TYPE=CELL:+1 860 555 0101", "X-LIKES:Risotto",
                    "SOUND:https://s.example",
                    "NOTE:Runs the kitchen at the inn, and wants the vegetables before seven in the morning.",
                    "CATEGORIES:Inn", "BDAY:1968-08-26",
                ]),
            try await add(
                "Sookie Belleville", to: 1,
                [
                    "N:Belleville;Sookie;;;", "ORG:Dragonfly Inn", "TITLE:Head chef",
                    "PHOTO;ENCODING=b;TYPE=PNG:\(png?.base64EncodedString() ?? "")", "EMAIL:SOOKIE@dragonfly.example",
                    "TEL;TYPE=HOME:+1 860 555 0199", "ADR;TYPE=HOME:;;12 Farm Road;Stars Hollow;CT;06000;USA",
                    "NOTE:Call before eight.", "CATEGORIES:Suppliers", "X-DRIVES:Van", "KEY:https://k.example",
                ])
        )
    }
}
