// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// WS-63's live acceptance, in two halves that somebody reads and writes with curl from outside:
///
/// 1. `ws63-full` is made here with every property the editor has. Read it back with curl.
///    It gets its picture from `ws63-picture.png` in the user's Files, which has to be there before.
/// 2. `ws63-curl` has to be in the "Contacts" book before. One field of it is edited here; compare it with
///    what was sent.
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_CONTACT_EDITOR=http://nextcloud.local TEST_RUNNER_NCMAIL_LIVE_USER=admin \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=admin xcodebuild … \
///   -only-testing:NextcloudMailTests/ContactEditorLiveTests test
/// ```
///
/// Both cards stay, for the reader to look at and delete.
@Suite("Contact editor against a live server", .serialized)
@MainActor
struct ContactEditorLiveTests {
    nonisolated static let server = ProcessInfo.processInfo.environment["NCMAIL_LIVE_CONTACT_EDITOR"]

    private struct Live {
        let store: MailStore
        let dav: DAVClient
        let mail: MailClient
        let loginId: Int64
        let configuration: MutationQueueConfiguration
        let queue: MutationQueue
        let sync: ContactsSync
        let book: AddressBookRecord

        var actions: ContactsActions { ContactsActions(loginId: loginId, store: store, queue: queue) }

        func drain() async throws {
            await OperationDrainer(store: store, loginId: loginId, configuration: configuration).drain()
            #expect(try await queue.pendingDAVWrites(loginId: loginId).isEmpty)
        }

        func contact(_ uid: String) async throws -> ContactRecord? {
            _ = try await sync.runPass()
            return try await store.contacts(addressBookId: book.id ?? 0).first { $0.uid == uid }
        }
    }

    private func live() async throws -> Live {
        let environment = ProcessInfo.processInfo.environment
        let server = try #require(Self.server.flatMap(URL.init(string:)))
        let credentials = BasicCredentials(
            loginName: try #require(environment["NCMAIL_LIVE_USER"]),
            appPassword: try #require(environment["NCMAIL_LIVE_PASSWORD"]))
        let store = try MailStore.inMemory()
        let dav = DAVClient(server: server, credentials: credentials)
        let mail = MailClient(server: server, credentials: credentials, clientVersion: "ws63-live")
        let identity = ServerIdentity(serverURL: server, loginName: credentials.loginName)
        let loginId = try #require(try await store.ensureLogin(identity).id)
        let configuration = MutationQueueConfiguration(dav: ContactWriteHandler(store: store, client: dav))
        let queue = MutationQueue(store: store, configuration: configuration)
        let sync = ContactsSync(
            store: store, client: dav, loginId: loginId,
            pendingWrites: { try await queue.pendingDAVWrites(loginId: loginId) })
        _ = try await sync.runPass()
        let book = try #require(
            try await store.addressBooks(loginId: loginId).first {
                $0.sharedBy == nil && !$0.isReadOnly && $0.url.hasSuffix("/contacts/")
            })
        return Live(
            store: store, dav: dav, mail: mail, loginId: loginId, configuration: configuration, queue: queue,
            sync: sync, book: book)
    }

