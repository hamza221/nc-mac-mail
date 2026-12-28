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

/// A server that answers with recordings, one after the other per kind of request. The last one stays.
actor RecordedServer: MailTransport {
    struct Request: Sendable {
        let method: String
        let path: String
        let body: String
    }

    private var answers: [(method: String, part: String, bodies: [(status: Int, body: Data)])] = []
    private(set) var log: [Request] = []
    private var isOffline = false

    /// The first rule whose method and part of the address fit answers.
    func answer(_ method: String, _ part: String = "", with fixtures: [String]) throws {
        answers.append((method, part, try fixtures.map { (207, try FixtureBytes.data($0)) }))
    }

    func answer(_ method: String, _ part: String = "", status: Int, body: String = "") {
        answers.append((method, part, [(status, Data(body.utf8))]))
    }

    func goOffline() { isOffline = true }
    func forget() { answers = [] }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        let method = request.httpMethod ?? ""
        log.append(
            Request(
                method: method, path: url.absoluteString,
                body: String(decoding: request.httpBody ?? Data(), as: UTF8.self)))
        if isOffline { throw URLError(.notConnectedToInternet) }
        var answer: (status: Int, body: Data) = (404, Data())
        if let index = answers.firstIndex(where: {
            $0.method == method && ($0.part.isEmpty || url.absoluteString.contains($0.part))
        }) {
            answer = answers[index].bodies[0]
            if answers[index].bodies.count > 1 { answers[index].bodies.removeFirst() }
        }
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: nil)
        return (answer.body, try #require(response))
    }
}

/// A login with a calendar of every kind, a queue that sends nothing, and online commands that talk to a
/// ``RecordedServer``.
@MainActor
struct CalendarManagementFixture {
    let mirror: CalendarMirrorFixture
    let shell: CalendarShell
    let server = RecordedServer()
    /// The login's own, and by its address the recorded `ncmail-ws46-a-135362`.
    let own: Int64
    let second: Int64
    let kitchen: Int64
    let desk: Int64
    let feed: Int64

    var center: CalendarManagementCenter { shell.management }
    var store: MailStore { mirror.store }
    var login: Int64 { mirror.logins[0].id }
    var sessionId: String { mirror.logins[0].sessionId }

    /// - Parameter version: the server's; nil when it was never asked.
    init(version: Int? = 36, apps: [String] = ["calendar"], logins: [String] = ["user"]) async throws {
        let mirror = try await CalendarMirrorFixture(logins: logins)
        self.mirror = mirror
        own = try await mirror.calendar("Dragonfly Inn", color: "#0082C9", position: 0) {
            $0.url = "https://cloud0.example.invalid/remote.php/dav/calendars/user/ncmail-ws46-a-135362/"
            $0.canShare = true
            $0.canPublish = true
            $0.lastSyncAt = 1
        }
        second = try await mirror.calendar("Personal", color: "#E9A227", position: 1)
        kitchen = try await mirror.calendar("Kitchen", color: "#46BA61", position: 2) {
            $0.sharedBy = "principals/users/sookie"
            $0.ownerName = "Sookie St. James"
            $0.canShare = true
        }
        desk = try await mirror.calendar("Front desk", color: "#C98879", position: 3) {
            $0.delegatorURL = "https://cloud0.example.invalid/remote.php/dav/principals/users/michel/"
            $0.sharedBy = "principals/users/michel"
        }
        feed = try await mirror.calendar("School", color: "#B6469D", position: 4) {
            $0.sourceURL = "https://example.invalid/school.ics"
            $0.isWritable = false
        }
        let store = mirror.store
        if let version {
            for login in mirror.logins {
                try await store.save(
                    serverSnapshot: ServerSnapshotRecord(
                        loginId: login.id, serverVersion: "\(version).0.0", apps: apps, checkedAt: 1))
            }
        }
        shell = CalendarShell(store: store, clock: mirror.clock)
        let shell = shell
        shell.catalog.watch(mirror.logins.map { ($0.sessionId, $0.identity) })
        shell.writer = { _ in MutationQueue(store: store).calendar }
        let url = try #require(URL(string: "https://cloud0.example.invalid"))
        let credentials = BasicCredentials(loginName: "user", appPassword: "secret")
        let first = mirror.logins[0]
        let manager = CalendarManager(
            store: store, dav: DAVClient(server: url, credentials: credentials, transport: server),
            client: MailClient(server: url, credentials: credentials, transport: server), loginId: first.id,
            refresh: {})
        shell.management.manager = { $0 == first.sessionId ? manager : nil }
        #expect(await waitUntil { shell.catalog.isLoaded && shell.catalog.logins[0].calendars.count == 5 })
        if version != nil {
            #expect(
                await waitUntil {
                    shell.features.has(.publicCalendarPages, loginId: first.id) == apps.contains("calendar")
                })
            #expect(await waitUntil { (version ?? 0) < 34 || shell.features.has(.delegation, loginId: first.id) })
        }
    }

    func info(_ id: Int64) throws -> CalendarInfo { try #require(center.find(id)?.calendar) }
    func record(_ id: Int64) async throws -> CalendarRecord { try #require(try await store.calendar(id: id)) }
    func rows() async throws -> [PendingOperationRecord] { try await store.pendingOperations(loginId: login) }
    var catalogLogin: CalendarLogin { shell.catalog.logins[0] }

    func form(_ id: Int64) async throws -> CalendarFormModel {
        try #require(CalendarFormModel(try await record(id), sessionId: sessionId, center: center))
    }

    /// Who the login is, which every command that is not about one calendar asks first.
    func answerWhoIAm() async throws {
        try await server.answer(
            "PROPFIND", "/principals/users/user/calendar-proxy-write", with: ["dav-delegates-ws46.xml"])
        try await server.answer("PROPFIND", "/principals/users/user/calendar-proxy-read", with: ["dav-sync-empty.xml"])
        try await server.answer("PROPFIND", "/principals/users/alice", with: ["dav-delegator-principal-ws49.xml"])
        try await server.answer("PROPFIND", "/principals/users/user", with: ["dav-principal-ws46.xml"])
        try await server.answer("PROPFIND", "/calendars/user/", with: ["dav-calendar-home-ws46.xml"])
        try await server.answer("PROPFIND", "/remote.php/dav/", with: ["dav-current-user-principal.xml"])
    }
}
