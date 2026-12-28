// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import GRDB
import NCMailCore
import NCMailFixtures
import Testing

@testable import NCMailStore

/// Finding contacts by everything on the card, groups as rows, and the migration that made both.
@Suite("Contact search and groups")
struct ContactSearchStoreTests {
    private struct Books {
        var loginId: Int64
        var own: Int64
        var hidden: Int64
    }

    private static func books(_ store: MailStore) async throws -> Books {
        let loginId = try #require(try await store.ensureLogin(Seed.identity).id)
        let books = try await store.syncAddressBooks(
            [
                AddressBookRecord(loginId: loginId, url: "/own/", position: 0),
                AddressBookRecord(loginId: loginId, url: "/hidden/", isEnabled: false, position: 1),
            ], loginId: loginId)
        return Books(loginId: loginId, own: try #require(books[0].id), hidden: try #require(books[1].id))
    }

    @discardableResult
    private static func add(
        _ store: MailStore, _ book: Int64, _ name: String, _ lines: [String] = [], email: String? = nil,
        isGroup: Bool = false
    ) async throws -> Int64 {
        let vcard = (["BEGIN:VCARD", "VERSION:3.0", "FN:" + name] + lines + ["END:VCARD"]).joined(separator: "\r\n")
        let row = try await store.upsert(
            contact: ContactRecord(
                addressBookId: book, href: "/\(name).vcf", uid: name, vcard: vcard, displayName: name, isGroup: isGroup,
                syncedAt: 1),
            emails: email.map { [ContactEmailRecord(contactId: 0, position: 0, email: $0)] } ?? [])
        return try #require(row.id)
    }

    // MARK: - Search

    private static let details = [
        "TEL;TYPE=CELL:+49 30 123-456", "TEL;VALUE=uri:tel:+1-555-0100", "CATEGORIES:Book club,Sailing",
        "TITLE:Navigator", "NOTE:Likes the Régatta\\, and tea", "RELATED;TYPE=ASSISTANT:Kirk Gleason",
        "RELATED;TYPE=friend:urn:uuid:deadbeef", "X-MANAGERSNAME;UID=boss:Grace Boss",
        "X-PHONETIC-FIRST-NAME:Eida", "X-PHONETIC-LAST-NAME:Fohti",
    ]

    @Test(arguments: [
        "123456", "+49 30 123-456", "030 123456", "0049 (0)30/123", "456", "30123", "5550100", "book cl", "sailing",
        "navig", "regatta tea", "kirk", "grace boss", "eida", "ada 123", "ada@ex",
    ])
    func findsAContactBy(_ text: String) async throws {
        let store = try MailStore.inMemory()
        let books = try await Self.books(store)
        let ada = try await Self.add(store, books.own, "Ada", Self.details, email: "ada@example.invalid")
        try await Self.add(store, books.own, "Bob", ["TEL:+49 40 987654"], email: "bob@example.invalid")
        try await Self.add(store, books.hidden, "Hidden", Self.details)
        #expect(try await store.contactIds(matching: text, loginId: books.loginId) == [ada])
    }

    @Test(arguments: ["", " ", "+-()", "\"", "deadbeef", "123457", "ada sailing 99", "notes:", "NOT"])
    func findsNobodyBy(_ text: String) async throws {
        let store = try MailStore.inMemory()
        let books = try await Self.books(store)
        try await Self.add(store, books.own, "Ada", Self.details)
        #expect(try await store.contactIds(matching: text, loginId: books.loginId).isEmpty)
    }

    /// The composer: what does not name a recipient does not suggest one.
    @Test func autocompleteKeepsToNamesAndAddresses() async throws {
        let store = try MailStore.inMemory()
        let books = try await Self.books(store)
        try await Self.add(store, books.own, "Ada", Self.details, email: "ada@example.invalid")
        for text in ["regatta", "sailing", "123456", "4930", "navigator", "kirk", "grace", "eida", "ada regatta"] {
            let rows = try await store.contactSuggestions(matching: text, loginId: books.loginId, limit: 10)
            #expect(rows.isEmpty, "\(text) suggested somebody")
        }
        let named = try await store.contactSuggestions(matching: "ada exa", loginId: books.loginId, limit: 10)
        #expect(named.map(\.email) == ["ada@example.invalid"])
    }

    @Test func aChangedCardForgetsItsOldWordsAndGroups() async throws {
        let store = try MailStore.inMemory()
        let books = try await Self.books(store)
        let before = try await Self.add(store, books.own, "Ada", Self.details)
        let after = try await Self.add(store, books.own, "Ada", ["CATEGORIES:Chess"])
        #expect(before == after)
        #expect(try await store.contactIds(matching: "regatta", loginId: books.loginId).isEmpty)
        #expect(try await store.contactIds(matching: "chess", loginId: books.loginId) == [after])
        let names = try await store.read { db in try String.fetchAll(db, sql: "SELECT name FROM contactCategory") }
        #expect(names == ["Chess"])
    }

    // MARK: - Groups

    @Test func groupsAreCountedAndFollowTheirCards() async throws {
        let store = try MailStore.inMemory()
        let books = try await Self.books(store)
        var counts = store.observeContactCategoryCounts(loginId: books.loginId).makeAsyncIterator()
        var ungrouped = store.observeUngroupedContactIds(loginId: books.loginId).makeAsyncIterator()
        #expect(try await counts.next() == [])
        #expect(try await ungrouped.next() == [])

        // Two CATEGORIES lines, a name twice, one with a comma, and a card that is itself a group.
        try await store.write { db in
            for (id, name, isGroup, book) in [
                (1, "Ada", false, books.own), (2, "Bob", false, books.own), (3, "Cleo", false, books.own),
                (4, "Team", true, books.own), (5, "Hidden", false, books.hidden),
            ] {
                try db.execute(
                    sql: """
                        INSERT INTO contact (id, addressBookId, href, vcard, displayName, isGroup, syncedAt)
                        VALUES (?, ?, ?, '', ?, ?, 1)
                        """,
                    arguments: [id, book, "/\(name).vcf", name, isGroup])
            }
            for (id, card) in [
                (1, "CATEGORIES:Work,a\\,b\r\nCATEGORIES:Work"), (2, "CATEGORIES:Work"), (3, "CATEGORIES:"),
                (4, "CATEGORIES:Work"), (5, "CATEGORIES:Work"),
            ] {
                try ContactSearchRow(
                    name: "", emails: "", organization: "",
                    text: ContactSearchText(vcard: "BEGIN:VCARD\r\n\(card)\r\nEND:VCARD")
                ).insert(db, contactId: Int64(id))
            }
        }
        #expect(
            try await counts.next() == [
                ContactCategoryCount(name: "a,b", count: 1), ContactCategoryCount(name: "Work", count: 2),
            ])
        #expect(try await ungrouped.next() == [3])

        try await store.deleteContact(addressBookId: books.own, href: "/Ada.vcf")
        #expect(try await counts.next() == [ContactCategoryCount(name: "Work", count: 1)])
        try await store.setAddressBookEnabled(true, addressBookId: books.hidden)
        #expect(try await counts.next() == [ContactCategoryCount(name: "Work", count: 2)])
    }

