// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

/// Contacts in the app's real window, with its real engines, against a server of any age and with any apps.
/// Off unless asked for. It makes one contact called `ncmail-servers-…` and deletes it again. The pictures and
/// what VoiceOver would read go to `ncmail-servers` in the sandbox's temporary directory:
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_CONTACTS=http://localhost:18931 TEST_RUNNER_NCMAIL_LIVE_USER=alice \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=… TEST_RUNNER_NCMAIL_LIVE_SECOND_USER=bob \
///   TEST_RUNNER_NCMAIL_LIVE_HAS=teams,invitations,talk,related \
///   xcodebuild … test -only-testing:NextcloudMailTests/ContactsServersLiveTests
/// ```
///
/// `NCMAIL_LIVE_HAS` is what this server offers; everything it does not name has to be hidden.
@Suite(
    "Contacts in the app against any server", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCMAIL_LIVE_CONTACTS"] != nil))
@MainActor
struct ContactsServersLiveTests {
    private let environment = ProcessInfo.processInfo.environment

    /// Until it holds, in time the Mac was awake.
    private func awake(_ condition: @MainActor () async throws -> Bool, limit: Duration = .seconds(60)) async -> Bool {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: limit)
        while clock.now < deadline {
            if (try? await condition()) == true { return true }
            try? await Task.sleep(for: .milliseconds(200), clock: clock)
        }
        return false
    }

    private func save(_ window: NSWindow, _ name: String) throws -> [String] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-servers")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(try ShellHost.image(of: window).representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
        let labels = Spoken.labels(window)
        try labels.joined(separator: "\n").write(
            to: folder.appending(path: "\(name).txt"), atomically: true, encoding: .utf8)
        return labels
    }

    private func window(_ content: some View, session: AppSession, size: CGSize) throws -> OffScreenWindow {
        let updater = AppUpdater(defaults: try #require(UserDefaults(suiteName: "ncmail-live-servers")))
        let controller = NSHostingController(
            rootView: content.environment(session).environment(updater).ncTheme(.nextcloud))
        controller.sceneBridgingOptions = .all
        let window = OffScreenWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentViewController = controller
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        return window
    }

    @Test func whatIsMissingIsHiddenAndTheRestWorks() async throws {
        let server = try #require(environment["NCMAIL_LIVE_CONTACTS"].flatMap(URL.init(string:)))
        let name = try #require(environment["NCMAIL_LIVE_USER"])
        let password = try #require(environment["NCMAIL_LIVE_PASSWORD"])
        let other = try #require(environment["NCMAIL_LIVE_SECOND_USER"])
        let has = Set((environment["NCMAIL_LIVE_HAS"] ?? "").split(separator: ",").map(String.init))
        let label = environment["NCMAIL_LIVE_LABEL"] ?? "server"
        let account = AccountSession(
            server: server, credentials: Credentials(server: server, loginName: name, appPassword: password))
        let store = try MailStore.inMemory()
        let loginId = try #require(try await store.ensureLogin(account.identity).id)
        let session = AppSession(store: store, initialTheme: .nextcloud, accounts: [account])
        session.connectCalendarToEngines()
        let main = try window(
            RootSplitView(session: session), session: session, size: CGSize(width: 1_300, height: 1_000))
        defer { main.close() }
        session.engine.start(accounts: [account])
        await session.calendar.load()
        session.navigation.select(.contacts(sessionId: account.id, scope: .all))

        #expect(await awake { try await store.serverSnapshot(loginId: loginId) != nil })
        #expect(
            await awake {
                try await store.serverResult(
                    kind: ServerResultKind.teams.rawValue, key: ServerResultKind.teamsKey, loginId: loginId) != nil
            })
        if has.contains("invitations") { #expect(await awake { Spoken.has("External invitations", in: main) }) }

        // CardDAV, through the queue: made, edited and put in a group, and there when asked for by address.
        let browser = ContactsBrowser(store: store) { session.engine.loginQueue(sessionId: $0) }
        let login = browser.login(account.id)
        #expect(await awake { login.books.count >= 2 })
        let mine = "ncmail-servers-\(UUID().uuidString.prefix(8).lowercased())"
        let book = try #require(ContactsActions.defaultBook(for: .all, books: login.books))
        var draft = ContactDraft.new(uid: mine, categories: [mine])
        draft.given = mine
        let actions = try #require(browser.actions(sessionId: account.id))
        let created = try #require(try await actions.create(draft, in: book))
        let dav = DAVClient(server: server, credentials: BasicCredentials(loginName: name, appPassword: password))
        let href = try #require(try await store.contact(id: created)?.href)
        func isSent() async throws -> Bool {
            try await !store.pendingOperations(loginId: loginId).contains {
                $0.kind.hasPrefix("contact")
            }
        }
        #expect(await awake { try await isSent() })
        let sent = try await dav.addressbookMultiget(dav.resolve(href: book.url), hrefs: [href])
        #expect(sent.first?.addressData?.contains("CATEGORIES:\(mine)") == true)
        #expect(await awake { Spoken.has(mine, in: main) })

        try await Task.sleep(for: .seconds(2))
        let sidebar = try save(main, "\(label)-main")
        for (text, feature) in [("New team…", "teams"), ("External invitations", "invitations")] {
            #expect(sidebar.contains { $0.contains(text) } == has.contains(feature), "\(text)")
        }

        // The account of somebody else, which has everything the server can add to a card.
        #expect(await awake { login.entries.contains { $0.record.uid == other } })
        let person = try #require(login.entries.first { $0.record.uid == other }?.id)
        browser.selection = [person]
        let card = try window(
            ContactsDetailColumn(sessionId: account.id, scope: .all).environment(browser), session: session,
            size: CGSize(width: 640, height: 900))
        defer { card.close() }
        #expect(await awake { Spoken.has("Shared items", in: card) })
        #expect(
            await awake {
                try await store.serverResult(
                    kind: ServerResultKind.relatedItems.rawValue, key: other, loginId: loginId) != nil
            })
        if has.contains("related") { #expect(await awake { Spoken.has("Deck boards", in: card) }) }
        try await Task.sleep(for: .seconds(2))
        let words = try save(card, "\(label)-card")
        #expect(words.contains("Talk") == has.contains("talk"))
        for text in ["Talk conversations", "Calendars", "Deck boards"] {
            #expect(words.contains { $0.contains(text) } == has.contains("related"), "\(text)")
        }
        #expect(!words.contains { $0.contains("could not be loaded") })

        let made = try #require(try await store.contact(id: created))
        try await actions.delete([made], books: login.books)
        #expect(await awake { try await isSent() })
        #expect(
            try await dav.addressbookMultiget(dav.resolve(href: book.url), hrefs: [href]).allSatisfy {
                $0.addressData == nil
            })
        session.engine.stopAll()
    }

    /// What WS-66 could not try: a login without any address book gets one, and an xCard file goes into it.
    /// Deletes every address book of the user named by `NCMAIL_LIVE_BOOKLESS_USER`, so only on a server made
    /// for tests.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NCMAIL_LIVE_BOOKLESS_USER"] != nil))
    func aLoginWithoutABookGetsOneAndTakesAnXCard() async throws {
        let server = try #require(environment["NCMAIL_LIVE_CONTACTS"].flatMap(URL.init(string:)))
        let name = try #require(environment["NCMAIL_LIVE_BOOKLESS_USER"])
        let password = try #require(environment["NCMAIL_LIVE_PASSWORD"])
        let dav = DAVClient(server: server, credentials: BasicCredentials(loginName: name, appPassword: password))
        let home = dav.davRoot.appending(path: "addressbooks/users/\(name)", directoryHint: .isDirectory)
        for book in try await dav.propfind(home, depth: .one, properties: [.resourcetype])
        where !book.href.contains("/z-") && !book.href.hasSuffix("/users/\(name)/") {
            try await dav.delete(dav.resolve(href: book.href))
        }

        let account = AccountSession(
            server: server, credentials: Credentials(server: server, loginName: name, appPassword: password))
        let store = try MailStore.inMemory()
        let loginId = try #require(try await store.ensureLogin(account.identity).id)
        let session = AppSession(store: store, initialTheme: .nextcloud, accounts: [account])
        let main = try window(
            RootSplitView(session: session), session: session, size: CGSize(width: 1_300, height: 1_000))
        defer { main.close() }
        session.engine.start(accounts: [account])
        session.navigation.select(.contacts(sessionId: account.id, scope: .all))
        #expect(
            await awake {
                let books = try await store.addressBooks(loginId: loginId)
                let waiting = try await store.pendingOperations(loginId: loginId)
                return books.contains { $0.displayName == "Contacts" } && waiting.isEmpty
            })

        let file = FileManager.default.temporaryDirectory.appending(path: "ws69-\(UUID().uuidString).xml")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(
            """
            <?xml version="1.0"?><vcards xmlns="urn:ietf:params:xml:ns:vcard-4.0"><vcard><uid><text>ws69-x</text></uid>\
            <fn><text>Lane Kim, drums</text></fn><n><surname>Kim</surname><given>Lane</given></n>\
            <email><text>lane@example.com</text></email></vcard></vcards>
            """.utf8
        ).write(to: file)
        let model = ContactImportModel(
            logins: ContactImportLogin.all([account]), store: store,
            queue: { session.engine.loginQueue(sessionId: $0) })
        let following = Task { await model.observe() }
        defer { following.cancel() }
        #expect(await awake { !model.books.isEmpty })
        await model.add([file])
        #expect(await awake { model.canStart })
        model.start()
        await model.finish()
        #expect(await awake { try await store.pendingOperations(loginId: loginId).isEmpty })
        let book = try #require(
            try await store.addressBooks(loginId: loginId).first { $0.displayName == "Contacts" })
        let bookId = try #require(book.id)
        let href = try #require(try await store.contacts(addressBookId: bookId).first { $0.uid == "ws69-x" }?.href)
        let card = try await dav.addressbookMultiget(dav.resolve(href: book.url), hrefs: [href]).first?.addressData
        #expect(card?.contains("Lane Kim\\, drums") == true && card?.contains("lane@example.com") == true)
        session.engine.stopAll()
    }
}