    /// Every property the editor has, each with a value that has to be escaped where that can happen.
    private static func full() throws -> ContactDraft {
        var draft = ContactDraft.new(uid: "ws63-full", categories: ["ws63 Group, one"])
        draft.formattedName = "WS63 Ada Forty"
        (draft.prefix, draft.given, draft.additional, draft.family, draft.suffix) = (
            "Dr.", "Ada", "Mary", "Forty", "Jr."
        )
        (draft.nickname, draft.title) = ("Addie, Countess", "Head chef")
        (draft.organization, draft.department) = ("Dragonfly Inn, Ltd", "Kitchen")
        for field in ContactField.allCases where field.rows == nil { draft.add(field) }
        draft.birthday = VCardDate(year: nil, month: 2, day: 14)
        draft.anniversary = VCardDate(year: 2010, month: 6, day: 21)
        draft.deathDate = VCardDate(year: 2090, month: 3, day: 1)
        draft.gender = VCardGender(code: "O")
        draft.manager = VCardManager(name: "WS63 Boss", uid: "ws63-curl")
        for (field, text) in [
            (ContactField.phoneticFirstName, "Ay-da"), (.phoneticLastName, "For-ty"),
            (.birthplace, "Hartford; CT"), (.deathplace, "Kiel"), (.note, "First line\r\nSecond; line"),
            (.relationship, "FRIEND"), (.timeZone, "Europe/Berlin"),
        ] { draft[field] = text }
        draft.isExcludedFromBirthdayCalendar = true
        var email = VCardRow(.email, value: "ws63-boat@example.org")
        email.choose(label: "Boat house")
        draft.rows = [
            .init(.phone, value: "+49 30 1234567", types: "WORK,CELL"), .init(email),
            .init(.email, value: "ws63@example.org", types: "WORK"), .init(.cloud, value: "ada@cloud.example.org"),
            .init(.address, components: ["", "Floor 2", "Main St; 5", "Stars Hollow", "CT", "06001", "USA"]),
            .init(.url, value: "dragonfly.example/a,b"),
            .init(.social, value: "https://social.example/@ada", types: "MASTODON"),
            .init(.pronouns, value: "she/her"), .init(.pronouns, value: "they/them"),
            .init(.messenger, value: "@ada:example.org", types: "MATRIX"), .init(.location, value: "52.52, 13.405"),
            .init(.language, value: "de"), .init(.language, value: "fr"),
            .init(.related, value: "Sam Forty", types: "SPOUSE"),
        ]
        #expect(Set(draft.rows.map(\.row.field)) == Set(VCardField.allCases))
        #expect(draft.shown == Set(ContactField.allCases.filter { $0.rows == nil }))
        #expect(draft.problems.isEmpty)
        return draft
    }

    @Test(.enabled(if: server != nil), .timeLimit(.minutes(3)))
    func aCardWithEverythingIsMadeHere() async throws {
        let live = try await live()
        let draft = try Self.full()
        try await live.actions.create(draft, in: live.book)
        try await live.drain()
        // What comes back from the server says the same.
        let back = try #require(try await live.contact("ws63-full"))
        let card = try #require(try VCardParser.parse(back.vcard).first)
        let sent = draft.card(now: .now)
        #expect(ContactFact.all(card).map(\.spoken) == ContactFact.all(sent).map(\.spoken))
        #expect(card.note == "First line\nSecond; line" && card.categories == ["ws63 Group, one"])
        #expect(card.isExcludedFromBirthdayCalendar)
        #expect(!ContactDraft(card: card).hasChanges)
    }

    @Test(.enabled(if: server != nil), .timeLimit(.minutes(3)))
    func oneFieldOfACardFromCurlIsEditedHere() async throws {
        let live = try await live()
        let record = try #require(try await live.contact("ws63-curl"), "PUT ws63-curl.vcf first")
        var draft = ContactDraft(card: try #require(try VCardParser.parse(record.vcard).first))
        draft[.birthplace] = "Edited, here"
        try await live.actions.save(draft, over: record, in: live.book)
        try await live.drain()
    }

    @Test(.enabled(if: server != nil), .timeLimit(.minutes(3)))
    func aPictureComesFromNextcloudFiles() async throws {
        let live = try await live()
        let files = FilesListingSync(store: live.store, dav: live.dav, client: live.mail, loginId: live.loginId)
        let entry = FilesEntry(
            path: "/ws63-picture.png", name: "ws63-picture.png", isFolder: false, mime: "image/png", size: 1_000)
        let data = try await ContactPhotoTools.picture(
            entry, sync: files, store: live.store, loginId: live.loginId
        ).get()
        let image = try #require(ContactPhotoTools.cgImage(data))
        let picture = try #require(
            ContactPhotoTools.croppedJPEG(
                image,
                rect: ContactPhotoTools.cropRect(
                    imageSize: CGSize(width: image.width, height: image.height), zoom: 1, center: .zero)))
        let record = try #require(try await live.contact("ws63-full"))
        var draft = ContactDraft(card: try #require(try VCardParser.parse(record.vcard).first))
        draft.photo = .set(picture, subtype: "jpeg")
        try await live.actions.save(draft, over: record, in: live.book)
        try await live.drain()
        let back = try #require(try await live.contact("ws63-full"))
        #expect(try VCardParser.parse(back.vcard).first?.photo?.data == picture)
    }
}
