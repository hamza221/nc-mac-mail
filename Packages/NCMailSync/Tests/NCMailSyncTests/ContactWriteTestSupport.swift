// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

/// A CardDAV server small enough to read, for tests about requests that depend on each other and for
/// a sync pass in the middle of them.
///
/// What it answers was measured on Nextcloud 36 (WS-65): 412 for `If-Match` on a missing card and for
/// a MOVE onto a taken name, the recorded 409 for a second card of one UID, 409 without a condition
/// for a MOVE into a book that is not there, an unchanged ETag after a MOVE, and 200 for a share it
/// skips.
actor FakeCardDAV: MailTransport {
    struct Card: Equatable {
        var text: String
        var version: Int
        var isFavorite = false
        var etag: String { "\"v\(version)\"" }
        var uid: String? { (try? VCardParser.parse(text).first)?.uid }
    }

    private(set) var cards: [String: Card] = [:]
    private(set) var books: [String] = []
    /// By book: principal to whether they may write.
    private(set) var shares: [String: [String: Bool]] = [:]
    private(set) var socialSetting = "null"
    /// `METHOD path`, in order.
    private(set) var log: [String] = []
    private(set) var headers: [[String: String]] = []
    private var version = 0
    /// Every change of a book, as its sync token counts them.
    private var changes: [(book: String, href: String)] = []
    private var lostAnswers: [String: Int] = [:]
    private var refusals: [String: Int] = [:]
    private var gate: (key: String, reached: CheckedContinuation<Void, Never>)?
    private var held: CheckedContinuation<Void, Never>?

    init(books: [String]) { self.books = books }

    @discardableResult
    func write(_ text: String, at path: String) -> String {
        version += 1
        cards[path] = Card(text: text, version: version, isFavorite: cards[path]?.isFavorite ?? false)
        changes.append((folder(path), path))
        return cards[path]?.etag ?? ""
    }

    func remove(_ path: String) {
        cards[path] = nil
        changes.append((folder(path), path))
    }

    func star(_ path: String) { cards[path]?.isFavorite = true }
    func removeBook(_ path: String) {
        books.removeAll { $0 == path }
        cards = cards.filter { !$0.key.hasPrefix(path) }
    }

    /// The next request of this method is carried out, and its answer never arrives.
    func loseAnswer(to method: String) { lostAnswers[method] = 0 }
    /// Every request of this method, or of this `METHOD path`, is refused and not carried out.
    func refuse(_ key: String, with status: Int) { refusals[key] = status }
    func accept(_ key: String) { refusals[key] = nil }

    /// Carries out the next request that matches this `METHOD` or `METHOD path`, or `write` for whichever
    /// changes something first, and keeps its answer
    /// until ``release()``. Returns when it has arrived.
    func hold(_ key: String) async { await withCheckedContinuation { gate = (key, $0) } }
    func waitUntilHolding() async { while gate == nil { await Task.yield() } }
    func release() {
        held?.resume()
        held = nil
    }

    func count(_ method: String) -> Int { log.filter { $0.hasPrefix(method + " ") }.count }
    /// The requests that change something.
    var writes: [String] {
        log.filter { line in !["PROPFIND ", "REPORT ", "GET "].contains { line.hasPrefix($0) } }
    }
    func header(_ name: String, ofLast method: String) -> String? {
        log.lastIndex { $0.hasPrefix(method + " ") }.flatMap { headers[$0][name] }
    }
    func forget() { (log, headers) = ([], []) }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        let method = request.httpMethod ?? ""
        let path = url.path(percentEncoded: true)
        log.append("\(method) \(path)")
        headers.append(request.allHTTPHeaderFields ?? [:])
        let answer =
            try (refusals["\(method) \(path)"] ?? refusals[method]).map { StubResponse.status($0) }
            ?? answer(request, method, path)
        let isWrite = !["PROPFIND", "REPORT", "GET"].contains(method)
        if let gate, gate.key == method || gate.key == "\(method) \(path)" || (gate.key == "write" && isWrite) {
            self.gate = nil
            await withCheckedContinuation { continuation in
                held = continuation
                gate.reached.resume()
            }
        }
        if lostAnswers.removeValue(forKey: method) != nil { throw URLError(.networkConnectionLost) }
        let response = HTTPURLResponse(
            url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)
        return (answer.body, try #require(response))
    }

    private func answer(_ request: URLRequest, _ method: String, _ path: String) throws -> StubResponse {
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        let ifMatch = request.value(forHTTPHeaderField: "If-Match")
        let card = cards[path]
        if ifMatch != nil, card?.etag != ifMatch { return .status(412) }
        if request.value(forHTTPHeaderField: "If-None-Match") == "*", card != nil { return .status(412) }
        switch method {
        case "PUT" where path.hasSuffix("enableSocialSync"):
            socialSetting = body.contains("yes") ? "yes" : "no"
            return .json("[]")
        case "GET":
            return .json("\"\(socialSetting)\"")
        case "PUT":
            guard books.contains(folder(path)) else { return .status(409) }
            let uid = Card(text: body, version: 0).uid
            if let taken = other(uid, in: folder(path), than: path) { return try conflict(with: taken) }
            let etag = write(body, at: path)
            return StubResponse(status: card == nil ? 201 : 204, body: Data(), headers: ["ETag": etag])
        case "DELETE":
            if books.contains(path) {
                removeBook(path)
                return .status(204)
            }
            guard card != nil else { return .status(404) }
            remove(path)
            return .status(204)
        case "MOVE":
            let destination = try #require(
                request.value(forHTTPHeaderField: "Destination").flatMap(URL.init(string:))
            ).path(percentEncoded: true)
            if cards[destination] != nil { return .status(412) }
            guard let card else { return .status(404) }
            guard books.contains(folder(destination)) else { return .status(409) }
            if let taken = other(card.uid, in: folder(destination), than: path) { return try conflict(with: taken) }
            cards[destination] = card
            cards[path] = nil
            changes += [(folder(path), path), (folder(destination), destination)]
            return .status(201)
        case "MKCOL":
            guard !books.contains(path) else { return .status(405) }
            books.append(path)
            return .status(201)
        case "POST":
            change(sharesOf: path, body)
            return .status(200)
        case "PROPPATCH":
            guard card != nil else { return .status(404) }
            cards[path]?.isFavorite = body.contains("<nc:favorite>1")
            return try .fixture("dav-ws35-favorite-proppatch.xml", status: 207)
        case "PROPFIND":
            return try listing(path, body)
        case "REPORT":
            guard books.contains(path) else { return .status(404) }
            return body.contains("sync-collection") ? changes(of: path, body) : multiget(body)
        default:
            return .status(405)
        }
    }

    /// Nobody can share with `nobody`, which is skipped without a word.
    private func change(sharesOf book: String, _ body: String) {
        guard let principal = text(in: body, "d:href"), !principal.hasSuffix("/nobody") else { return }
        shares[book, default: [:]][principal] = body.contains("<o:set>") ? body.contains("read-write") : nil
    }

    private func listing(_ path: String, _ body: String) throws -> StubResponse {
        if body.contains("current-user-principal") {
            return try .fixture("dav-current-user-principal.xml", status: 207)
        }
        if body.contains("addressbook-home-set") { return try .fixture("dav-principal-home-sets.xml", status: 207) }
        if body.contains("resourcetype") {
            return multistatus(
                books.map { book in
                    let isRecent = book.contains("recent")
                    let privileges = isRecent ? ["unbind", "read"] : ["write", "read"]
                    return (
                        book,
                        """
                        <d:resourcetype><d:collection/><c:addressbook/></d:resourcetype>\
                        <d:displayname>\(book.split(separator: "/").last ?? "")</d:displayname>\
                        <d:sync-token>\(token)</d:sync-token>\(invite(book))<d:current-user-privilege-set>\
                        \(privileges.map { "<d:privilege><d:\($0)/></d:privilege>" }.joined())\
                        </d:current-user-privilege-set>
                        """
                    )
                })
        }
        if body.contains("invite") { return multistatus([(path, invite(path))]) }
        return multistatus(
            cards.filter { $0.key.hasPrefix(path) }.map { href, card in
                (href, "<d:getetag>\(card.etag)</d:getetag><n:favorite>\(card.isFavorite ? "1" : "")</n:favorite>")
            })
    }

    private func invite(_ book: String) -> String {
        let users = (shares[book] ?? [:]).sorted { $0.key < $1.key }.map { principal, canWrite in
            """
            <o:user><d:href>\(principal)</d:href><o:common-name>\(principal.split(separator: "/").last ?? "")\
            </o:common-name><o:access><o:\(canWrite ? "read-write" : "read")/></o:access></o:user>
            """
        }
        return "<o:invite>\(users.joined())</o:invite>"
    }

    private var token: String { "http://sabre.io/ns/sync/\(changes.count)" }

    private func changes(of book: String, _ body: String) -> StubResponse {
        let since = text(in: body, "d:sync-token").flatMap { $0.split(separator: "/").last }.flatMap { Int($0) }
        let hrefs =
            since.map { Set(changes[$0...].filter { $0.book == book }.map(\.href)) }
            ?? Set(cards.keys.filter { $0.hasPrefix(book) })
        let responses = hrefs.sorted().map { href in
            guard let card = cards[href] else {
                return "<d:response><d:href>\(href)</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>"
            }
            return response(href, "<d:getetag>\(card.etag)</d:getetag>")
        }
        return multistatus(responses.joined() + "<d:sync-token>\(token)</d:sync-token>")
    }

    private func multiget(_ body: String) -> StubResponse {
        multistatus(
            cards.filter { body.contains("<d:href>\($0.key)<") }.map { href, card in
                (
                    href,
                    """
                    <d:getetag>\(card.etag)</d:getetag>\
                    <c:address-data>\(card.text.replacingOccurrences(of: "\r", with: "&#13;"))</c:address-data>\
                    <n:favorite>\(card.isFavorite ? "1" : "")</n:favorite>
                    """
                )
            })
    }

    private func multistatus(_ properties: [(String, String)]) -> StubResponse {
        multistatus(properties.map { response($0.0, $0.1) }.joined())
    }

    private func multistatus(_ content: String) -> StubResponse {
        let xml = """
            <?xml version="1.0"?><d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:carddav" \
            xmlns:o="http://owncloud.org/ns" xmlns:n="http://nextcloud.com/ns">\(content)</d:multistatus>
            """
        return StubResponse(status: 207, body: Data(xml.utf8))
    }

    private func response(_ href: String, _ properties: String) -> String {
        """
        <d:response><d:href>\(href)</d:href><d:propstat><d:prop>\(properties)</d:prop>\
        <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
        """
    }

    private func conflict(with path: String) throws -> StubResponse {
        var answer = try StubResponse.fixture("dav-contact-uid-conflict-ws65.xml", status: 409)
        answer.body = Data(
            String(decoding: answer.body, as: UTF8.self)
                .replacingOccurrences(
                    of: "/remote.php/dav/addressbooks/users/user/ncmail-ws65-b/ws65-taken.vcf", with: path
                ).utf8)
        return answer
    }

    private func text(in xml: String, _ tag: String) -> String? {
        guard let start = xml.range(of: "<\(tag)>"),
            let end = xml.range(of: "</\(tag)>", range: start.upperBound..<xml.endIndex)
        else { return nil }
        return String(xml[start.upperBound..<end.lowerBound])
    }

    private func folder(_ path: String) -> String { String(path[...(path.lastIndex(of: "/") ?? path.startIndex)]) }
    private func other(_ uid: String?, in folder: String, than path: String) -> String? {
        uid.flatMap { uid in cards.first { $0.key != path && $0.key.hasPrefix(folder) && $0.value.uid == uid }?.key }
    }
}