    // MARK: - Migration

    /// A card of about 600 bytes, one in ten with a picture of 20 kB.
    private static func generated(_ index: Int) -> String {
        let picture = String(repeating: "/9j/4AAQSkZJRgABAQAAAQABAAD", count: 740)
        var lines = [
            "BEGIN:VCARD", "VERSION:3.0", "PRODID:-//Sabre//Sabre VObject 4.6.1//EN",
            "UID:3f0c9a52-7f0e-4c7b-9d1e-\(index)", "FN:Person \(index) Surname\(index % 900)",
            "N:Surname\(index % 900);Person \(index);;;", "ORG:Company \(index % 300);Department \(index % 7)",
            "TITLE:Title \(index % 50)", "EMAIL;TYPE=WORK:person\(index)@example.invalid",
            "EMAIL;TYPE=HOME:p\(index)@home.example.invalid", "TEL;TYPE=CELL:+49 170 \(1_000_000 + index * 7)",
            "TEL;TYPE=WORK,VOICE:+49 30 \(2_000_000 + index * 13)",
            "ADR;TYPE=HOME:;;Street \(index);Berlin;;10969;Germany",
            "BDAY:19\(10 + index % 89)-03-14",
            "NOTE:Met at the conference in room \(index % 40)\\, likes regattas and quarterly numbers. Call back later.",
            "REV:20261003T101500Z",
        ]
        if index % 3 != 0 { lines.append("CATEGORIES:Group \(index % 40),Everybody") }
        if index % 10 == 0 { lines.append("PHOTO;ENCODING=b;TYPE=JPEG:" + picture) }
        return (lines + ["END:VCARD", ""]).joined(separator: "\r\n")
    }

