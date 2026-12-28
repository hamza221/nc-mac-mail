// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
internal import NCMailCore
public import NCMailNet
public import NCMailStore

/// Why a writing task has no result; `writingTask.error` holds the raw value.
public enum WritingTaskError: String, Error, Sendable {
    /// The server could not be reached.
    case offline
    case rateLimited
    /// Cancelled on the server, not by this composer.
    case cancelled
    /// No provider handles the task type any more.
    case unavailable
    case failed
}

/// Runs the composer's AI writing tasks on the server's TaskProcessing API and writes their
/// state and result to `writingTask`
/// ([ADR-0255](../../../../docs/decisions/0255-the-composer-uses-task-processing-directly.md)).
///
/// The text goes to the server once, when ``submit(_:source:draftId:)`` is called. A task whose
/// answer is lost is looked up by its `customId`, never sent again. Once a result is stored, or
/// the user is done with the task, the server's copy is deleted; a deletion that fails is
/// repeated at the next start or reconnect.
///
/// One per signed-in login.
public actor WritingTaskRunner {
    /// The part of the draft a result may replace; `range` is nil for a prompt.
    public struct Source: Sendable {
        public var text: String
        public var range: NSRange?

        public init(text: String, range: NSRange? = nil) {
            self.text = text
            self.range = range
        }
    }

    /// The app the tasks are filed under, which is the app the user is writing in.
    static let appId = "mail"

    private struct Work {
        let token: UUID
        let task: Task<Void, Never>
    }

    private let store: MailStore
    private let client: MailClient
    private let loginId: Int64
    private let now: @Sendable () -> Int64
    private let pause: @Sendable (Duration) async throws -> Void

    private var conditions = MirrorConditions()
    private var isRunning = false
    private var work: [Int64: Work] = [:]
    /// Tasks being sent. Cancelling one would lose the id of what the server just stored.
    private var scheduling: Set<Int64> = []

    public init(
        store: MailStore,
        client: MailClient,
        loginId: Int64,
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) },
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.store = store
        self.client = client
        self.loginId = loginId
        self.now = now
        self.pause = pause
    }

    deinit {
        for item in work.values { item.task.cancel() }
    }

    // MARK: - Lifecycle

    /// Follows the tasks the last run left pending and deletes what it left on the server.
    public func start() async {
        isRunning = true
        await resume()
    }

    public func stop() {
        isRunning = false
        for item in work.values { item.task.cancel() }
    }

    /// Offline, a pending task keeps its row and is followed again after reconnecting.
    public func apply(conditions newConditions: MirrorConditions) async {
        let reconnected = conditions.isOffline && !newConditions.isOffline
        conditions = newConditions
        if reconnected, isRunning { await resume() }
    }

    private func resume() async {
        guard !conditions.isOffline else { return }
        do {
            try await store.dismissOrphanedWritingTasks(loginId: loginId)
            for row in try await store.writingTasks(loginId: loginId) {
                guard let id = row.id, row.state != .ready || row.remoteState != .none else { continue }
                launch(id)
            }
        } catch {
            MirrorLog.mirror.error("writing tasks not resumed: \(describeSync(error), privacy: .public)")
        }
    }

    /// Waits for everything under way. For tests.
    func settle() async {
        while let item = work.values.first { await item.task.value }
    }

    // MARK: - The composer's side

    /// Stores a task and starts it. The answer arrives in the row
    /// (`MailStore.observeWritingTask(id:)`), and so does a failure.
    public func submit(_ call: WritingCall, source: Source, draftId: Int64) async throws -> Int64 {
        let row = try await store.insert(
            writingTask: WritingTaskRecord(
                loginId: loginId,
                draftId: draftId,
                action: call.action.rawValue,
                typeId: call.typeId,
                inputJSON: String(decoding: try JSONEncoder().encode(call.input), as: UTF8.self),
                sourceText: source.text,
                sourceLocation: source.range?.location,
                sourceLength: source.range?.length,
                customId: UUID().uuidString,
                createdAt: now()
            ))
        return start(row)
    }

    /// Runs the same request again as a new task and dismisses the old one.
    public func retry(_ id: Int64) async throws -> Int64? {
        guard var row = try await store.writingTask(id: id), row.state != .dismissed else { return nil }
        row.customId = UUID().uuidString
        row.state = .pending
        row.remoteState = .none
        row.remoteId = nil
        row.output = nil
        row.error = nil
        row.errorMessage = nil
        row.createdAt = now()
        let copy = try await store.insert(writingTask: row)
        await dismiss(id)
        return start(copy)
    }

    /// The user is done with a task: cancelled it, or used or refused its result. Returns once
    /// the row is emptied; the server's copy is cancelled and deleted behind it.
    public func dismiss(_ id: Int64) async {
        do {
            try await store.dismissWritingTask(id: id)
        } catch {
            MirrorLog.mirror.error("writing task not dismissed: \(describeSync(error), privacy: .public)")
            return
        }
        // One being sent finds its row dismissed when the answer arrives, and cleans up.
        guard !scheduling.contains(id) else { return }
        work[id]?.task.cancel()
        launch(id)
    }

    private func start(_ row: WritingTaskRecord) -> Int64 {
        // An inserted row has an id.
        let id = row.id ?? 0
        launch(id)
        return id
    }

    // MARK: - One task

    private func launch(_ id: Int64) {
        let previous = work[id]?.task
        let token = UUID()
        work[id] = Work(
            token: token,
            task: Task(priority: .userInitiated) {
                await previous?.value
                await self.run(id)
                self.finished(id, token: token)
            })
    }

    private func finished(_ id: Int64, token: UUID) {
        if work[id]?.token == token { work[id] = nil }
    }

    /// Takes a row as far as it goes: sends it, follows it to its end, deletes the server's copy.
    /// Safe to repeat from any state.
    private func run(_ id: Int64) async {
        do {
            guard let row = try await store.writingTask(id: id) else { return }
            if row.state == .pending { try await follow(id, remoteId: try await remoteTask(for: row, id: id)) }
        } catch is CancellationError {
            return
        } catch let error as Refusal {
            await fail(id, error.reason, message: error.message)
        } catch {
            guard !Task.isCancelled else { return }
            MirrorLog.mirror.info("writing task failed: \(describeSync(error), privacy: .public)")
            await fail(id, Self.reason(for: error))
        }
        await cleanUp(id)
    }

    /// A failure with the provider's own words for the user.
    private struct Refusal: Error {
        var reason: WritingTaskError
        var message: String?
    }

    private func remoteTask(for row: WritingTaskRecord, id: Int64) async throws -> Int {
        switch row.remoteState {
        case .scheduled:
            guard let remoteId = row.remoteId else { throw WritingTaskError.failed }
            return remoteId
        case .unconfirmed:
            // The last run ended between sending the text and storing the answer.
            guard let remoteId = try await adopt(row, id: id) else { throw WritingTaskError.failed }
            return remoteId
        case .none:
            return try await schedule(row, id: id)
        }
    }

    private func schedule(_ row: WritingTaskRecord, id: Int64) async throws -> Int {
        guard !conditions.isOffline else { throw WritingTaskError.offline }
        scheduling.insert(id)
        defer { scheduling.remove(id) }
        let input = try JSONDecoder().decode([String: String].self, from: Data(row.inputJSON.utf8))
        try await store.setWritingTaskRemote(id: id, .unconfirmed)
        do {
            let task = try await client.post(
                .scheduleTask,
                body: ScheduleTaskRequest(
                    type: row.typeId, input: input, appId: Self.appId, customId: row.customId)
            ).data.task
            try await store.setWritingTaskRemote(id: id, .scheduled, remoteId: task.id)
            return task.id
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if Self.isRejection(error) {
                try await store.setWritingTaskRemote(id: id, .none)
                throw error
            }
            // The answer was lost, not necessarily the request.
            guard let remoteId = try? await adopt(row, id: id) else { throw error }
            return remoteId
        }
    }

    /// Finds the server's task for a row by its `customId` and stores its id, or stores that
    /// there is none.
    private func adopt(_ row: WritingTaskRecord, id: Int64) async throws -> Int? {
        let tasks = try await client.get(.tasks(appId: Self.appId, customId: row.customId)).data.tasks
        guard let task = tasks.first(where: { $0.customId == row.customId }) else {
            try await store.setWritingTaskRemote(id: id, .none)
            return nil
        }
        try await store.setWritingTaskRemote(id: id, .scheduled, remoteId: task.id)
        return task.id
    }

    /// Polls until the task ends, the row is dismissed, or the connection goes.
    private func follow(_ id: Int64, remoteId: Int) async throws {
        var attempt = 0
        while !conditions.isOffline {
            try Task.checkCancellation()
            guard try await store.writingTask(id: id)?.state == .pending else { return }
            do {
                let task = try await client.get(.task(id: remoteId)).data.task
                switch task.status {
                case .successful:
                    let output = (task.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !output.isEmpty else { throw WritingTaskError.failed }
                    try await store.completeWritingTask(id: id, output: output)
                    return
                case .failed: throw Refusal(reason: .failed, message: task.userFacingErrorMessage)
                case .cancelled: throw WritingTaskError.cancelled
                case .scheduled, .running, .unknown: break
                }
            } catch let error where Self.isPassing(error) {
                // The task goes on without us; ask again.
                try Task.checkCancellation()
            } catch MailError.notFound {
                try await store.setWritingTaskRemote(id: id, .none)
                throw WritingTaskError.failed
            }
            try await pause(Self.pollDelay(attempt))
            attempt += 1
        }
    }

    /// Quick while most providers answer, then every 15 s: a task handled by the server's cron
    /// job can wait for minutes.
    static func pollDelay(_ attempt: Int) -> Duration {
        switch attempt {
        case ..<5: .seconds(1)
        case ..<15: .seconds(3)
        default: .seconds(15)
        }
    }

    private func fail(_ id: Int64, _ reason: WritingTaskError, message: String? = nil) async {
        do {
            try await store.failWritingTask(id: id, error: reason.rawValue, message: message)
        } catch {
            MirrorLog.mirror.error("writing task state not stored: \(describeSync(error), privacy: .public)")
        }
    }

    /// Removes the text of a finished task from the server, and the row of a dismissed one.
    private func cleanUp(_ id: Int64) async {
        do {
            guard let row = try await store.writingTask(id: id), row.state != .pending else { return }
            if row.remoteState != .none {
                guard !conditions.isOffline else { return }
                let remoteId = row.remoteState == .scheduled ? row.remoteId : try await adopt(row, id: id)
                if let remoteId {
                    // Deleting a running task does not stop its provider. If the cancel fails,
                    // deleting still matters more.
                    if row.state != .ready { _ = try? await client.post(.cancelTask(id: remoteId)) }
                    _ = try await client.delete(.deleteTask(id: remoteId))
                    try await store.setWritingTaskRemote(id: id, .none)
                }
            }
            if row.state == .dismissed { try await store.deleteWritingTask(id: id) }
        } catch {
            MirrorLog.mirror.info("writing task not cleaned up yet: \(describeSync(error), privacy: .public)")
        }
    }

    // MARK: - Errors

    /// The server answered and did not take the task, so it holds nothing.
    private static func isRejection(_ error: any Error) -> Bool {
        switch error {
        case MailError.unauthorized, MailError.forbidden, MailError.notFound, MailError.rateLimited: true
        case MailError.server(let status, _): (400..<500).contains(status)
        default: false
        }
    }

    /// A poll that failed for a reason that says nothing about the task.
    private static func isPassing(_ error: any Error) -> Bool {
        switch error {
        case MailError.transport, MailError.rateLimited: true
        case MailError.server(let status, _): status >= 500
        default: false
        }
    }

    private static func reason(for error: any Error) -> WritingTaskError {
        switch error {
        case let error as WritingTaskError: error
        case MailError.transport: .offline
        case MailError.rateLimited: .rateLimited
        case MailError.notFound, MailError.server(status: 412, _): .unavailable
        default: .failed
        }
    }
}
