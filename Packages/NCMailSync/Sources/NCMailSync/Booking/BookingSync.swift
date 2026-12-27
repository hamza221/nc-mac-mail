// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore
public import NCMailNet
public import NCMailStore
internal import OSLog

/// A login's appointment configurations and meeting proposals: reads both lists into rows, and
/// sends what the user changes in them
/// ([ADR-0235](../../../../docs/decisions/0235-booking-lists-are-read-when-the-calendar-opens.md)).
///
/// The server allows ten calls a minute on each proposal route and says nothing about how many are
/// left. So nothing is read on a timer, a list is not read again within ``minimumInterval``, and a
/// change is written into the row from the server's own answer instead of reading the list again.
public actor BookingSync {
    /// Six reads a minute at most, which leaves room for another device.
    static let minimumInterval: TimeInterval = 10

    private let store: MailStore
    private let client: MailClient
    private let server: URL
    private let loginId: Int64
    private let snapshot: @Sendable () async -> ServerSnapshot?
    private let refused: @Sendable (any Error, ServerFeature) async -> Void
    private let calendarsChanged: @Sendable () async -> Void
    private let now: @Sendable () -> Date

    private var conditions = MirrorConditions()
    private var isStopped = false
    private var reading: [BookingList: Task<Bool, Never>] = [:]
    private var commands: [UUID: Task<CommandOutcome, Never>] = [:]
    /// When a list may be read again: after the last answer, or after the server's limit.
    private var notBefore: [BookingList: Date] = [:]
    /// Asked for while offline.
    private var due: Set<BookingList> = []
    /// Counts the changes made to each row, so that a list requested before one does not undo it.
    private var changes: [BookingList: Int] = [:]
    /// Conversations made for a proposal whose meeting then failed, by proposal. Trying again takes
    /// the same one.
    private var rooms: [Int: String] = [:]

    /// - Parameters:
    ///   - snapshot: what the server has, ``ServerFeatureCheck/snapshot()`` in the app. A list the
    ///     server does not have is not asked for.
    ///   - refused: ``ServerFeatureCheck/note(_:from:)``, which hides a feature whose route is gone.
    ///   - calendarsChanged: a proposal's dates are events too, and the meeting is one.
    public init(
        store: MailStore, client: MailClient, server: URL, loginId: Int64,
        snapshot: @escaping @Sendable () async -> ServerSnapshot?,
        refused: @escaping @Sendable (any Error, ServerFeature) async -> Void = { _, _ in },
        calendarsChanged: @escaping @Sendable () async -> Void = {},
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.client = client
        self.server = server
        self.loginId = loginId
        self.snapshot = snapshot
        self.refused = refused
        self.calendarsChanged = calendarsChanged
        self.now = now
    }

    // MARK: - Running

    /// Offline, a request waits for the connection.
    public func apply(conditions new: MirrorConditions) {
        conditions = new
        guard !new.isOffline else { return }
        for list in due { Task { await self.refresh(list) } }
        due = []
    }

    /// Ends the reads and the commands under way and waits for them, so that nothing is sent or written
    /// after a sign-out deleted the rows.
    public func stop() async {
        isStopped = true
        for task in reading.values { task.cancel() }
        for task in commands.values { task.cancel() }
        for task in reading.values { _ = await task.value }
        for task in commands.values { _ = await task.value }
    }

    // MARK: - Reading

    /// Something that shows this list opened.
    ///
    /// - Returns: whether the row is as new as the server's answer to this. False when nothing was
    ///   asked: offline, too soon, or without the feature. The row then says what it said.
    @discardableResult
    public func refresh(_ list: BookingList) async -> Bool {
        guard !isStopped else { return false }
        if let task = reading[list] { return await task.value }
        guard !conditions.isOffline else {
            due.insert(list)
            return false
        }
        if let date = notBefore[list], now() < date { return false }
        return await read(list)
    }

    private func read(_ list: BookingList) async -> Bool {
        // One that is under way may have been answered before what this is about.
        if let earlier = reading[list] { _ = await earlier.value }
        guard !isStopped else { return false }
        let task = Task { await self.fetch(list) }
        reading[list] = task
        let succeeded = await task.value
        reading[list] = nil
        return succeeded
    }

    private func fetch(_ list: BookingList) async -> Bool {
        guard list.feature.isAvailable(on: await snapshot()), !Task.isCancelled else { return false }
        notBefore[list] = now().addingTimeInterval(Self.minimumInterval)
        do {
            // Once more if the user changed something meanwhile: the answer may be from before it.
            for _ in 0..<2 {
                let version = changes[list, default: 0]
                let data = try await answer(list)
                try Task.checkCancellation()
                guard version == changes[list, default: 0] else { continue }
                try await write(.ready(data), list)
                return true
            }
            return false
        } catch is CancellationError {
            return false
        } catch {
            if case MailError.rateLimited(let retryAfter?) = error {
                notBefore[list] = now().addingTimeInterval(retryAfter.timeInterval)
            }
            BookingLog.booking.error(
                "\(list.kind, privacy: .public) not read: \(describeSync(error), privacy: .public)")
            await refused(error, list.feature)
            await writeFailure(list, error)
            return false
        }
    }

    private func answer(_ list: BookingList) async throws -> AnyJSON {
        switch list {
        case .appointments: try Self.json(try await client.get(.appointmentConfigs).data)
        case .proposals: try Self.json(try await client.post(.proposals))
        }
    }

    // MARK: - Changing

    /// Sends a change and writes what the server then has. The caller awaits only whether it
    /// worked; what it did is in the row by then.
    public func run(_ command: BookingCommand) async -> CommandOutcome {
        guard !isStopped, !conditions.isOffline else {
            return .failure(.transport(URLError(.notConnectedToInternet)))
        }
        let id = UUID()
        // A task of its own, for `stop()` to end.
        let task = Task { await outcome(of: command) }
        commands[id] = task
        defer { commands[id] = nil }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func outcome(of command: BookingCommand) async -> CommandOutcome {
        do {
            try await perform(command)
            BookingLog.booking.info("\(command.name, privacy: .public) succeeded")
            if command.list == .proposals, !isStopped { await calendarsChanged() }
            return .success
        } catch {
            BookingLog.booking.error(
                "\(command.name, privacy: .public) failed: \(describeSync(error), privacy: .public)")
            let failure = (error as? MailError) ?? .transport(error)
            // Somebody deleted it elsewhere. The list is wrong, whatever the interval says.
            if case .notFound = failure { _ = await read(command.list) }
            return .failure(failure)
        }
    }

    private func perform(_ command: BookingCommand) async throws {
        switch command {
        case .createAppointment(let settings):
            let created = try await client.post(.createAppointmentConfig, body: settings).data
            await change(AppointmentConfig.self, .appointments) { $0.append(created) }
        case .updateAppointment(let id, let settings):
            let updated = try await client.put(.updateAppointmentConfig(id: id), body: settings).data
            await change(AppointmentConfig.self, .appointments) { $0.replace(updated, where: { $0.id == id }) }
        case .deleteAppointment(let id):
            _ = try await client.delete(.deleteAppointmentConfig(id: id))
            await change(AppointmentConfig.self, .appointments) { $0.removeAll { $0.id == id } }
        case .createProposal(let proposal):
            let created = try await client.post(.createProposal, body: ProposalRequest(proposal))
            await change(MeetingProposal.self, .proposals) { $0.append(created) }
        case .modifyProposal(let proposal):
            let modified = try await client.post(.modifyProposal, body: ProposalRequest(proposal))
            await change(MeetingProposal.self, .proposals) { $0.replace(modified, where: { $0.id == modified.id }) }
        case .deleteProposal(let id):
            _ = try await client.post(.deleteProposal, body: DeleteProposalRequest(id: id))
            await forget(proposal: id)
        case .convertProposal(let id, let date, let timezone):
            let room = try await room(for: id)
            try Task.checkCancellation()
            _ = try await client.post(
                .convertProposal,
                body: ConvertProposalRequest(
                    // As the web client: a vote for the date is an answer to the invitation.
                    proposalId: id, dateId: date, timezone: timezone, attendancePreset: true, talkRoomUri: room))
            await forget(proposal: id)
        }
    }

    private func forget(proposal id: Int) async {
        rooms[id] = nil
        await change(MeetingProposal.self, .proposals) { $0.removeAll { $0.id == id } }
    }

    // MARK: - The conversation of a meeting

    /// The address of a new conversation, when the proposal asks for one and the server can make it.
    private func room(for id: Int) async throws -> String? {
        if let known = rooms[id] { return known }
        let row = try await store.serverResult(
            kind: BookingList.proposals.kind, key: BookingList.key, loginId: loginId)
        guard let proposal = BookingAnswer<MeetingProposal>(row).items?.first(where: { $0.id == id }),
            proposal.location == MeetingProposal.talkLocation,
            ServerFeature.talkRoomCreation.isAvailable(on: await snapshot())
        else { return nil }
        let room = try await client.post(
            .createTalkRoom,
            body: CreateTalkRoomRequest(
                roomName: proposal.title, isPublic: true, description: proposal.description ?? "",
                objectId: proposal.uuid ?? UUID().uuidString)
        ).data
        let address = server.appending(path: "index.php/call/\(room.token)").absoluteString
        rooms[id] = address
        for participant in proposal.participants {
            try Task.checkCancellation()
            await add(participant, to: room.token)
        }
        return address
    }

    /// A conversation without one of them is still better than no meeting: the address is public.
    private func add(_ participant: MeetingProposal.Participant, to token: String) async {
        var request = AddTalkParticipantRequest(participant.address, source: .emails)
        do {
            if participant.realm == .internal, let user = try await user(participant.address) {
                request = AddTalkParticipantRequest(user, source: .users)
            }
            try Task.checkCancellation()
            _ = try await client.post(.addTalkParticipant(token: token), body: request)
        } catch {
            BookingLog.booking.error("participant not added: \(describeSync(error), privacy: .public)")
        }
    }

    /// The one user with this address.
    private func user(_ address: String) async throws -> String? {
        let found = try await client.get(.sharees(search: address)).data
        guard case .array(let users)? = found.objectValue?["exact"]?.objectValue?["users"], users.count == 1 else {
            return nil
        }
        return users[0].objectValue?["value"]?.objectValue?.string("shareWith")
    }

    // MARK: - Rows

    /// Changes the row as the server's answer says. Without a list to change, the list is read.
    private func change<Item: Codable & Sendable>(
        _ type: Item.Type, _ list: BookingList, _ edit: @escaping @Sendable (inout [Item]) -> Void
    ) async {
        changes[list, default: 0] += 1
        do {
            // In one transaction: another command may be changing the same list.
            let isChanged = try await store.updateServerResult(
                kind: list.kind, key: BookingList.key, loginId: loginId, fetchedAt: seconds
            ) { payload in
                guard let payload, case .ready(let data) = try ServerResultPayload(payloadJSON: payload) else {
                    return nil
                }
                var items = try data.decode([Item].self)
                edit(&items)
                return try ServerResultPayload.ready(try Self.json(items)).jsonText()
            }
            if isChanged { return }
        } catch {
            // The server has the change. Only the copy here is behind, and the list mends that.
            BookingLog.booking.error(
                "\(list.kind, privacy: .public) not changed: \(describeSync(error), privacy: .public)")
        }
        _ = await read(list)
    }

    private func write(_ payload: ServerResultPayload, _ list: BookingList) async throws {
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: loginId, kind: list.kind, key: BookingList.key, payloadJSON: try payload.jsonText(),
                fetchedAt: seconds))
    }

    private var seconds: Int64 { Int64(now().timeIntervalSince1970) }

    /// A list that is there beats an error (ADR-0067).
    private func writeFailure(_ list: BookingList, _ error: any Error) async {
        do {
            let row = try await store.serverResult(kind: list.kind, key: BookingList.key, loginId: loginId)
            if let row, try ServerResultPayload(payloadJSON: row.payloadJSON).isReady { return }
            try await write(.failed(describeSync(error)), list)
        } catch {
            BookingLog.booking.error("no failure row: \(describeSync(error), privacy: .public)")
        }
    }

    private static func json(_ value: some Encodable) throws -> AnyJSON {
        try JSONDecoder().decode(AnyJSON.self, from: JSONEncoder().encode(value))
    }
}

extension Array {
    /// In its place, or at the end when it was not there.
    fileprivate mutating func replace(_ element: Element, where isIt: (Element) -> Bool) {
        if let index = firstIndex(where: isIt) { self[index] = element } else { append(element) }
    }
}

extension Duration {
    fileprivate var timeInterval: TimeInterval { self / .seconds(1) }
}

/// Command names and outcomes only. Never a title, a person or a token.
enum BookingLog {
    static let booking = Logger(subsystem: "com.nextcloud.mail.macos", category: "booking")
}
