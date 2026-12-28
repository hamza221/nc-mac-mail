// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore
public import NCMailNet
public import NCMailStore
internal import OSLog

/// Everything the event editor has to ask the server: when people are busy, who they are, which rooms
/// there are, and Talk.
///
/// It follows [ADR-0067](../../../../docs/decisions/0067-server-results-are-rows.md): a request returns
/// at once, the answer becomes a `serverResult` row of a ``SchedulingKind``, and whoever asked observes
/// that row. A failure never replaces an answer, and offline nothing is sent. Making a conversation is an
/// online command in the shape of ADR-0068.
///
/// One per login, started by `AccountEngine`.
public actor SchedulingSync {
    let store: MailStore
    let dav: DAVClient
    let client: MailClient
    let loginId: Int64
    private let snapshot: @Sendable () async -> ServerSnapshot?
    private let now: @Sendable () -> Int64
    private let sleep: @Sendable (Duration) async throws -> Void

    private var conditions = MirrorConditions()
    private var own: CalendarPrincipal?
    private var inFlight: [String: Task<Void, Never>] = [:]
    private let commands = RunningCommands()
    /// The next try for people who could not be added to a conversation, and how many failed in a row.
    private var retry: Task<Void, Never>?
    private var failedDeliveries = 0

    /// - Parameters:
    ///   - snapshot: what the server can do, ``ServerFeatureCheck/snapshot()`` in the app.
    ///   - sleep: how it waits before it tries again. Nil: `Task.sleep`, for the reason in
    ///     ``MutationQueueConfiguration``.
    public init(
        store: MailStore, dav: DAVClient, client: MailClient, loginId: Int64,
        snapshot: @escaping @Sendable () async -> ServerSnapshot?,
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) },
        sleep: (@Sendable (Duration) async throws -> Void)? = nil
    ) {
        self.store = store
        self.dav = dav
        self.client = client
        self.loginId = loginId
        self.snapshot = snapshot
        self.now = now
        self.sleep = sleep ?? { try await Task.sleep(for: $0) }
    }

    deinit {
        for task in inFlight.values { task.cancel() }
        retry?.cancel()
    }

    // MARK: - Lifecycle

    /// Throws old answers away and goes on with conversations that wait for their people.
    public func start() async {
        // Every range and every typed term makes a row of its own.
        for kind in [SchedulingKind.busyTimes, .principalSearch, .talkCreated] {
            try? await store.deleteServerResults(kind: kind.rawValue, olderThan: now() - 86_400, loginId: loginId)
        }
        sendWaitingParticipants()
    }

    /// Ends what is running and waits for it, so that nothing is written after a sign-out.
    public func stop() async {
        conditions = MirrorConditions(isOffline: true)
        retry?.cancel()
        let tasks = Array(inFlight.values)
        for task in tasks { task.cancel() }
        await commands.stop()
        for task in tasks { await task.value }
    }

    public func apply(conditions newConditions: MirrorConditions) {
        let wasOffline = conditions.isOffline
        conditions = newConditions
        if wasOffline, !newConditions.isOffline { sendWaitingParticipants() }
    }

    /// Waits for every request in flight. For tests; a view never needs it.
    public func settle() async {
        while let task = inFlight.values.first { await task.value }
    }

    // MARK: - Asking

    /// When each of `addresses` is busy in `interval`: one row for each, from one request.
    public func requestBusyTimes(of addresses: [String], in interval: DateInterval, force: Bool = false) {
        let asked = Array(Set(addresses.map { $0.lowercased() })).sorted()
        let ids = asked.map { SchedulingKey.busy($0, in: interval) }
        guard !asked.isEmpty else { return }
        start("\(SchedulingKind.busyTimes.rawValue)|\(ids.joined(separator: "\n"))") { [self] in
            var stale: [String] = []
            for address in asked {
                if !force, await isFresh(.busyTimes, SchedulingKey.busy(address, in: interval)) { continue }
                stale.append(address)
            }
            guard !stale.isEmpty else { return }
            await askBusyTimes(of: stale, in: interval)
        }
    }

    private func askBusyTimes(of addresses: [String], in interval: DateInterval) async {
        var known: [String: BusyTimes] = [:]
        var failure: String?
        do {
            let me = try await ownPrincipal()
            guard let outbox = me.scheduleOutbox, let organizer = me.email ?? me.addresses.first else {
                // Without an address of one's own there is nobody to ask for.
                throw DAVError.invalidResponse("an address to ask with")
            }
            let answers = try await dav.freeBusy(
                outbox: outbox, organizer: organizer, attendees: addresses, from: interval.start, to: interval.end)
            for answer in answers { known[answer.address.lowercased()] = BusyTimes(answer) }
        } catch {
            guard !Task.isCancelled else { return }
            failure = FilesListingSync.describe(error)
            SchedulingLog.scheduling.info("free/busy failed: \(failure ?? "", privacy: .public)")
        }
        for address in addresses {
            let payload: ServerResultPayload =
                if let failure { .failed(failure) } else if let times = known[address] { Self.ready(times) } else {
                    .empty
                }
            await write(payload, .busyTimes, SchedulingKey.busy(address, in: interval))
        }
    }

    /// Users of the server whose name or address contains `term`.
    public func requestPrincipals(matching term: String) {
        let key = SchedulingKey.search(term)
        guard !key.isEmpty else { return }
        request(.principalSearch, key) { [self] in
            let found = try await dav.searchPrincipals(matching: key).filter(\.isUser).map(FoundPrincipal.init)
            return found.isEmpty ? .empty : Self.ready(found)
        }
    }

    /// Who a principal path is: the owner of a shared calendar, somebody who delegated one.
    public func requestPrincipal(path: String) {
        request(.principal, path) { [self] in
            // `principals/users/alice`, with or without the DAV root before it.
            guard let range = path.range(of: "principals/") else { throw DAVError.notFound }
            let relative = path[range.lowerBound...].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            var url = dav.davRoot
            for part in relative.split(separator: "/") {
                url.append(path: String(part).removingPercentEncoding ?? String(part), directoryHint: .isDirectory)
            }
            return Self.ready(FoundPrincipal(try await dav.principal(url)))
        }
    }

    /// Whether these addresses are people of this server, and then where they are and whether they are
    /// away.
    public func requestDetails(of addresses: [String]) {
        for address in Set(addresses.map({ $0.lowercased() })) {
            request(.personDetails, address) { [self] in
                guard let user = try await user(with: address) else { return .empty }
                let server = await snapshot()
                async let details = try? client.get(.serverUser(id: user.userId)).data
                var absence: PersonAbsence?
                if ServerFeature.absence.isAvailable(on: server) {
                    // 404 is somebody who is not away.
                    do { absence = try await client.get(.absence(userId: user.userId)).data } catch MailError.notFound {
                    }
                }
                return Self.ready(
                    PersonDetails(
                        userId: user.userId, name: user.name, timeZone: await details?.timezone, absence: absence))
            }
        }
    }

    /// Every room and resource. `empty` on a server without a booking backend.
    public func requestRooms() {
        request(.rooms, SchedulingKey.all) { [self] in
            async let rooms = dav.allPrincipals(.rooms)
            async let resources = dav.allPrincipals(.resources)
            let all = try await (rooms + resources).compactMap(BookableRoom.init)
            return all.isEmpty ? .empty : Self.ready(all)
        }
    }

    /// The hours the user works.
    public func requestWorkingHours() {
        request(.workingHours, SchedulingKey.all) { [self] in
            guard let inbox = try await ownPrincipal().scheduleInbox,
                let hours = try await dav.workingHours(inbox: inbox)
            else { return .empty }
            return Self.ready(hours)
        }
    }

    /// The members of a team, with their addresses, which the mirror's teams do not have. Returns when the
    /// row is there: somebody chose the team and waits to see who is on it.
    public func askGuests(ofTeam teamId: String) async {
        request(.teamGuests, teamId) { [self] in
            let members = try await client.get(.teamAttendees(teamId: teamId)).compactMap { member in
                member.email.flatMap {
                    $0.isEmpty ? nil : TeamGuest(name: member.commonName, email: $0, team: member.member)
                }
            }
            return members.isEmpty ? .empty : Self.ready(members)
        }
        await inFlight["\(SchedulingKind.teamGuests.rawValue)|\(teamId)"]?.value
    }

    /// The conversations an event can be linked to, the latest first.
    public func requestConversations() {
        request(.talkConversations, SchedulingKey.all) { [self] in
            let rooms = try await client.get(.talkRooms).data.filter(TalkConversation.canBeLinked)
                .sorted { ($0.lastActivity ?? 0) > ($1.lastActivity ?? 0) }
            return rooms.isEmpty ? .empty : Self.ready(rooms.map(TalkConversation.init))
        }
    }

    // MARK: - Talk

    /// Makes a conversation for an event, now. It is in the ``SchedulingKind/talkCreated`` row of `key`
    /// afterwards.
    ///
    /// - Parameter delegator: the user the event is made for, who then moderates it too, as on the web.
    public func createConversation(
        named name: String, isPublic: Bool, about description: String, delegator: String? = nil, key: String
    ) async -> CommandOutcome {
        guard !conditions.isOffline else { return .failure(.transport(URLError(.notConnectedToInternet))) }
        return await commands.run { [self] in
            await makeConversation(
                named: name, isPublic: isPublic, about: description, delegator: delegator, key: key)
        }
    }

    private func makeConversation(
        named name: String, isPublic: Bool, about description: String, delegator: String?, key: String
    ) async -> CommandOutcome {
        do {
            let request = CreateTalkRoomRequest(
                roomName: name, isPublic: isPublic, description: description, objectId: UUID().uuidString.lowercased())
            let room = try await client.post(.createTalkRoom, body: request).data
            try Task.checkCancellation()
            if let delegator { await promote(delegator, in: room.token) }
            try Task.checkCancellation()
            await write(Self.ready(TalkConversation(room)), .talkCreated, key)
            return .success
        } catch {
            SchedulingLog.scheduling.error(
                "making a conversation failed: \(FilesListingSync.describe(error), privacy: .public)")
            return .failure(FilesListingSync.mailError(error))
        }
    }

    /// The conversation is there whether or not this works, so nobody is told.
    private func promote(_ userId: String, in token: String) async {
        do {
            _ = try await client.post(
                .addTalkParticipant(token: token), body: AddTalkParticipantRequest(userId, source: .users))
            try Task.checkCancellation()
            let participants = try await client.get(.talkParticipants(token: token)).data
            guard let id = participants.first(where: { $0.actorType == "users" && $0.actorId == userId })?.attendeeId
            else { return }
            try Task.checkCancellation()
            _ = try await client.post(
                .promoteTalkParticipant(token: token), body: PromoteTalkParticipantRequest(attendeeId: id))
        } catch {
            SchedulingLog.scheduling.error(
                "the delegator does not moderate: \(FilesListingSync.describe(error), privacy: .public)")
        }
    }

    /// Adds an event's attendees to its conversation. What cannot be sent now is kept and sent when there
    /// is a connection, also after the app was quit: the event is queued then as well.
    public func addParticipants(_ addresses: [String], to token: String) async {
        guard !addresses.isEmpty else { return }
        let new = Set(addresses.map { $0.lowercased() })
        await changeWaiting { $0[token] = new.union($0[token] ?? []).sorted() }
        await sendAfterRunning()
    }

    private func waitingParticipants() async -> [String: [String]] {
        let row = try? await store.serverResult(
            kind: SchedulingKind.talkWaiting.rawValue, key: SchedulingKey.all, loginId: loginId)
        return row.flatMap { SchedulingAnswer<[String: [String]]>($0).value } ?? [:]
    }

    /// Reads and writes the row in one transaction. Two events can be saved at the same time, and one while
    /// the people of another are being added.
    private func changeWaiting(_ change: @escaping @Sendable (inout [String: [String]]) -> Void) async {
        do {
            try await store.updateServerResult(
                kind: SchedulingKind.talkWaiting.rawValue, key: SchedulingKey.all, loginId: loginId, fetchedAt: now()
            ) { payload in
                var waiting: [String: [String]] = [:]
                if let payload, case .ready(let data) = try ServerResultPayload(payloadJSON: payload) {
                    waiting = try data.decode([String: [String]].self)
                }
                change(&waiting)
                return try (waiting.isEmpty ? .empty : Self.ready(waiting)).jsonText()
            }
        } catch {
            SchedulingLog.scheduling.error("waiting people not written: \(describeSync(error), privacy: .public)")
        }
    }

    private func noLongerWaiting(_ addresses: [String], for token: String) async {
        await changeWaiting { waiting in
            let rest = (waiting[token] ?? []).filter { !addresses.contains($0) }
            waiting[token] = rest.isEmpty ? nil : rest
        }
    }

    /// One that is running may have looked at the row for the last time already.
    private func sendAfterRunning() async {
        await inFlight[SchedulingKind.talkWaiting.rawValue]?.value
        sendWaitingParticipants()
    }

    private func sendWaitingParticipants() {
        retry?.cancel()
        start(SchedulingKind.talkWaiting.rawValue) { [self] in await tryAgain(after: await deliverWaiting()) }
    }

    /// Everybody once. Whoever was added, or refused for good, is out of the row at once, so that no try
    /// repeats what an earlier one did.
    ///
    /// - Returns: why somebody still waits. Nil when nobody does.
    private func deliverWaiting() async -> MailError? {
        var failure: MailError?
        do {
            for (token, addresses) in await waitingParticipants().sorted(by: { $0.key < $1.key }) {
                let me = try await ownPrincipal().url.lastPathComponent
                do {
                    guard let room = try await room(token) else {
                        await noLongerWaiting(addresses, for: token)
                        continue
                    }
                    for address in addresses {
                        try Task.checkCancellation()
                        do {
                            try await add(address, to: room, me: me)
                            await noLongerWaiting([address], for: token)
                        } catch MailError.server(let status, let message) {
                            // About this one, perhaps. The others need not wait for it.
                            failure = .server(status: status, message: message)
                        }
                    }
                } catch MailError.server(let status, let message) {
                    failure = .server(status: status, message: message)
                }
            }
        } catch {
            failure = Self.mailError(error)
        }
        return failure
    }

    /// Nil for one that is gone, or that the user may not add anybody to.
    private func room(_ token: String) async throws -> TalkRoom? {
        do {
            let room = try await client.get(.talkRoom(token: token)).data
            return room.canAddParticipants ? room : nil
        } catch {
            try Self.rethrowTemporary(error)
            return nil
        }
    }

    /// The web client's `updateRoomParticipantsFromEvent`. Throws only for what is worth another try.
    private func add(_ address: String, to room: TalkRoom, me: String) async throws {
        do {
            let request: AddTalkParticipantRequest
            if let user = try await user(with: address) {
                guard user.userId != me else { return }
                request = AddTalkParticipantRequest(user.userId, source: .users)
            } else if room.type == TalkConversation.publicType {
                request = AddTalkParticipantRequest(address, source: .emails)
            } else {
                // A private conversation is for people with an account.
                return
            }
            _ = try await client.post(.addTalkParticipant(token: room.token), body: request)
        } catch {
            try Self.rethrowTemporary(error)
            SchedulingLog.scheduling.info(
                "a participant was refused: \(FilesListingSync.describe(error), privacy: .public)")
        }
    }

    /// Waits as the queue does, or as long as the server says.
    private func tryAgain(after failure: MailError?) {
        guard let failure, !Task.isCancelled, !conditions.isOffline else {
            failedDeliveries = 0
            return
        }
        let delay: Duration
        if case .rateLimited(let wait?) = failure {
            delay = wait
        } else {
            failedDeliveries += 1
            delay = .seconds(MutationQueueConfiguration().backoff(after: failedDeliveries))
        }
        SchedulingLog.scheduling.info("participants wait: \(failure.description, privacy: .public)")
        retry = Task { [weak self, sleep] in
            guard (try? await sleep(delay)) != nil else { return }
            await self?.sendAfterRunning()
        }
    }

    /// 401 is an expired session: whoever signs in again still wants these people in there.
    private static func rethrowTemporary(_ error: any Error) throws {
        let error = mailError(error)
        switch error {
        case .transport, .rateLimited, .unauthorized: throw error
        case .server(let status, _) where status >= 500: throw error
        default: break
        }
    }

    private static func mailError(_ error: any Error) -> MailError {
        switch error {
        case let error as MailError: error
        case DAVError.server(429, _, _): .rateLimited(retryAfter: nil)
        case let error as DAVError:
            OperationDrainer.mailError(for: error) as? MailError ?? .server(status: 412, message: nil)
        default: .transport(error)
        }
    }

    // MARK: - Pieces

    /// The one user with this address. Two users with the same one are nobody, as for the server.
    private func user(with address: String) async throws -> FoundPrincipal? {
        let users = try await dav.searchPrincipals(matching: address).filter { principal in
            principal.isUser
                && (principal.addresses + [principal.email].compactMap(\.self))
                    .contains { $0.caseInsensitiveCompare(address) == .orderedSame }
        }
        return users.count == 1 ? users.first.map(FoundPrincipal.init) : nil
    }

    private func ownPrincipal() async throws -> CalendarPrincipal {
        if let own { return own }
        let principal = try await dav.principal(dav.currentUserPrincipal())
        own = principal
        return principal
    }

    private func request(
        _ kind: SchedulingKind, _ key: String, _ work: @escaping @Sendable () async throws -> ServerResultPayload
    ) {
        start("\(kind.rawValue)|\(key)") { [self] in
            guard await !isFresh(kind, key) else { return }
            let payload: ServerResultPayload
            do {
                payload = try await work()
            } catch {
                guard !Task.isCancelled else { return }
                let name = FilesListingSync.describe(error)
                SchedulingLog.scheduling.info("\(kind.rawValue, privacy: .public) failed: \(name, privacy: .public)")
                payload = .failed(name)
            }
            await write(payload, kind, key)
        }
    }

    /// The same question while it is being answered is one request.
    private func start(_ id: String, _ work: @escaping @Sendable () async -> Void) {
        guard !conditions.isOffline, inFlight[id] == nil else { return }
        inFlight[id] = Task(priority: .userInitiated) {
            await work()
            self.finished(id)
        }
    }

    private func finished(_ id: String) { inFlight.removeValue(forKey: id) }

    private func isFresh(_ kind: SchedulingKind, _ key: String) async -> Bool {
        guard let row = try? await store.serverResult(kind: kind.rawValue, key: key, loginId: loginId),
            let payload = try? ServerResultPayload(payloadJSON: row.payloadJSON)
        else { return false }
        return now() - row.fetchedAt < kind.freshness(of: payload)
    }

    private func write(_ payload: ServerResultPayload, _ kind: SchedulingKind, _ key: String) async {
        guard !Task.isCancelled else { return }
        do {
            if case .failed = payload,
                let row = try await store.serverResult(kind: kind.rawValue, key: key, loginId: loginId),
                let previous = try? ServerResultPayload(payloadJSON: row.payloadJSON), previous.isReady
            {
                // An old answer beats an error.
                return
            }
            try await store.upsert(
                serverResult: ServerResultRecord(
                    loginId: loginId, kind: kind.rawValue, key: key, payloadJSON: payload.jsonText(),
                    fetchedAt: now()))
        } catch {
            SchedulingLog.scheduling.error(
                "\(kind.rawValue, privacy: .public) not written: \(describeSync(error), privacy: .public)")
        }
    }

    /// The types here hold strings, numbers and dates: nothing that can fail to encode.
    private static func ready(_ value: some Encodable) -> ServerResultPayload {
        guard let json = try? JSONDecoder().decode(AnyJSON.self, from: JSONEncoder().encode(value)) else {
            return .failed("encoding")
        }
        return .ready(json)
    }
}

extension CalendarPrincipal {
    /// Groups and teams are principals as well.
    fileprivate var isUser: Bool {
        kind == .individual && url.deletingLastPathComponent().lastPathComponent == "users"
    }
}

/// Kinds and error names only: never an address, a name or a term.
enum SchedulingLog {
    static let scheduling = Logger(subsystem: "com.nextcloud.mail.macos", category: "scheduling")
}
