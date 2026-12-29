// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// Importing several files at once, over a real queue whose drainer never runs (ADR-0156).
@Suite("Importing contacts")
@MainActor
struct ContactImportTests {
    private struct Fixture {
        let store: MailStore
        let queue: MutationQueue
        let model: ContactImportModel
        let login: ContactImportLogin
        let loginId: Int64
        let book: Int64
        let folder: URL

        func file(_ name: String, _ data: Data) throws -> URL {
            let url = folder.appending(path: name)
            try data.write(to: url)
            return url
        }

        func file(_ name: String, uids: [String], title: String = "New") throws -> URL {
            try file(name, Data(uids.map { ContactImportTests.card($0, title: title) }.joined().utf8))
        }

        @MainActor
        func run() async -> ContactImportModel.Result? {
            model.start()
            await model.finish()
            if case .finished(let result) = model.phase { return result }
            return nil
        }
    }

    nonisolated private static func card(_ uid: String, title: String) -> String {
        "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:\(uid)\r\nFN:Person \(uid)\r\nTITLE:\(title)\r\nEND:VCARD\r\n"
    }

    /// One login with "Contacts", which has the contacts `a` and `b`.
    private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
        let server = try #require(URL(string: "https://contacts.example.invalid/"))
        let identity = ServerIdentity(serverURL: server, loginName: "me")
        let store = try MailStore.inMemory()
        let loginId = try #require(try await store.ensureLogin(identity).id)
        let url = "https://contacts.example.invalid/remote.php/dav/addressbooks/users/me/contacts/"
        let book = try #require(
            try await store.syncAddressBooks(
                [AddressBookRecord(loginId: loginId, url: url, displayName: "Contacts")], loginId: loginId
            ).first?.id)
        let client = DAVClient(server: server, credentials: BasicCredentials(loginName: "me", appPassword: "x"))
        let queue = MutationQueue(
            store: store, configuration: .init(dav: ContactWriteHandler(store: store, client: client)))
        for uid in ["a", "b"] {
            let href = "/remote.php/dav/addressbooks/users/me/contacts/\(uid).vcf"
            try await store.upsert(
                contact: ContactRecord(
                    addressBookId: book, href: href, etag: "\"1\"", uid: uid, vcard: Self.card(uid, title: "Old"),
                    displayName: "Person \(uid)", syncedAt: 1), emails: [])
        }
        let login = ContactImportLogin(
            id: "me", identity: identity, title: "me", fallbackHome: "/remote.php/dav/addressbooks/users/me/")
        let model = ContactImportModel(logins: [login], preferred: "me", store: store, queue: { _ in queue })
        let folder = FileManager.default.temporaryDirectory.appending(path: "ws66-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let observation = Task { await model.observe() }
        defer { observation.cancel() }
        while model.books["me"] == nil { await Task.yield() }
        try await body(
            Fixture(
                store: store, queue: queue, model: model, login: login, loginId: loginId, book: book, folder: folder))
    }

    @Test func filesOfEveryFormatAreReadAndABadOneDoesNotStopThem() async throws {
        try await withFixture { f in
            await f.model.add([
                try f.file("one.vcf", uids: ["x"]),
                try f.file("two.json", try FixtureBytes.data("contact-full-ws62.jcard.json")),
                try f.file("three.xml", try FixtureBytes.data("contact-full-ws62.xcard.xml")),
                try f.file("holiday.vcf", Data([0x89, 0x50, 0x4E, 0x47])),
                try f.file(
                    "part.vcf", Data((Self.card("y", title: "") + "BEGIN:VCARD\r\nbroken\r\nEND:VCARD\r\n").utf8)),
                f.folder.appending(path: "not there.vcf"),
            ])
            let files = f.model.files
            #expect(files.map(\.cards.count) == [1, 1, 1, 0, 1, 0])
            #expect(files.map { $0.failure == nil } == [true, true, true, false, true, false])
            #expect(files[4].unreadable == 1)
            #expect(ContactImportModel.summary(files[4]) == "1 contact · 1 cannot be read and is left out")
            // The jCard and the xCard are the same contact: the second is there by then.
            #expect(files.map(\.known) == [0, 0, 1, 0, 0, 0])
            #expect(try await f.queue.pendingDAVWrites(loginId: f.loginId).isEmpty)

            let result = try #require(await f.run())
            #expect(result == .init(imported: 4))
            #expect(try await f.store.contacts(addressBookId: f.book).count == 5)
        }
    }

    @Test(arguments: [true, false])
    func contactsThatAreThereAreCountedAndUpdatedOrSkipped(updates: Bool) async throws {
        try await withFixture { f in
            await f.model.add([try f.file("some.vcf", uids: ["a", "b", "c", "c"])])
            let file = try #require(f.model.files.first)
            // The second c is another contact, and gets a UID of its own.
            #expect(file.known == 2 && f.model.total == 4)
            #expect(ContactImportModel.known(2) == "2 of them are in this address book already.")
            if !updates { f.model.choose(.skip, for: file.id) }
            #expect(f.model.total == (updates ? 4 : 2))
            let result = try #require(await f.run())
            #expect(result == .init(imported: updates ? 4 : 2, skipped: updates ? 0 : 2))
            let contacts = try await f.store.contacts(addressBookId: f.book)
            #expect(contacts.count == 4)
            #expect(contacts.first { $0.uid == "a" }?.vcard.contains(updates ? "TITLE:New" : "TITLE:Old") == true)
        }
    }

    @Test func aNewBookComesFirstInTheQueueAndIsSharedByItsName() async throws {
        try await withFixture { f in
            await f.model.add([
                try f.file("Family.vcf", uids: ["a", "x"]), try f.file("more.vcf", uids: ["x", "y"]),
                try f.file("work.vcf", uids: ["z"]),
            ])
            for file in f.model.files { await f.model.choose(.new(login: "me"), for: file.id) }
            #expect(f.model.files.map(\.newBookName) == ["Family", "more", "work"])
            await f.model.rename(" Family ", for: f.model.files[1].id)
            // `a` is in Contacts, which is another book.
            #expect(f.model.files.map(\.known) == [0, 1, 0])
            await f.model.rename("  ", for: f.model.files[2].id)
            #expect(!f.model.canStart)
            await f.model.rename("Work", for: f.model.files[2].id)
            #expect(try await f.store.addressBooks(loginId: f.loginId).count == 1)

            #expect(try #require(await f.run()) == .init(imported: 5))
            let books = try await f.store.addressBooks(loginId: f.loginId)
            #expect(Set(books.map(\.displayName)) == ["Contacts", "Family", "Work"])
            let family = try #require(books.first { $0.displayName == "Family" }?.id)
            #expect(Set(try await f.store.contacts(addressBookId: family).map(\.uid)) == ["a", "x", "y"])
            let kinds = try await f.queue.pendingDAVWrites(loginId: f.loginId).map(\.kind)
            #expect(kinds.first == .addressBookCreate && kinds.count == 6)
            #expect(try await f.store.contacts(addressBookId: f.book).count == 2)
        }
    }

    @Test func withoutABookToWriteToANewOneIsOffered() async throws {
        try await withFixture { f in
            var shared = try #require(try await f.store.addressBooks(loginId: f.loginId).first)
            shared.isReadOnly = true
            _ = try await f.store.syncAddressBooks([shared], loginId: f.loginId)
            while f.model.books["me"]?.first?.isReadOnly != true { await Task.yield() }
            await f.model.add([try f.file("some.vcf", uids: ["c"])])
            #expect(f.model.files.first?.target == .new(login: "me"))
            #expect(f.model.files.first?.newBookName == "some")
        }
    }

    @Test func whatWasDoneIsSaid() {
        #expect(
            ContactImportModel.text(.init(imported: 2, skipped: 1))
                == "2 contacts imported. They reach the server as soon as this Mac is online. 1 was there already and was skipped."
        )
        #expect(
            ContactImportModel.text(.init(skipped: 3)) == "0 contacts imported. 3 were there already and were skipped.")
    }
}