/// One login with three address books, on a server of its own, and a drainer the test runs. Give two of
/// them one store, and they are two accounts of one user.
struct ContactWriteHarness {
    static let home = "/remote.php/dav/addressbooks/users/user/"
    static let personalPath = home + "personal/"
    static let workPath = home + "work/"
    static let recentPath = home + "recent/"

    let store: MailStore
    let server: FakeCardDAV
    let clock = TestClock()
    let loginId: Int64
    let personal: Int64
    let work: Int64
    let recent: Int64
    let queue: MutationQueue
    let drainer: OperationDrainer
    let sync: ContactsSync
    /// The logins another login's drainer was woken for.
    let woken = Recorder()

    init(host: String = "https://cloud.example.com", store: MailStore? = nil) async throws {
        let store = try store ?? MailStore.inMemory()
        let server = FakeCardDAV(books: [Self.personalPath, Self.workPath, Self.recentPath])
        loginId = try #require(try await store.ensureLogin(ServerIdentity(serverURL: host, loginName: "user")).id)
        let client = DAVClient(
            server: try #require(URL(string: host)),
            credentials: BasicCredentials(loginName: "user", appPassword: "secret"), transport: server)
        let (clock, woken, loginId) = (clock, woken, loginId)
        let configuration = MutationQueueConfiguration(
            now: { clock.now }, dav: ContactWriteHandler(store: store, client: client),
            wakeLogin: { woken.record($0) })
        let queue = MutationQueue(store: store, configuration: configuration)
        self.store = store
        self.server = server
        self.queue = queue
        drainer = OperationDrainer(store: store, loginId: loginId, configuration: configuration)
        sync = ContactsSync(
            store: store, client: client, loginId: loginId,
            pendingWrites: { try await queue.pendingDAVWrites(loginId: loginId) },
            snapshot: {
                ServerSnapshot(
                    serverVersion: "36.0.0", apps: ["contacts"], capabilitiesJSON: "{}", refusedFeatures: [],
                    checkedAt: Date(timeIntervalSince1970: 0))
            })
        _ = try await sync.runPass()
        let books = try await store.addressBooks(loginId: loginId)
        func book(_ path: String) throws -> Int64 { try #require(books.first { $0.url.hasSuffix(path) }?.id) }
        (personal, work, recent) = (
            try book(Self.personalPath), try book(Self.workPath), try book(Self.recentPath)
        )
        await server.forget()
    }

    var contacts: ContactWriter { queue.contacts }

    static func card(_ uid: String, name: String = "Ada", note: String = "one") -> String {
        "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:\(uid)\r\nFN:\(name)\r\nNOTE:\(note)\r\nEND:VCARD\r\n"
    }

    /// A favourite on the server and in the mirror, as a sync leaves it. Answers its row.
    @discardableResult
    func seed(_ uid: String = "ada", in path: String = personalPath) async throws -> Int64 {
        await server.write(Self.card(uid), at: path + uid + ".vcf")
        await server.star(path + uid + ".vcf")
        _ = try await sync.runPass()
        await server.forget()
        for book in [personal, work, recent] {
            if let id = try await store.contact(addressBookId: book, href: path + uid + ".vcf")?.id { return id }
        }
        return try #require(nil as Int64?)
    }

    func contact(_ id: Int64) async throws -> ContactRecord { try #require(try await store.contact(id: id)) }

    /// The user's edit of the note.
    func edit(_ id: Int64, note: String) async throws { try await edit(try await contact(id), note: note) }
    /// The same, in an editor that was opened when the contact was `opened`.
    func edit(_ opened: ContactRecord, note: String) async throws {
        var card = try #require(try VCardParser.parse(opened.vcard).first)
        card.setProperty("NOTE", to: note)
        try await queue.perform(
            .contactPut(
                ContactWriteHandler.putPayload(
                    loginId: loginId, addressBookId: opened.addressBookId, existing: opened, card: card)),
            loginId: loginId)
    }

    func delete(_ id: Int64) async throws {
        let contact = try await contact(id)
        try await queue.perform(
            .contactDelete(
                DAVWritePayload(
                    loginId: loginId, addressBookId: contact.addressBookId, contactId: id, href: contact.href,
                    etag: contact.etag,
                    before: DAVWriteSnapshot(
                        body: contact.vcard, etag: contact.etag, isFavorite: contact.isFavorite))),
            loginId: loginId)
    }

    func rows() async throws -> [PendingOperationRecord] { try await store.pendingOperations(loginId: loginId) }
    func problems() async throws -> [ContactProblem] { ContactProblem.all(in: try await rows()) }
    func work() async throws -> [DAVWrite] { try await queue.pendingDAVWrites(loginId: loginId) }
    func discard(_ kind: OperationKind) async throws {
        let item = try #require(try await work().first { $0.kind == kind })
        await drainer.discard(operationId: item.operationId)
    }

    /// Everything is sent, and the mirror is what the server has.
    func expectSettled(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        #expect(try await rows().isEmpty, sourceLocation: sourceLocation)
        var mirrored: [String: String] = [:]
        for book in try await store.addressBooks(loginId: loginId) {
            for contact in try await store.contacts(addressBookId: try #require(book.id)) {
                mirrored[contact.href] = "\(contact.etag ?? "") \(contact.vcard)"
            }
        }
        let held = await server.cards.mapValues { "\($0.etag) \($0.text)" }
        #expect(mirrored == held, sourceLocation: sourceLocation)
    }
}
