// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import Testing

@testable import NCMailSync

/// WS-65's live acceptance, against a real Nextcloud with two users:
///
/// ```
/// NCMAIL_LIVE_DAV=http://nextcloud.local NCMAIL_LIVE_USER=admin NCMAIL_LIVE_PASSWORD=admin \
///   NCMAIL_LIVE_USER2=user2 NCMAIL_LIVE_PASSWORD2=user2 \
///   swift test --build-system native --filter ContactWritesLiveTests
/// ```
///
/// Everything is made in two scratch books of the first user and one of the second, which are deleted
/// at the end. The server lets a user create ten address books an hour. The social picture setting is
/// put back, except that one that was never set is "no" afterwards.
@Suite("Contact writes against a live server", .serialized)
struct ContactWritesLiveTests {
    static let environment = ProcessInfo.processInfo.environment
    static let isEnabled = environment["NCMAIL_LIVE_DAV"] != nil && environment["NCMAIL_LIVE_USER2"] != nil

    /// Sends a request again when there was no answer, because the Mac fell asleep or the server was busy.
    /// What a write does when its answer is lost is the subject of `ContactMoveTests`.
    private struct PatientTransport: MailTransport {
        private let transport = URLSessionTransport()

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            for _ in 0..<20 {
                do {
                    return try await transport.send(request)
                } catch is MailError {
                    try Task.checkCancellation()
                }
            }
            return try await transport.send(request)
        }
    }

    /// One user's queue, drainer and sync over a mirror both users share.
    private struct User {
        let name: String
        let store: MailStore
        let dav: DAVClient
        let loginId: Int64
        let queue: MutationQueue
        let drainer: OperationDrainer
        let sync: ContactsSync
        let home: URL

        init(_ name: String, _ password: String, store: MailStore) async throws {
            let server = try #require(environment["NCMAIL_LIVE_DAV"].flatMap(URL.init(string:)))
            self.name = name
            self.store = store
            let dav = DAVClient(
                server: server, credentials: BasicCredentials(loginName: name, appPassword: password),
                transport: PatientTransport())
            let loginId = try #require(
                try await store.ensureLogin(ServerIdentity(serverURL: server, loginName: name)).id)
            let configuration = MutationQueueConfiguration(dav: ContactWriteHandler(store: store, client: dav))
            let queue = MutationQueue(store: store, configuration: configuration)
            home = try #require(try await dav.discoverHomeSets().addressbookHome)
            sync = ContactsSync(
                store: store, client: dav, loginId: loginId,
                pendingWrites: { try await queue.pendingDAVWrites(loginId: loginId) },
                snapshot: {
                    ServerSnapshot(
                        serverVersion: "36.0.0", apps: ["contacts"], capabilitiesJSON: "{}", refusedFeatures: [],
                        checkedAt: Date())
                })
            drainer = OperationDrainer(store: store, loginId: loginId, configuration: configuration)
            (self.dav, self.loginId, self.queue) = (dav, loginId, queue)
        }

        func makeBook(_ name: String) async throws -> URL {
            let url = home.appending(path: name, directoryHint: .isDirectory)
            try? await dav.delete(url)
            do {
                try await dav.mkcolExtended(
                    url, resourceTypes: [.addressbook], properties: [DAVProposedProperty(.displayname, name)])
            } catch DAVError.collectionConflict(405, _) {
                // Made by a request whose answer was lost.
            }
            return url
        }

        func put(_ uid: String, note: String = "one", in book: URL, name: String? = nil) async throws {
            let text = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:\(uid)\r\nFN:WS65 \(uid)\r\nNOTE:\(note)\r\nEND:VCARD\r\n"
            try await dav.put(
                book.appending(path: (name ?? uid) + ".vcf"), data: Data(text.utf8),
                contentType: "text/vcard; charset=utf-8")
        }

        func row(_ book: URL) async throws -> AddressBookRecord? {
            try await store.addressBooks(loginId: loginId).first { $0.url == book.absoluteString }
        }
        func bookId(_ book: URL) async throws -> Int64 { try #require(try await row(book)?.id) }
        func contacts(_ book: URL) async throws -> [ContactRecord] {
            try await store.contacts(addressBookId: try await bookId(book))
        }
        func contact(_ uid: String, in book: URL) async throws -> Int64 {
            try #require(try await contacts(book).first { $0.uid == uid }?.id)
        }
        func onServer(_ book: URL) async throws -> [DAVResource] {
            try await dav.propfind(book, depth: .one, properties: [.getetag, .favorite]).filter { $0.etag != nil }
        }
        func problems() async throws -> [ContactProblem] {
            ContactProblem.all(in: try await store.pendingOperations(loginId: loginId))
        }
        func isIdle() async throws -> Bool { try await store.pendingOperations(loginId: loginId).isEmpty }
    }

    @Test(.enabled(if: isEnabled), .timeLimit(.minutes(60)))
    func movesSharesAndSettings() async throws {
        let environment = Self.environment
        let store = try MailStore.inMemory()
        let me = try await User(
            try #require(environment["NCMAIL_LIVE_USER"]), try #require(environment["NCMAIL_LIVE_PASSWORD"]),
            store: store)
        let other = try await User(
            try #require(environment["NCMAIL_LIVE_USER2"]), try #require(environment["NCMAIL_LIVE_PASSWORD2"]),
            store: store)
        let a = try await me.makeBook("ws65-live-a")
        let b = try await me.makeBook("ws65-live-b")
        let c = try await other.makeBook("ws65-live-c")
        let before = try await me.dav.updatesPicturesFromSocialNetworks()

        let result: Result<Void, any Error>
        do {
            try await moves(me, from: a, to: b)
            try await transfer(me, from: a, to: other, c)
            try await shares(me, a, with: other)
            try await setting(me)
            result = .success(())
        } catch {
            result = .failure(error)
        }
        try? await me.dav.setUpdatesPicturesFromSocialNetworks(before)
        for (user, book) in [(me, a), (me, b), (other, c)] { try? await user.dav.delete(book) }
        try result.get()
    }

    private func moves(_ me: User, from a: URL, to b: URL) async throws {
        for uid in ["ws65-one", "ws65-two", "ws65-three"] { try await me.put(uid, in: a) }
        try await me.dav.setFavorite(a.appending(path: "ws65-one.vcf"), true)
        _ = try await me.sync.runPass()
        let target = try await me.bookId(b)
        let one = try await me.contact("ws65-one", in: a)
        let two = try await me.contact("ws65-two", in: a)
        let three = try await me.contact("ws65-three", in: a)

        // An edit, a move and another edit, all offline.
        func edit(_ note: String) async throws {
            let contact = try #require(try await me.store.contact(id: one))
            var card = try #require(try VCardParser.parse(contact.vcard).first)
            card.setProperty("NOTE", to: note)
            try await me.queue.perform(
                .contactPut(
                    ContactWriteHandler.putPayload(
                        loginId: me.loginId, addressBookId: contact.addressBookId, existing: contact, card: card)),
                loginId: me.loginId)
        }
        try await edit("two")
        try await me.queue.contacts.move([one], to: target)
        try await edit("three")
        await me.drainer.drain()
        #expect(try await me.isIdle())
        let moved = try #require(try await me.onServer(b).first)
        let row = try #require(try await me.store.contact(id: one))
        #expect(moved.href == row.href && moved.etag == row.etag && moved.isFavorite == true)
        _ = try await me.sync.runPass()
        #expect(try await me.contacts(b).map(\.id) == [one])
        #expect(try await me.store.contact(id: one)?.vcard.contains("NOTE:three") == true)
        #expect(try await me.contacts(a).count == 2)

        // Changed on the web meanwhile: the newer card arrives.
        try await me.put("ws65-two", note: "from the web", in: a)
        try await me.queue.contacts.move([two], to: target)
        await me.drainer.drain()
        #expect(try await me.isIdle())
        #expect(try await me.store.contact(id: two)?.vcard.contains("from the web") == true)

        // The other book has got the same contact meanwhile.
        try await me.put("ws65-three", in: b, name: "ws65-twin")
        try await me.queue.contacts.move([three], to: target)
        await me.drainer.drain()
        let problem = try #require(try await me.problems().first)
        #expect(problem.reason == .duplicate && problem.contactId == three)
        await me.drainer.discard(operationId: problem.id)
        _ = try await me.sync.runPass()
        #expect(try await me.contacts(a).map(\.id) == [three])
        #expect(try await me.isIdle())

        let copy = try #require(
            try await me.queue.contacts.clone(three, into: try await me.bookId(a)))
        await me.drainer.drain()
        #expect(try await me.isIdle())
        #expect(try await me.onServer(a).count == 2)
        #expect(try await me.store.contact(id: copy)?.uid != "ws65-three")
    }

    private func transfer(_ me: User, from a: URL, to other: User, _ c: URL) async throws {
        _ = try await other.sync.runPass()
        let id = try await me.contact("ws65-three", in: a)
        try await me.queue.contacts.move([id], to: try await other.bookId(c))
        await me.drainer.drain()
        #expect(try await me.onServer(a).count == 2)
        await other.drainer.drain()
        #expect(try await other.onServer(c).count == 1)
        await me.drainer.drain()
        #expect(try await me.onServer(a).count == 1)
        for user in [me, other] {
            #expect(try await user.isIdle())
            _ = try await user.sync.runPass()
        }
        #expect(try await other.contacts(c).map(\.id) == [id])
    }

    private func shares(_ me: User, _ a: URL, with other: User) async throws {
        let book = try await me.bookId(a)
        let principal = "principal:principals/users/\(other.name)"
        func row() async throws -> AddressBookShareRecord? {
            try await me.store.addressBookShares(addressBookId: book).first
        }
        func shared() async throws -> AddressBookRecord? {
            _ = try await other.sync.runPass()
            return try await other.store.addressBooks(loginId: other.loginId)
                .first { $0.url.contains("ws65-live-a_shared_by_") }
        }
        try await me.queue.contacts.share(book, with: principal, displayName: other.name, canWrite: false)
        #expect(try await row()?.pendingChange == .saving)
        await me.drainer.drain()
        #expect(try await row()?.pendingChange == nil)
        let theirs = try #require(try await shared())
        #expect(theirs.isReadOnly && !theirs.canRemoveCards && theirs.canBeLeft)

        try await me.queue.contacts.setAccess(try #require(try await row()), canWrite: true)
        await me.drainer.drain()
        _ = try await me.sync.runPass()
        let listed = try #require(try await row())
        #expect(listed.canWrite && listed.pendingChange == nil && listed.kind == .user)
        #expect(try await shared()?.canRemoveCards == true)

        try await me.queue.contacts.unshare(listed)
        await me.drainer.drain()
        #expect(try await row() == nil)
        #expect(try await shared() == nil)

        // Shared again, and left by the one it was shared with. The owner keeps the book.
        try await me.queue.contacts.share(book, with: principal, canWrite: false)
        await me.drainer.drain()
        try await other.queue.contacts.leave(try #require(try await shared()?.id))
        await other.drainer.drain()
        #expect(try await other.isIdle())
        #expect(try await shared() == nil)
        _ = try await me.sync.runPass()
        #expect(try await row() == nil)
        #expect(try await me.onServer(a).count == 1)

        // Answered with 200, and not done.
        try await me.queue.contacts.share(book, with: "principal:principals/users/\(me.name)", canWrite: false)
        await me.drainer.drain()
        let problem = try #require(try await me.problems().first)
        #expect(problem.reason == .refused)
        await me.drainer.discard(operationId: problem.id)
        #expect(try await row() == nil)
        #expect(try await me.isIdle())
    }

    private func setting(_ me: User) async throws {
        for isOn in [true, false] {
            try await me.queue.contacts.setUpdatesPicturesFromSocialNetworks(isOn, loginId: me.loginId)
            await me.drainer.drain()
            #expect(try await me.dav.updatesPicturesFromSocialNetworks() == isOn)
            _ = try await me.sync.runPass()
            #expect(
                try await me.store.preferenceValue(key: ContactWriter.socialPicturesKey, loginId: me.loginId)
                    == (isOn ? "yes" : "no"))
        }
    }
}
