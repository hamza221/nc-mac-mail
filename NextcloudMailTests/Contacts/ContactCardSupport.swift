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

/// A login's contacts with every kind of card the detail pane treats differently, and the pane over them.
@MainActor
struct ContactCardFixture {
    let mirror: ShellMirror
    let loginId: Int64
    let sessionId: String
    let own: AddressBookRecord
    let shared: AddressBookRecord
    let system: AddressBookRecord
    let queue: MutationQueue

    /// Every property web Contacts edits, as another client could have written them.
    static let ada = [
        "UID:ada", "FN:Ada Forty", "N:Forty;Ada;Mary;Dr.;", "NICKNAME:Addie,Forty", "ORG:Dragonfly Inn;Kitchen",
        "TITLE:Head chef", "TEL;TYPE=WORK,CELL:+49 30 1234567", "TEL;TYPE=HOME,VOICE:+49 30 7654321",
        "EMAIL;TYPE=WORK:ada@dragonfly.example", "item1.EMAIL;TYPE=INTERNET:ada@boat.example",
        "item1.X-ABLABEL:Boat house", "CLOUD;TYPE=HOME:ada@cloud.example",
        "ADR;TYPE=HOME:;;37 Maple Street;Stars Hollow;CT;06001;USA",
        "BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-14", "URL:dragonfly.example",
        "X-SOCIALPROFILE;TYPE=MASTODON:https://social.example/@ada",
        "X-SOCIALPROFILE;TYPE=NEXTCLOUD:https://cloud.example/u/ada", "X-MANAGERSNAME;UID=mia:Mia Thermopolis",
        "BIRTHPLACE:Hartford", "ANNIVERSARY:2010-06-21", "GENDER:F", "PRONOUNS:she/her",
        "IMPP;TYPE=SIGNAL:+49 30 1234567", "GEO:52.52;13.405", "NOTE:Coffee\\, always.\\nAllergic to nuts.",
        "LANG:de", "LANG:fr", "RELATED;TYPE=SPOUSE;VALUE=text:Sam Forty", "RELATIONSHIP:FRIEND",
        "TZ:Europe/Berlin", "CATEGORIES:Kitchen,Suppliers", "X-CUSTOM:kept", "REV:20261201T080000Z",
    ]

    /// - Parameter name: one of its own for a test with teams or invitations, whose models are kept for each
    ///   login as long as the process runs.
    init(name: String = "lorelai") async throws {
        mirror = try await ShellMirror.seed(calendars: false, messages: 1, names: [name])
        let store = mirror.store
        let identity = try #require(mirror.identities.first)
        loginId = try #require(try await store.ensureLogin(identity).id)
        sessionId = AccountSession.identifier(server: identity.serverURL, loginName: identity.loginName)
        let root = "\(identity.serverURL)/remote.php/dav/addressbooks/users/\(name)/"
        let books = try await store.syncAddressBooks(
            [
                AddressBookRecord(loginId: loginId, url: root + "contacts/", displayName: "Contacts"),
                AddressBookRecord(
                    loginId: loginId, url: root + "inn_shared_by_sookie/", displayName: "Inn", isReadOnly: true,
                    sharedBy: "Sookie St. James", position: 1),
                AddressBookRecord(
                    loginId: loginId, url: root + "z-server-generated--system/", displayName: "Accounts",
                    isReadOnly: true, position: 2),
            ], loginId: loginId)
        (own, shared, system) = (books[0], books[1], books[2])
        let client = DAVClient(
            server: try #require(URL(string: identity.serverURL)),
            credentials: BasicCredentials(loginName: name, appPassword: "x"))
        queue = MutationQueue(
            store: store,
            configuration: MutationQueueConfiguration(dav: ContactWriteHandler(store: store, client: client)))
        try await store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: loginId, serverVersion: "36.0.0", apps: ["dav", "contacts", "spreed"],
                capabilitiesJSON: #"{"spreed":{"features":["chat"]}}"#, checkedAt: 0))
    }

    @discardableResult
    func add(_ lines: [String], to book: AddressBookRecord? = nil, version: String = "3.0") async throws -> Int64 {
        let text = (["BEGIN:VCARD", "VERSION:\(version)"] + lines + ["END:VCARD", ""]).joined(separator: "\r\n")
        let card = try #require(try VCardParser.parse(text).first)
        let bookId = try #require((book ?? own).id)
        let record = try await mirror.store.upsert(
            contact: ContactRecord(
                addressBookId: bookId, href: "/\(card.uid ?? UUID().uuidString).vcf", etag: "1", uid: card.uid,
                vcard: text, displayName: card.formattedName, organization: card.organization.first, syncedAt: 1),
            emails: card.emails.enumerated().map {
                ContactEmailRecord(contactId: 0, position: $0.offset, email: $0.element.value)
            })
        return try #require(record.id)
    }

    func card(_ id: Int64) async throws -> VCard {
        let record = try #require(try await mirror.store.contact(id: id))
        return try #require(try VCardParser.parse(record.vcard).first)
    }

    /// A window with one view in it, and the browser it talks to.
    func host(
        size: CGSize = CGSize(width: 620, height: 900), look: ShellHost.Look = .init(),
        @ViewBuilder _ content: @escaping () -> some View
    ) throws -> (host: ShellHost, browser: ContactsBrowser) {
        let browser = ContactsBrowser(store: mirror.store, queue: { [queue] _ in queue })
        let host = try ShellHost(mirror, size: size, look: look, takesClicks: true) { _ in
            AnyView(
                content().environment(browser).environment(\.controlActiveState, .key)
                    .frame(width: size.width, height: size.height, alignment: .top).background(.background))
        }
        return (host, browser)
    }

    func detail(
        size: CGSize = CGSize(width: 620, height: 900), look: ShellHost.Look = .init()
    ) throws -> (host: ShellHost, browser: ContactsBrowser) {
        try host(size: size, look: look) { ContactsDetailColumn(sessionId: sessionId, scope: .all) }
    }
}
