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

/// WS-66 against a live server, through the queue the app uses: an address book is shared, given for
/// editing, taken back and left; a jCard is imported into a new one; two contacts are merged, ten moved, one
/// cloned. What the server then has is asked with requests of the test's own.
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_BOOKS=http://nextcloud.local TEST_RUNNER_NCMAIL_LIVE_USER=admin \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=admin TEST_RUNNER_NCMAIL_LIVE_SHARE_USER=alice \
///   TEST_RUNNER_NCMAIL_LIVE_SHARE_PASSWORD=alice \
///   xcodebuild … -only-testing:NextcloudMailTests/ContactBooksLiveTests test
/// ```
///
/// The two address books are deleted at the end, unless `TEST_RUNNER_NCMAIL_LIVE_KEEP=1`.
@Suite("Address books, import, merge and moving, live", .serialized)
@MainActor
struct ContactBooksLiveTests {
    nonisolated static let server = ProcessInfo.processInfo.environment["NCMAIL_LIVE_BOOKS"].flatMap(URL.init(string:))

    private struct Login {
        let dav: DAVClient
        let identity: ServerIdentity
        let store: MailStore
        let loginId: Int64
        let queue: MutationQueue
        let drainer: OperationDrainer
        let sync: ContactsSync
        var actions: AddressBookActions { AddressBookActions(loginId: loginId, store: store, queue: queue) }

        init(_ server: URL, _ user: String, _ password: String) async throws {
            // A Mac that naps during the run counts the nap towards the usual minute.
            // swiftlint:disable ncm_no_urlsession_outside_net
            let patient = URLSessionConfiguration.ephemeral
            patient.timeoutIntervalForRequest = 3600
            dav = DAVClient(
                server: server, credentials: BasicCredentials(loginName: user, appPassword: password),
                transport: URLSessionTransport(session: URLSession(configuration: patient)))
            // swiftlint:enable ncm_no_urlsession_outside_net
            identity = ServerIdentity(serverURL: server, loginName: user)
            store = try MailStore.inMemory()
            loginId = try #require(try await store.ensureLogin(identity).id)
            let configuration = MutationQueueConfiguration(dav: ContactWriteHandler(store: store, client: dav))
            let queue = MutationQueue(store: store, configuration: configuration)
            self.queue = queue
            drainer = OperationDrainer(store: store, loginId: loginId, configuration: configuration)
            sync = ContactsSync(
                store: store, client: dav, loginId: loginId,
                pendingWrites: { [loginId] in try await queue.pendingDAVWrites(loginId: loginId) })
            _ = try await sync.runPass()
        }

        /// Sends everything, reads everything, and expects that nothing is left or refused.
        func settle() async throws {
            for _ in 0..<5 where try await !store.pendingOperations(loginId: loginId).isEmpty { await drainer.drain() }
            #expect(try await store.pendingOperations(loginId: loginId).isEmpty)
            _ = try await sync.runPass()
        }

        func book(_ name: String) async throws -> AddressBookRecord? {
            try await store.addressBooks(loginId: loginId).first { $0.displayName?.hasPrefix(name) == true }
        }

        /// The cards the server has in a book, by UID.
        func cards(_ book: AddressBookRecord) async throws -> [String: VCard] {
            let url = try #require(URL(string: book.url))
            let hrefs = try await dav.propfind(url, depth: .one, properties: [.getetag]).map(\.href)
                .filter { $0.hasSuffix(".vcf") }
            guard !hrefs.isEmpty else { return [:] }
            return Dictionary(
                try await dav.addressbookMultiget(url, hrefs: hrefs).compactMap { resource in
                    guard let text = resource.addressData, let card = try VCardParser.parse(text).first,
                        let uid = card.uid
                    else { return nil }
                    return (uid, card)
                }
            ) { first, _ in first }
        }
    }

