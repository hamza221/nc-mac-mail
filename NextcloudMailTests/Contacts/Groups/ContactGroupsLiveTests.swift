// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// WS-64's live acceptance: group actions through the app's own queue and sync, read back from the
/// server.
///
/// ```
/// TEST_RUNNER_NCMAIL_LIVE_CONTACTS=http://nextcloud.local TEST_RUNNER_NCMAIL_LIVE_USER=admin \
///   TEST_RUNNER_NCMAIL_LIVE_PASSWORD=admin xcodebuild … -only-testing:NextcloudMailTests/ContactGroupsLiveTests test
/// ```
///
/// Everything is in one scratch address book, deleted at the end unless `NCMAIL_LIVE_KEEP=1`.
@Suite(
    "Contact groups against a live server", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCMAIL_LIVE_CONTACTS"] != nil))
@MainActor
struct ContactGroupsLiveTests {
    private struct Live {
        let store: MailStore
        let dav: DAVClient
        let loginId: Int64
        let sessionId: String
        let queue: MutationQueue
        let drainer: OperationDrainer
        let sync: ContactsSync
        let browser: ContactsBrowser
        let navigation: NavigationState
        let bookHref: String

        var bookURL: URL { dav.resolve(href: bookHref) }
        var model: ContactsLoginModel { browser.login(sessionId) }

        func ids(_ uids: String...) -> [Int64] {
            model.entries.filter { uids.contains($0.record.uid ?? "") }.map(\.id)
        }

        func href(_ uid: String) -> String { bookHref + uid + ".vcf" }

        /// Asks again when the network or the Mac went away for a moment, which is not what these
        /// tests are about.
        static func patiently<Result>(_ request: () async throws -> Result) async throws -> Result {
            for _ in 0..<20 {
                do { return try await request() } catch DAVError.transport { continue }
            }
            return try await request()
        }

        /// Sends everything, as often as the network needs.
        func drain() async throws {
            await drainer.drain()
            for _ in 0..<40 {
                if try await queue.pendingDAVWrites(loginId: loginId).isEmpty { return }
                await drainer.retryAll()
            }
        }

        func server() async throws -> [String: String] { try await Self.patiently { try await cards() } }

        private func cards() async throws -> [String: String] {
            let hrefs = try await dav.propfind(bookURL, depth: .one, properties: [.getetag]).map(\.href)
                .filter { $0.hasSuffix(".vcf") }
            var cards: [String: String] = [:]
            for start in stride(from: 0, to: hrefs.count, by: 100) {
                let part = Array(hrefs[start..<min(start + 100, hrefs.count)])
                for resource in try await dav.addressbookMultiget(bookURL, hrefs: part) {
                    guard let text = resource.addressData, let card = try VCardParser.parse(text).first else {
                        continue
                    }
                    cards[card.uid ?? ""] = text
                }
            }
            return cards
        }

        func groups() async throws -> [String: [String]] {
            try await server().mapValues { try VCardParser.parse($0).first?.categories ?? [] }
        }

        func put(_ uid: String, _ lines: [String]) async throws {
            let text = Self.card(uid, lines)
            _ = try await Self.patiently {
                try await dav.put(
                    dav.resolve(href: href(uid)), data: Data(text.utf8), contentType: "text/vcard; charset=utf-8")
            }
        }

        static func card(_ uid: String, _ lines: [String]) -> String {
            ([
                "BEGIN:VCARD", "VERSION:3.0", "PRODID:-//WS64//Other Client//EN", "UID:\(uid)", "FN:\(uid)",
                "N:;\(uid);;;", "item1.EMAIL;TYPE=INTERNET,WORK:\(uid)@example.org", "item1.X-ABLabel:_$!<Work>!$_",
                #"X-WS64-UNKNOWN;X-PARAM="kept, as is":opaque\;value"#,
            ] + lines + ["END:VCARD", ""]).joined(separator: "\r\n")
        }
    }

    private func live(_ body: (Live) async throws -> Void) async throws {
        let environment = ProcessInfo.processInfo.environment
        let server = try #require(environment["NCMAIL_LIVE_CONTACTS"].flatMap(URL.init(string:)))
        let credentials = BasicCredentials(
            loginName: try #require(environment["NCMAIL_LIVE_USER"]),
            appPassword: try #require(environment["NCMAIL_LIVE_PASSWORD"]))
        let folder = FileManager.default.temporaryDirectory.appending(path: "ws64-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try MailStore(url: folder.appending(path: "mirror.sqlite"))
        let dav = DAVClient(server: server, credentials: credentials)
        let identity = ServerIdentity(serverURL: server, loginName: credentials.loginName)
        let loginId = try #require(try await store.ensureLogin(identity).id)
        let sessionId = AccountSession.identifier(server: identity.serverURL, loginName: identity.loginName)
        let configuration = MutationQueueConfiguration(dav: ContactWriteHandler(store: store, client: dav))
        let queue = MutationQueue(store: store, configuration: configuration)
        let drainer = OperationDrainer(store: store, loginId: loginId, configuration: configuration)
        let sync = ContactsSync(
            store: store, client: dav, loginId: loginId,
            pendingWrites: { try await queue.pendingDAVWrites(loginId: loginId) })
        let browser = ContactsBrowser(store: store, queue: { _ in queue })

        let href = "/remote.php/dav/addressbooks/users/\(credentials.loginName)/ws64-groups/"
        do {
            try await Live.patiently { try await dav.delete(dav.resolve(href: href)) }
        } catch DAVError.notFound {}
        try await queue.perform(
            .addressBookCreate(
                DAVWritePayload(
                    loginId: loginId, href: href, displayName: "ws64-groups", before: .init(existed: false))),
            loginId: loginId)
        let live = Live(
            store: store, dav: dav, loginId: loginId, sessionId: sessionId, queue: queue, drainer: drainer, sync: sync,
            browser: browser, navigation: NavigationState(store: store), bookHref: href)
        try await live.drain()
        do {
            try await body(live)
        } catch {
            try? await Live.patiently { try await dav.delete(live.bookURL) }
            throw error
        }
        #expect(try await queue.pendingDAVWrites(loginId: loginId).isEmpty)
        if environment["NCMAIL_LIVE_KEEP"] != "1" {
            try await Live.patiently { try await dav.delete(live.bookURL) }
        }
    }

    private func measure(_ line: String) {
        FileHandle.standardError.write(Data("  [measured] live WS-64: \(line)\n".utf8))
    }

    private func pass(_ live: Live, people: Int) async throws {
        _ = try await Live.patiently { try await live.sync.runPass() }
        let ready = await waitUntil {
            live.model.entries.filter { $0.record.uid?.hasPrefix("ws64-") == true }.count == people
        }
        try #require(ready, "the mirror did not get \(people) people")
    }

    @Test
    func aGroupThatWasMadeAndRemovedOfflineLeavesFourUnharmedContacts() async throws {
        try await live { live in
            for (index, uid) in ["ws64-a", "ws64-b", "ws64-c", "ws64-d"].enumerated() {
                try await live.put(uid, index == 1 ? ["CATEGORIES:ws64-old"] : [])
            }
            try await pass(live, people: 4)
            let before = try await live.server()

            await live.browser.addToGroups(
                ["ws64-town"], contactIds: live.ids("ws64-a", "ws64-b", "ws64-c"), sessionId: live.sessionId)
            #expect(await waitUntil { live.model.members(of: "ws64-town").count == 3 })
            await live.browser.renameGroup(
                "ws64-town", to: "ws64-hollow", sessionId: live.sessionId, navigation: live.navigation)
            #expect(await waitUntil { live.model.members(of: "ws64-hollow").count == 3 })
            await live.browser.drop(
                [live.browser.dragPayload(for: live.ids("ws64-d")[0], sessionId: live.sessionId)], on: "ws64-hollow",
                sessionId: live.sessionId)
            #expect(await waitUntil { live.model.members(of: "ws64-hollow").count == 4 })
            await live.browser.removeGroup(
                "ws64-hollow", sessionId: live.sessionId, navigation: live.navigation)
            // Nothing was sent so far.
            #expect(try await live.server() == before)

            try await live.drain()
            func lines(_ cards: [String: String]) -> [String: [String]] {
                cards.mapValues {
                    $0.replacingOccurrences(of: "\r\n ", with: "").components(separatedBy: "\r\n")
                        .filter { !$0.hasPrefix("REV") }
                }
            }
            #expect(try await lines(live.server()) == lines(before))
            #expect(try await live.groups().values.flatMap(\.self) == ["ws64-old"])
        }
    }

    @Test
    func aGroupAddedElsewhereSurvivesARenameHere() async throws {
        try await live { live in
            try await live.put("ws64-merge", ["CATEGORIES:ws64-band,ws64-same", "NOTE:here"])
            try await pass(live, people: 1)
            await live.browser.renameGroup(
                "ws64-band", to: "ws64-combo", sessionId: live.sessionId, navigation: live.navigation)
            // The browser gets there first.
            try await live.put("ws64-merge", ["CATEGORIES:ws64-band,ws64-same,ws64-browser", "NOTE:there"])
            try await live.drain()
            #expect(try await live.groups()["ws64-merge"] == ["ws64-same", "ws64-browser", "ws64-combo"])
            #expect(try await live.server()["ws64-merge"]?.contains("NOTE:there") == true)
            // The mirror has the same card, before and after the next pass.
            #expect(await waitUntil { live.model.members(of: "ws64-browser").count == 1 })
            try await pass(live, people: 1)
            #expect(live.model.members(of: "ws64-combo").count == 1)
            #expect(live.model.members(of: "ws64-band").isEmpty)
        }
    }

    @Test
    func namesThatNeedEscapingComeBack() async throws {
        let names = ["ws64, comma", "ws64; semicolon", "ws64 🌟👩‍👩‍👧"]
        try await live { live in
            for uid in ["ws64-n1", "ws64-n2"] { try await live.put(uid, []) }
            try await pass(live, people: 2)
            await live.browser.addToGroups(names, contactIds: live.ids("ws64-n1", "ws64-n2"), sessionId: live.sessionId)
            try await live.drain()
            #expect(try await live.groups() == ["ws64-n1": names, "ws64-n2": names])
            // As another client of the server reads them: into an empty mirror.
            for id in live.ids("ws64-n1", "ws64-n2") {
                let record = try #require(try await live.store.contact(id: id))
                try await live.store.deleteContact(addressBookId: record.addressBookId, href: record.href)
            }
            try await live.put("ws64-n1", ["CATEGORIES:" + #"ws64\, comma,ws64\; semicolon,ws64 🌟👩‍👩‍👧"#])
            _ = try await Live.patiently { try await live.sync.runPass() }
            #expect(
                await waitUntil {
                    live.ids("ws64-n1").count == 1
                        && live.model.entries.first { $0.record.uid == "ws64-n1" }?.categories == names
                })
        }
    }

    @Test
    func twoHundredMembers() async throws {
        try await live { live in
            let clock = SuspendingClock()
            let uids = (0..<200).map { "ws64-m\(String(format: "%03d", $0))" }
            for uid in uids { try await live.put(uid, ["CATEGORIES:ws64-many"]) }
            try await pass(live, people: 200)
            #expect(live.model.members(of: "ws64-many").count == 200)

            var started = clock.now
            await live.browser.renameGroup(
                "ws64-many", to: "ws64-all", sessionId: live.sessionId, navigation: live.navigation)
            measure("rename of 200 queued in \(clock.now - started)")
            let write = try #require(
                try await live.queue.pendingDAVWrites(loginId: live.loginId).first {
                    $0.payload.href == live.href("ws64-m100")
                })
            await live.drainer.discard(operationId: write.operationId)

            started = clock.now
            try await live.drain()
            measure("199 renames drained in \(clock.now - started)")
            let groups = try await live.groups()
            #expect(groups["ws64-m100"] == ["ws64-many"])
            #expect(groups.filter { $0.value == ["ws64-all"] }.count == 199)
            #expect(await waitUntil { live.model.members(of: "ws64-all").count == 199 })
        }
    }
}
