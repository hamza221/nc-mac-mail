// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

/// A CalDAV server small enough to read, for tests about several requests that depend on each
/// other: a PUT after a lost answer, a MOVE that already happened.
///
/// What it answers was measured on Nextcloud 36 (WS-50): 412 for `If-Match` on a missing object
/// and for a MOVE onto a taken name, 409 with the recorded body for a second object of one UID,
/// 405 for a calendar that exists, 404 for a PUT into one that does not, an unchanged ETag after
/// a MOVE, no ETag after a PUT that scheduling rewrote, and no carriage return in what it reads
/// back.
actor FakeCalDAV: MailTransport {
    struct Object: Equatable {
        var text: String
        var version: Int
        var uid: String?
        var etag: String { "\"v\(version)\"" }
    }

    private(set) var objects: [String: Object] = [:]
    private(set) var calendars: Set<String>
    /// The text properties a PROPPATCH or MKCOL set, by calendar and local name.
    private(set) var properties: [String: [String: String]] = [:]
    /// `METHOD path`, in order.
    private(set) var log: [String] = []
    private(set) var bodies: [String] = []
    private(set) var headers: [[String: String]] = []
    private var version = 0
    private var lostAnswers: [String: Int] = [:]
    private var refusals: [String: Int] = [:]
    private var betweenReadAndWrite: String?
    private var gate: (method: String, reached: CheckedContinuation<Void, Never>)?
    private var held: CheckedContinuation<Void, Never>?
    /// The server adds `SCHEDULE-STATUS` to an organiser's object, and then sends no ETag.
    var rewritesOnPut = false

    init(calendars: Set<String>) { self.calendars = calendars }

    func setRewritesOnPut() { rewritesOnPut = true }

    @discardableResult
    func write(_ text: String, at path: String) -> String {
        version += 1
        let object = Object(text: text, version: version, uid: uid(text))
        objects[path] = object
        return object.etag
    }

    func remove(_ path: String) { objects[path] = nil }

    /// The next request of this method is carried out, and its answer never arrives.
    func loseAnswer(to method: String, after answered: Int = 0) { lostAnswers[method] = answered }
    /// Every request of this method, or of this `METHOD path`, is answered with a status and not
    /// carried out.
    func refuse(_ method: String, with status: Int) { refusals[method] = status }
    func accept(_ method: String) { refusals[method] = nil }
    /// Somebody else saves this right after the next time the object is read.
    func changeAfterRead(to text: String) { betweenReadAndWrite = text }

    /// Carries out the next request of this method and keeps its answer until ``release()``,
    /// whatever happens to the task that sent it. Returns when it has arrived.
    func hold(_ method: String) async {
        await withCheckedContinuation { gate = (method, $0) }
    }

    func waitUntilHolding() async {
        while gate == nil { await Task.yield() }
    }

    func release() {
        held?.resume()
        held = nil
    }

    func count(_ method: String) -> Int { log.filter { $0.hasPrefix(method + " ") }.count }
    func forget() { (log, bodies, headers) = ([], [], []) }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        let method = request.httpMethod ?? ""
        let path = url.path(percentEncoded: true)
        log.append("\(method) \(path)")
        bodies.append(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
        headers.append(request.allHTTPHeaderFields ?? [:])
        let answer =
            try (refusals["\(method) \(path)"] ?? refusals[method]).map { StubResponse(status: $0) }
            ?? answer(request, method, path)
        if let gate, gate.method == method {
            self.gate = nil
            await withCheckedContinuation { continuation in
                held = continuation
                gate.reached.resume()
            }
        }
        if let answered = lostAnswers[method] {
            lostAnswers[method] = answered == 0 ? nil : answered - 1
            if answered == 0 { throw URLError(.networkConnectionLost) }
        }
        let response = HTTPURLResponse(
            url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)
        return (answer.body, try #require(response))
    }

    private func answer(_ request: URLRequest, _ method: String, _ path: String) throws -> StubResponse {
        let held = objects[path]
        let ifMatch = request.value(forHTTPHeaderField: "If-Match")
        switch method {
        case "PUT":
            guard calendars.contains(folder(path)) else { return StubResponse(status: 404) }
            if let ifMatch, held?.etag != ifMatch { return StubResponse(status: 412) }
            if request.value(forHTTPHeaderField: "If-None-Match") == "*", held != nil {
                return try .fixture("dav-error-object-exists-ws46.xml", status: 412)
            }
            var text = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            if let taken = other(uid(text), in: folder(path), than: path) { return try conflict(with: taken) }
            guard rewritesOnPut else {
                let etag = write(text, at: path)
                return StubResponse(status: held == nil ? 201 : 204, headers: ["ETag": etag])
            }
            text = text.replacingOccurrences(of: "ATTENDEE;", with: "ATTENDEE;SCHEDULE-STATUS=1.2;")
            write(text, at: path)
            return StubResponse(status: held == nil ? 201 : 204)
        case "DELETE":
            if calendars.contains(path) {
                calendars.remove(path)
                objects = objects.filter { !$0.key.hasPrefix(path) }
                return StubResponse(status: 204)
            }
            if ifMatch != nil, held?.etag != ifMatch { return StubResponse(status: 412) }
            guard held != nil else { return StubResponse(status: 404) }
            objects[path] = nil
            return StubResponse(status: 204)
        case "MOVE":
            let destination = try #require(
                request.value(forHTTPHeaderField: "Destination").flatMap(URL.init(string:))
            ).path(percentEncoded: true)
            if objects[destination] != nil { return StubResponse(status: 412) }
            guard let held else { return StubResponse(status: 404) }
            guard calendars.contains(folder(destination)) else { return StubResponse(status: 409) }
            if let taken = other(held.uid, in: folder(destination), than: path) {
                return try conflict(with: taken)
            }
            objects[destination] = held
            objects[path] = nil
            return StubResponse(status: 201)
        case "PROPFIND":
            return listing(of: path)
        case "MKCOL":
            if !calendars.contains(path) { keepProperties(of: request, at: path) }
            return StubResponse(status: calendars.insert(path).inserted ? 201 : 405)
        case "PROPPATCH":
            keepProperties(of: request, at: path)
            return try .fixture("dav-calendar-proppatch-ws46.xml", status: calendars.contains(path) ? 207 : 404)
        case "REPORT":
            guard calendars.contains(path) else { return StubResponse(status: 404) }
            return report(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
        default:
            return StubResponse(status: 405)
        }
    }

    func setProperty(_ name: String, to value: String, of calendar: String) {
        properties[calendar, default: [:]][name] = value
    }

    private static let kept = ["displayname", "calendar-color", "calendar-order", "disable-alarm-notifications"]

    private func keepProperties(of request: URLRequest, at path: String) {
        let xml = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        for name in Self.kept {
            guard let start = xml.range(of: "\(name)>") ?? xml.range(of: "\(name) [^>]*>", options: .regularExpression),
                let end = xml.range(of: "</", range: start.upperBound..<xml.endIndex)
            else { continue }
            properties[path, default: [:]][name] = String(xml[start.upperBound..<end.lowerBound])
        }
    }

    private func listing(of home: String) -> StubResponse {
        var xml = """
            <?xml version="1.0"?><d:multistatus xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav" \
            xmlns:a="http://apple.com/ns/ical/" xmlns:nc="http://nextcloud.com/ns">
            """
        let prefixes = [
            "displayname": "d", "calendar-color": "a", "calendar-order": "a", "disable-alarm-notifications": "nc",
        ]
        for path in calendars where path.hasPrefix(home) {
            let values = (properties[path] ?? [:]).map { name, value in
                "<\(prefixes[name] ?? "d"):\(name)>\(value)</\(prefixes[name] ?? "d"):\(name)>"
            }
            xml += """
                <d:response><d:href>\(path)</d:href><d:propstat><d:prop><d:resourcetype><d:collection/>\
                <cal:calendar/></d:resourcetype>\(values.joined())</d:prop><d:status>HTTP/1.1 200 OK</d:status>\
                </d:propstat></d:response>
                """
        }
        return StubResponse(status: 207, body: Data((xml + "</d:multistatus>").utf8))
    }

    private func report(_ query: String) -> StubResponse {
        var xml = #"<?xml version="1.0"?><d:multistatus xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav">"#
        for (path, object) in objects where query.contains(path) {
            let text = object.text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\r", with: "")
            xml += """
                <d:response><d:href>\(path)</d:href><d:propstat><d:prop><d:getetag>\(object.etag)</d:getetag>\
                <cal:calendar-data>\(text)</cal:calendar-data></d:prop><d:status>HTTP/1.1 200 OK</d:status>\
                </d:propstat></d:response>
                """
            if let next = betweenReadAndWrite {
                betweenReadAndWrite = nil
                write(next, at: path)
            }
        }
        return StubResponse(status: 207, body: Data((xml + "</d:multistatus>").utf8))
    }

    private func conflict(with path: String) throws -> StubResponse {
        var answer = try StubResponse.fixture("dav-error-uid-conflict-ws34.xml", status: 409)
        answer.body = Data(
            String(decoding: answer.body, as: UTF8.self)
                .replacingOccurrences(of: "/remote.php/dav/calendars/user/personal/ws34-first.ics", with: path).utf8)
        return answer
    }

    private func folder(_ path: String) -> String { String(path[...(path.lastIndex(of: "/") ?? path.startIndex)]) }
    private func uid(_ text: String) -> String? {
        (try? ICalendar.parse(text))?.root.components.lazy.compactMap { $0.property("UID")?.rawValue }.first
    }
    private func other(_ uid: String?, in folder: String, than path: String) -> String? {
        objects.first { $0.key != path && $0.key.hasPrefix(folder) && $0.value.uid == uid }?.key
    }
}

/// One login without a mail account, two calendars, and a queue whose drainer the test runs.
struct CalendarWriteHarness {
    static let home = "/remote.php/dav/calendars/user/"
    static let personalPath = home + "personal/"
    static let workPath = home + "work/"
    static let me = "alice.vance@initech.example"

    let store: MailStore
    let server: FakeCalDAV
    let clock = TestClock()
    let loginId: Int64
    let personal: Int64
    let work: Int64
    let queue: MutationQueue
    let drainer: OperationDrainer
    let configuration: MutationQueueConfiguration
    let refreshed = Recorder()

    init(loginName: String = "user", store: MailStore? = nil, server: FakeCalDAV? = nil) async throws {
        let store = try store ?? MailStore.inMemory()
        let server = server ?? FakeCalDAV(calendars: [Self.personalPath, Self.workPath])
        let host = "https://cloud.example.com"
        loginId = try #require(
            try await store.ensureLogin(ServerIdentity(serverURL: host, loginName: loginName)).id)
        let rows = try await store.syncCalendars(
            [
                CalendarRecord(
                    loginId: loginId, url: host + Self.personalPath, displayName: "Personal", color: "#0082c9",
                    supportsTasks: true, isDefaultSchedule: true, position: 0, fetchedAt: 1),
                CalendarRecord(
                    loginId: loginId, url: host + Self.workPath, displayName: "Work", position: 1, fetchedAt: 1),
                CalendarRecord(
                    loginId: loginId, url: host + Self.home + "birthdays/", isWritable: false, position: 2,
                    fetchedAt: 1),
            ], loginId: loginId)
        personal = try #require(rows.first?.id)
        work = try #require(rows.dropFirst().first?.id)
        try await store.setMetaValue(
            #"["\#(Self.me)"]"#, forKey: MailStore.calendarOwnAddressesKey(loginId: loginId))

        let client = DAVClient(
            server: try #require(URL(string: host)),
            credentials: BasicCredentials(loginName: loginName, appPassword: "secret"), transport: server)
        let (clock, refreshed) = (clock, refreshed)
        let configuration = MutationQueueConfiguration(
            now: { clock.now }, calendar: CalendarWriteSender(store: store, client: client),
            refreshCalendars: { ids in for id in ids { refreshed.record(id) } })
        self.store = store
        self.server = server
        self.configuration = configuration
        queue = MutationQueue(store: store, configuration: configuration)
        drainer = OperationDrainer(store: store, loginId: loginId, configuration: configuration)
    }

    var writer: CalendarWriter { queue.calendar }

    func rows() async throws -> [PendingOperationRecord] { try await store.pendingOperations(loginId: loginId) }
    func conflict() async throws -> CalendarConflict { try #require(CalendarConflict.all(in: try await rows()).first) }

    /// The recorded weekly stand-up, with an organiser and two attendees.
    static func standup() throws -> ICalendar { try ICalendar.parse(try FixtureBytes.data("event-standup.ics")) }
    static let standupUID = "ws17-standup-1a2b"

    /// On the server and mirrored, as a sync leaves it.
    @discardableResult
    func seed(_ calendar: ICalendar? = nil, name: String = "a.ics") async throws -> CalendarObjectRecord {
        let text = try (calendar ?? Self.standup()).text
        let href = Self.personalPath + name
        let etag = await server.write(text, at: href)
        let row = try #require(CalendarObjectWrite(ics: text, href: href, etag: etag, ownAddresses: [Self.me]))
        try await store.upsert(calendarObjects: [row], calendarId: personal)
        return try #require(try await store.calendarObject(calendarId: personal, href: href))
    }

    /// The object as the mirror has it now.
    func object(uid: String = Self.standupUID) async throws -> CalendarObjectRecord {
        try #require(try await store.calendarObjects(uid: uid, loginId: loginId).first)
    }

    /// Whether the mirror has the server's text and ETag.
    func isSettled(_ path: String) async throws -> Bool {
        let held = await server.objects[path]
        let row = try await object()
        func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\r", with: "") }
        return held != nil && row.href == path && plain(row.ics) == plain(held?.text) && row.etag == held?.etag
    }

    func snapshot(uid: String = Self.standupUID) async throws -> [Snapshot] {
        var result: [Snapshot] = []
        for var row in try await store.calendarObjects(uid: uid, loginId: loginId) {
            let people = try await store.calendarAttendees(objectId: row.id)
            // The two that say which row it is rather than what is in it.
            row.id = 0
            row.version = 0
            result.append(Snapshot(object: row, attendees: people.map { "\($0.email) \($0.partstat ?? "")" }))
        }
        return result
    }

    struct Snapshot: Equatable {
        var object: CalendarObjectRecord
        var attendees: [String]
    }

    /// Changes the first event of what the mirror has and saves it.
    func edit(_ change: (inout ICalComponent) -> Void) async throws {
        let object = try await object()
        try await writer.save(.updated(try ICalendar.parse(object.ics).edited(change)), to: object)
    }

    /// Somebody else's save, directly on the server.
    func editOnServer(
        _ path: String = Self.personalPath + "a.ics", _ change: (inout ICalComponent) -> Void
    )
        async throws
    {
        let held = try #require(await server.objects[path])
        await server.write(try ICalendar.parse(held.text).edited(change).text, at: path)
    }

    func onServer(_ path: String = Self.personalPath + "a.ics") async throws -> ICalEvent {
        let held = try #require(await server.objects[path])
        return try #require(try ICalendar.parse(held.text).events.first)
    }
}

extension ICalendar {
    func edited(_ change: (inout ICalComponent) -> Void) -> ICalendar {
        var result = self
        for index in result.root.components.indices where result.root.components[index].isCalendarEntry {
            change(&result.root.components[index])
            break
        }
        return result
    }
}

extension ICalComponent {
    mutating func setTime(_ start: String, _ end: String) {
        let zone = [DirectoryParameter(name: "TZID", values: ["Europe/Berlin"])]
        setProperty("DTSTART", to: start, parameters: zone)
        setProperty("DTEND", to: end, parameters: zone)
    }
}