    @Test(.enabled(if: server != nil), .timeLimit(.minutes(60)))
    func everythingTheViewsDoReachesTheServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        let server = try #require(Self.server)
        let user = try #require(environment["NCMAIL_LIVE_USER"])
        let friend = try #require(environment["NCMAIL_LIVE_SHARE_USER"])
        let me = try await Login(server, user, try #require(environment["NCMAIL_LIVE_PASSWORD"]))
        let run = UUID().uuidString.prefix(6).lowercased()
        let (homeName, newName) = ("ws66-home-\(run)", "ws66-import-\(run)")
        func clean() async {
            guard environment["NCMAIL_LIVE_KEEP"] != "1" else { return }
            for name in [homeName, newName] {
                if let url = try? await me.book(name).flatMap({ URL(string: $0.url) }) { try? await me.dav.delete(url) }
            }
        }
        do {
            try await steps(
                me: me, friend: friend, friendPassword: try #require(environment["NCMAIL_LIVE_SHARE_PASSWORD"]),
                homeName: homeName, newName: newName, run: String(run), user: user, server: server)
        } catch {
            await clean()
            throw error
        }
        await clean()
    }

    private func steps(
        me: Login, friend: String, friendPassword: String, homeName: String, newName: String, run: String,
        user: String, server: URL
    ) async throws {
        try await me.actions.create(
            name: homeName, books: try await me.store.addressBooks(loginId: me.loginId),
            fallbackHome: AddressBookActions.fallbackHome(serverURL: server, userId: user))
        try await me.settle()
        let home = try #require(try await me.book(homeName))

        // Shares, as the sheet shows them.
        let sharing = AddressBookSharing(home, store: me.store, queue: me.queue, drainer: me.drainer)
        let watching = Task { await sharing.observe() }
        defer { watching.cancel() }
        func share() async throws -> (canWrite: Bool, name: String?)? {
            try await me.dav.shares(of: try #require(URL(string: home.url)))
                .first { $0.principal.hasSuffix("/\(friend)") }.map { ($0.canWrite, $0.displayName) }
        }
        let alice = ShareeSuggestion(shareWith: friend, type: "user", displayName: friend.capitalized)
        await sharing.share(with: alice)
        try await wait { sharing.rows.first.map(AddressBookSharing.note) == "Waiting to be sent" }
        try await me.settle()
        #expect(try await share()?.canWrite == false)
        try await wait { sharing.rows.first?.share.pendingChange == nil }
        await sharing.setCanWrite(try #require(sharing.rows.first), true)
        try await me.settle()
        #expect(try await share()?.canWrite == true)

        // The other side sees it, and leaves.
        let them = try await Login(server, friend, friendPassword)
        let theirs = try #require(try await them.book(homeName))
        #expect(theirs.canBeLeft && !theirs.isReadOnly)
        try await them.actions.leave(theirs)
        #expect(try await them.book(homeName) == nil)
        try await them.settle()
        #expect(try await them.book(homeName) == nil)
        _ = try await me.sync.runPass()
        #expect(try await me.book(homeName) != nil)

        // Shared again and taken back.
        await sharing.share(with: alice)
        try await me.settle()
        try await wait { sharing.rows.first?.share.pendingChange == nil }
        await sharing.remove(try #require(sharing.rows.first))
        try await wait { sharing.rows.first.map(AddressBookSharing.note) == "Waiting to be removed" }
        try await me.settle()
        #expect(try await share() == nil)
        try await wait { sharing.rows.isEmpty }

        // Twelve contacts and a jCard, in one import into two books.
        let folder = FileManager.default.temporaryDirectory.appending(path: "ws66-live-\(run)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let people = (0..<12).map { index in
            "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ws66-\(run)-\(index)\r\nFN:Ws66 Person \(index)\r\nN:Person \(index);Ws66;;;\r\n"
                + "item1.EMAIL:person\(index)@ws66.example.org\r\nitem1.X-ABLABEL:Desk \(index)\r\n"
                + "NOTE:Note \(index)\r\nX-WS66-OWN:own \(index)\r\nEND:VCARD\r\n"
        }.joined()
        let vcf = folder.appending(path: "people.vcf")
        let jcard = folder.appending(path: "\(newName).json")
        try Data(people.utf8).write(to: vcf)
        try FixtureBytes.data("contact-full-ws62.jcard.json").write(to: jcard)
        let login = ContactImportLogin(id: "me", identity: me.identity, title: user, fallbackHome: "/")
        let model = ContactImportModel(logins: [login], store: me.store, queue: { _ in me.queue })
        let observing = Task { await model.observe() }
        defer { observing.cancel() }
        try await wait { model.books["me"] != nil }
        await model.add([vcf, jcard])
        let homeId = try #require(home.id)
        await model.choose(.book(homeId), for: model.files[0].id)
        await model.choose(.new(login: "me"), for: model.files[1].id)
        model.start()
        await model.finish()
        #expect(model.phase == .finished(.init(imported: 13)))
        try await me.settle()
        let made = try #require(try await me.book(newName))
        let imported = try #require(try await me.cards(made).values.first)
        let original = try #require(try JCardReader.read(FixtureBytes.data("contact-full-ws62.jcard.json")).cards.first)
        #expect(imported.uid == original.uid && imported.formattedName == original.formattedName)
        #expect(imported.rows(.phone).count == original.rows(.phone).count)
        #expect(try await me.cards(home).count == 12)

        // Person 1 into Person 0, whose result stays in the other book; 1 was a favourite.
        let madeId = try #require(made.id)
        func contact(_ index: Int) async throws -> ContactRecord {
            let uid = "ws66-\(run)-\(index)"
            let contacts = try await me.store.contacts(addressBookId: homeId)
            return try #require(contacts.first { $0.uid == uid })
        }
        let one = try await contact(1)
        try await me.queue.perform(
            .contactFavorite(
                ContactWriteHandler.favoritePayload(loginId: me.loginId, contact: one, favorite: true)),
            loginId: me.loginId)
        try await me.settle()
        let (kept, other) = (try await contact(0), try await contact(1))
        let plan = ContactMergePlan(
            kept: try #require(try VCardParser.parse(kept.vcard).first),
            other: try #require(try VCardParser.parse(other.vcard).first))
        #expect(try await me.actions.merge(plan, kept: kept, other: other, into: madeId) == nil)
        try await me.settle()
        let merged = try #require(try await me.cards(made)["ws66-\(run)-0"])
        #expect(Set(merged.rows(.email).map(\.label)) == ["Desk 0", "Desk 1"])
        #expect(Set(merged.properties("X-WS66-OWN").map(\.rawValue)) == ["own 0", "own 1"])
        #expect(merged.note == "Note 0\n\nNote 1")
        #expect(try await me.cards(home).count == 10)
        #expect(try await me.store.contact(id: try #require(kept.id))?.isFavorite == true)

        // The other ten, and one of them again.
        let ten = try await me.store.contacts(addressBookId: homeId)
        let result = try await me.queue.contacts.move(ten.compactMap(\.id) + [try #require(kept.id)], to: madeId)
        #expect(result.moved.count == 10 && result.skipped.map(\.reason) == [.alreadyThere])
        try await me.settle()
        #expect(try await me.cards(home).isEmpty)
        #expect(try await me.cards(made).count == 12)

        let copy = try await me.queue.contacts.clone(try #require(ten.first?.id), into: homeId)
        #expect(copy != nil)
        try await me.settle()
        let clone = try #require(try await me.cards(home).values.first)
        #expect(clone.uid != ten.first?.uid && clone.formattedName == ten.first?.displayName)
        #expect(try await me.cards(made).count == 12)
    }

    private func wait(_ condition: () -> Bool) async throws {
        let deadline = SuspendingClock.now + .seconds(10)
        while !condition() {
            try #require(SuspendingClock.now < deadline, "nothing changed")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
