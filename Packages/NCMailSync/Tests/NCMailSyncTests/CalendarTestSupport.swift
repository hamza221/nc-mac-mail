// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

/// ``CalendarSync`` for one login against the answers recorded for WS-49: the login's home with
/// a scratch calendar, a subscription to it, and the home of alice, who delegates to the login.
///
/// The first matching stub answers, so a test registers its own before `stubDefaults()`.
struct CalendarHarness {
    static let scratch = "https://cloud.example.com/remote.php/dav/calendars/user/ncmail-ws49-a/"
    static let subscription = "https://cloud.example.com/remote.php/dav/calendars/user/ncmail-ws49-sub/"
    static let alice = "https://cloud.example.com/remote.php/dav/principals/users/alice/"
    static let path = "/remote.php/dav/calendars/user/ncmail-ws49-a/"

    static let discovery: RequestMatcher = .propfind && .path("/remote.php/dav")
    static let principal: RequestMatcher =
        .propfind && .pathSuffix("/principals/users/user") && .bodyContains("calendar-user-address-set")
    static let delegators: RequestMatcher = .propfind && .bodyContains("group-membership")
    static let home: RequestMatcher =
        .propfind && .pathSuffix("/calendars/user") && .header("X-NC-CalDAV-Webcal-Caching", "On")
    static let aliceHome: RequestMatcher =
        .propfind && .pathSuffix("/calendars/alice") && .header("X-NC-CalDAV-Webcal-Caching", "On")
    static let sync: RequestMatcher =
        .report && .pathSuffix("/ncmail-ws49-a") && .bodyContains("sync-collection")
    static let multiget: RequestMatcher =
        .report && .pathSuffix("/ncmail-ws49-a") && .bodyContains("calendar-multiget")

    let base: ContactsHarness
    var store: MailStore { base.store }
    var transport: FakeTransport { base.transport }
    var loginId: Int64 { base.loginId }

    init() async throws {
        base = try await ContactsHarness()
    }

    /// Everything a pass asks for, with the scratch calendar as it was first.
    func stubDefaults() async throws {
        await stub(Self.discovery, "dav-current-user-principal.xml")
        await stub(Self.principal, "dav-principal-ws46.xml")
        await stub(Self.delegators, "dav-delegators-none-ws49.xml")
        await stub(.propfind && .pathSuffix("/principals/users/alice"), "dav-delegator-principal-ws49.xml")
        await stub(Self.home, "dav-calendar-home-ws49.xml")
        await stub(.propfind && .pathSuffix("/calendars/user"), "dav-calendar-home-subscriptions-ws49.xml")
        await stub(Self.aliceHome, "dav-delegator-home-ws49.xml")
        await stub(.propfind && .pathSuffix("/calendars/alice"), "dav-delegator-home-subscriptions-ws49.xml")
        await stub(Self.sync, "dav-calendar-sync-initial-ws49.xml")
        await stub(Self.multiget, "dav-calendar-multiget-ws49.xml")
        await stub(.propfind && .pathSuffix("/ncmail-ws49-sub"), "dav-subscription-etags-ws49.xml")
        await stub(.report && .pathSuffix("/ncmail-ws49-sub"), "dav-subscription-multiget-ws49.xml")
        // Every other calendar answers "nothing in here".
        await stub(.report && .bodyContains("sync-collection"), "dav-sync-empty.xml")
    }

    func stub(_ matcher: RequestMatcher, _ fixture: String, status: Int = 207) async {
        do {
            await transport.stub(matcher, with: try .fixture(fixture, status: status))
        } catch {
            Issue.record("no fixture \(fixture)")
        }
    }

    func stub(_ matcher: RequestMatcher, sequence: [(String, Int)]) async throws {
        await transport.stubSequence(matcher, try sequence.map { try .fixture($0.0, status: $0.1) })
    }

    /// - Parameter version: the server's, which decides about delegation. Nil: never checked.
    func calendarSync(
        version: Int? = 36,
        pending: @escaping @Sendable () async throws -> [DAVWrite] = { [] },
        now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }
    ) -> CalendarSync {
        let snapshot = version.map {
            ServerSnapshot(
                version: ServerVersion($0), apps: [], capabilities: .object([:]),
                checkedAt: Date(timeIntervalSince1970: 0))
        }
        return CalendarSync(
            store: store, client: base.client, loginId: loginId, pendingWrites: pending, snapshot: { snapshot },
            now: now)
    }

    func calendar(_ url: String = Self.scratch) async throws -> CalendarRecord {
        try #require(try await store.calendars(loginId: loginId).first { $0.url == url })
    }

    /// The mirrored file names of one calendar, sorted.
    func names(_ url: String = Self.scratch) async throws -> [String] {
        let id = try #require(try await calendar(url).id)
        return try await store.calendarObjectETags(calendarId: id).keys
            .map { String($0.split(separator: "/").last ?? "") }.sorted()
    }

    func object(_ name: String) async throws -> CalendarObjectRecord? {
        try await store.calendarObject(calendarId: try #require(try await calendar().id), href: Self.path + name)
    }

    func bodies(_ matcher: RequestMatcher) async -> [String] {
        await transport.requests.filter { matcher.matches($0) }
            .map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
    }

    func put(_ name: String) -> DAVWrite {
        DAVWrite(
            operationId: 1, kind: .calendarUpdate,
            payload: DAVWritePayload(loginId: loginId, href: Self.path + name, body: ""))
    }
}

/// Queued writes a test adds and removes while the sync reads them.
actor PendingWrites {
    private(set) var writes: [DAVWrite] = []

    func set(_ writes: [DAVWrite]) { self.writes = writes }
}
