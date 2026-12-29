// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

/// The people of Stars Hollow in two address books, one of them read-only, over a queue nothing
/// drains: the offline case.
@MainActor
struct ContactGroupsFixture {
    struct Person {
        var name: String
        var lines: [String] = []
        var groups: String?
        var isShared = false
    }

    let mirror: ShellMirror
    let loginId: Int64
    let sessionId: String
    let own: AddressBookRecord
    let shared: AddressBookRecord
    let configuration: MutationQueueConfiguration
    let queue: MutationQueue
    let browser: ContactsBrowser

    var store: MailStore { mirror.store }
    var model: ContactsLoginModel { browser.login(sessionId) }

    static let town: [Person] = [
        Person(
            name: "Lane Kim", lines: ["EMAIL:lane@example.invalid", "EMAIL;TYPE=PREF:lane.kim@example.invalid"],
            groups: "Hep Alien,Friends"),
        Person(name: "Zack Van Gerbig", lines: ["TEL;TYPE=CELL:+1 860 555 0134"], groups: "Hep Alien"),
        Person(name: "Brian Fuller", lines: ["EMAIL:brian@example.invalid"], groups: "Hep Alien"),
        Person(
            name: "Sookie St. James", lines: ["ORG:Dragonfly Inn", "EMAIL:sookie@example.invalid"],
            groups: "Dragonfly"),
        Person(
            name: "Michel Gerard", lines: ["ORG:Dragonfly Inn", "EMAIL:michel@example.invalid"], groups: "Dragonfly"),
        Person(name: "Luke Danes", lines: ["ORG:Luke's Diner", "TEL:+1 860 555 0100"]),
        Person(name: "Paris Geller", lines: ["EMAIL:paris@example.invalid"], groups: "Friends"),
        Person(name: "Kirk Gleason", lines: ["TEL:+1 860 555 0177"]),
        Person(name: "Miss Patty"),
        Person(
            name: "Gil", lines: ["ORG:Sandwich shop", "EMAIL:gil@example.invalid"], groups: "Hep Alien",
            isShared: true),
        Person(name: "Taylor Doose", lines: ["ORG:Doose's Market"], isShared: true),
    ]

    init(_ people: [Person] = Self.town) async throws {
        mirror = try await ShellMirror.seed(calendars: false, messages: 3)
        let store = mirror.store
        let identity = try #require(mirror.identities.first)
        loginId = try #require(try await store.ensureLogin(identity).id)
        sessionId = AccountSession.identifier(server: identity.serverURL, loginName: identity.loginName)
        let home = "\(identity.serverURL)/remote.php/dav/addressbooks/users/\(identity.loginName)"
        let books = try await store.syncAddressBooks(
            [
                AddressBookRecord(loginId: loginId, url: "\(home)/contacts/", displayName: "Contacts"),
                AddressBookRecord(
                    loginId: loginId, url: "\(home)/town_shared_by_taylor/", displayName: "Town", isReadOnly: true,
                    sharedBy: "Taylor", position: 1),
            ], loginId: loginId)
        own = try #require(books.first { !$0.isReadOnly })
        shared = try #require(books.first { $0.isReadOnly })
        let client = DAVClient(
            server: try #require(URL(string: identity.serverURL)),
            credentials: BasicCredentials(loginName: identity.loginName, appPassword: "x"))
        configuration = MutationQueueConfiguration(dav: ContactWriteHandler(store: store, client: client))
        let queue = MutationQueue(store: store, configuration: configuration)
        self.queue = queue
        browser = ContactsBrowser(store: store, queue: { _ in queue })
        for (index, person) in people.enumerated() {
            try await add(person, id: index)
        }
        _ = browser.login(sessionId)
    }

    func add(_ person: Person, id: Int) async throws {
        let book = person.isShared ? shared : own
        let parts = person.name.split(separator: " ", maxSplits: 1).map(String.init)
        var lines = ["BEGIN:VCARD", "VERSION:3.0", "UID:p\(id)", "FN:\(person.name)"]
        lines.append("N:\(parts.count > 1 ? parts[1] : "");\(parts[0]);;;")
        lines += person.lines
        if let groups = person.groups { lines.append("CATEGORIES:\(groups)") }
        let bookId = try #require(book.id)
        let row = try #require(
            ContactMapping.row(
                vcard: (lines + ["END:VCARD", ""]).joined(separator: "\r\n"),
                href: "\(AddressBookActions.href(book))p\(id).vcf", etag: "\"\(id)\"",
                addressBookId: bookId, syncedAt: 1))
        try await store.upsert(
            contact: row.record, emails: row.emails, phones: row.phones, memberUids: row.memberUids, search: row.search)
    }

    func loaded() async throws {
        #expect(await waitUntil { model.hasLoaded && !model.books.isEmpty })
    }

    /// The groups on each card as the mirror has them, by name.
    func groups() async throws -> [String: [String]] {
        var groups: [String: [String]] = [:]
        for book in [own, shared] {
            for record in try await store.contacts(addressBookId: try #require(book.id)) {
                groups[record.displayName ?? ""] = (try? VCardParser.parse(record.vcard))?.first?.categories
            }
        }
        return groups
    }

    func ids(_ names: String...) -> [Int64] {
        model.entries.filter { names.contains($0.formattedName ?? "") }.map(\.id)
    }
}

/// The three contact columns as the main window has them, with the fixture's browser instead of
/// the session's, which has no queue before somebody signs in.
struct ContactsColumns: View {
    let fixture: ContactGroupsFixture

    @Environment(AppSession.self) private var session

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { session.navigation.selection }, set: { session.navigation.select($0) })) {
                ContactsSidebarSection()
            }
            .navigationSplitViewColumnWidth(260)
        } content: {
            if case .contacts(let sessionId, let scope) = session.navigation.selection {
                ContactsListView(sessionId: sessionId, scope: scope).navigationSplitViewColumnWidth(320)
            }
        } detail: {
            if case .contacts(let sessionId, let scope) = session.navigation.selection {
                ContactsDetailColumn(sessionId: sessionId, scope: scope)
            }
        }
        .environment(fixture.browser)
    }
}

extension ContactGroupsFixture {
    func host(
        _ scope: ContactsScope = .all, size: CGSize = CGSize(width: 1_200, height: 720), look: ShellHost.Look = .init()
    ) async throws -> ShellHost {
        let host = try ShellHost(mirror, size: size, look: look) { _ in AnyView(ContactsColumns(fixture: self)) }
        host.session.navigation.select(.contacts(sessionId: sessionId, scope: scope))
        try await loaded()
        try await host.settle(.seconds(1))
        return host
    }
}