    @Test func theMigrationFillsTenThousandContacts() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ws62-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "mirror.sqlite")
        func size() throws -> Int {
            try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int ?? 0
        }

        let count = 10_000
        var configuration = Configuration()
        configuration.journalMode = .wal
        let queue = try DatabaseQueue(path: url.path(percentEncoded: false), configuration: configuration)
        try MailStoreMigrations.migrator.migrate(queue, upTo: "calendarRemoval")
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO login (id, serverURL, loginName) VALUES (1, 'https://one.example.invalid/', 'ada');
                    INSERT INTO addressBook (id, loginId, url) VALUES (1, 1, '/own/');
                    """)
            // Ids with gaps, so that keeping them is not an accident of counting.
            for index in 1...count {
                let id = index * 3
                try db.execute(
                    sql: """
                        INSERT INTO contact (id, addressBookId, href, vcard, displayName, organization, syncedAt)
                        VALUES (?, 1, ?, ?, ?, ?, 1)
                        """,
                    arguments: [
                        id, "/\(index).vcf", index == 7 ? "damaged" : Self.generated(index), "Person \(index)",
                        "Company \(index % 300)",
                    ])
                let emails = ["person\(index)@example.invalid", "p\(index)@home.example.invalid"]
                for (position, email) in emails.enumerated() {
                    try db.execute(
                        sql: "INSERT INTO contactEmail (contactId, position, email) VALUES (?, ?, ?)",
                        arguments: [id, position, email])
                }
                try db.execute(
                    sql: "INSERT INTO contactSearch (rowid, name, emails, organization) VALUES (?, ?, ?, ?)",
                    arguments: [id, "Person \(index)", emails.joined(separator: " "), "Company \(index % 300)"])
            }
        }
        try await queue.writeWithoutTransaction { db in _ = try db.checkpoint(.truncate) }
        let kept = "SELECT rowid, name, emails, organization FROM contactSearch ORDER BY rowid"
        let before = try await queue.read { db in try Row.fetchAll(db, sql: kept).map(\.description) }
        let sizeBefore = try size()

        let clock = ContinuousClock()
        let elapsed = try clock.measure { try MailStoreMigrations.migrator.migrate(queue) }
        try await queue.writeWithoutTransaction { db in _ = try db.checkpoint(.truncate) }
        let sizeAfter = try size()
        let after = try await queue.read { db in try Row.fetchAll(db, sql: kept).map(\.description) }
        // The ids, and what autocomplete reads, damaged card included.
        #expect(before == after)
        try queue.close()

        let store = try MailStore(url: url)
        #expect(try await store.contactIds(matching: "+49 30 \(2_000_000 + 13 * 4321)", loginId: 1) == [4321 * 3])
        #expect(try await store.contactIds(matching: "regattas", loginId: 1).count == count - 1)
        var ungrouped = store.observeUngroupedContactIds(loginId: 1).makeAsyncIterator()
        #expect(try await ungrouped.next()?.count == count / 3 + 1)
        var counts = store.observeContactCategoryCounts(loginId: 1).makeAsyncIterator()
        #expect(try await counts.next()?.count == 41)

        reportMeasurement("contactsParity over \(count) contacts: \(elapsed)")
        reportMeasurement("size before \(sizeBefore / 1000) kB, after \(sizeAfter / 1000) kB")
        #expect(elapsed < .seconds(20))

        for text in ["p", "4", "re", "person", "person 43"] {
            let suggested = try await PerformanceTests.best(of: 5) {
                _ = try await store.contactSuggestions(matching: text, loginId: 1, limit: 200)
            }
            let found = try await PerformanceTests.best(of: 3) {
                _ = try await store.contactIds(matching: text, loginId: 1)
            }
            reportMeasurement("\"\(text)\": autocomplete \(suggested) ms, list search \(found) ms")
            #expect(suggested < 50)
        }
        let counting = try await PerformanceTests.best(of: 3) {
            var iterator = store.observeContactCategoryCounts(loginId: 1).makeAsyncIterator()
            _ = try await iterator.next()
        }
        reportMeasurement("counts per group: \(counting) ms")
    }
}
