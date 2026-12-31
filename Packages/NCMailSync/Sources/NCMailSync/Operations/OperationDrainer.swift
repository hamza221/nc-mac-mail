// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
public import NCMailNet
public import NCMailStore

/// Replays the queue to the server, one operation at a time, for ever.
///
/// One in flight per queue and in `id` order, because mail actions are causally ordered —
/// star, then move, then delete — and parallelising them buys milliseconds while risking a
/// wrong final state.
///
/// Nothing here sleeps. A backoff is `nextAttemptAt` on the row, not a suspended task, so
/// quitting the app loses no work and relaunching three days later resumes exactly where it
/// left off. ``drain()`` returns as soon as there is nothing ready, and something — an
/// action, a reconnect, the sync loop — wakes it again.
///
/// Like every other type in this package it returns `Void` and tells nobody anything. What
/// changed, changed in the database.
///
/// A mail account has one, and so does a login, for its contact and calendar writes (ADR-0149).
/// Each reads only the rows its owner has, so no row has two senders. A mail account's is driven
/// by its sync. A login has nothing that drains before each pass, so its drainer is an engine of
/// its own: ``start()``, ``stop()``, ``apply(conditions:)``.
public actor OperationDrainer: OperationDraining {
    // Internal rather than private: `OperationDrainer+V2.swift` sends the v2 kinds.
    let store: MailStore
    let configuration: MutationQueueConfiguration
    private let owner: Owner

    private enum Owner {
        case account(Int64, MailClient)
        case login(Int64)
    }

    /// One pass at a time. A second `wake` during a pass sets ``wantsAnotherPass`` rather
    /// than starting a second drain, which is how "one in flight per account" survives an
    /// action arriving mid-drain.
    private var isDraining = false
    private var wantsAnotherPass = false
    private var subscribers: [UUID: AsyncStream<PendingSummary>.Continuation] = [:]
    private var lastSummary = PendingSummary()
    /// Rows with a request out. They cannot be discarded: the server may be acting on them.
    private var sending: Set<Int64> = []
    /// Rows being discarded. They cannot be sent: that takes several steps, and a pass may run between
    /// them.
    private var discarding: Set<Int64> = []
    private var isRunning = false
    private var isOffline = false
    private var isStopped = false
    /// Nothing is sent, and nothing counts as a failed attempt.
    private var isPaused: Bool { isOffline || isStopped }
    /// The one task that drains, from the moment somebody asks for it until it is done. Whoever
    /// asks in between joins it, so there is never a second for ``stop()`` to miss.
    private var draining: Task<Void, Never>?
    private var nextWake: Task<Void, Never>?
    /// So a 403 is reported once per account rather than once per operation.
    private var hasReportedForbidden = false
    /// Set when the server refused something, so the account is re-read once after the pass
    /// rather than once per refusal.
    private var needsAccountRefresh = false

    public init(
        store: MailStore,
        client: MailClient,
        accountId: Int64,
        configuration: MutationQueueConfiguration = MutationQueueConfiguration()
    ) {
        self.store = store
        owner = .account(accountId, client)
        self.configuration = configuration
    }

    /// The drainer of a login's contact and calendar writes. They are sent by the handlers in
    /// `configuration`, which hold the login's DAV client.
    public init(store: MailStore, loginId: Int64, configuration: MutationQueueConfiguration) {
        self.store = store
        owner = .login(loginId)
        self.configuration = configuration
    }

    var loginId: Int64? {
        if case .login(let id) = owner { id } else { nil }
    }

    /// Throws on a login's drainer, whose rows never name a mail account.
    var accountId: Int64 {
        get throws { try mailOwner.0 }
    }

    var client: MailClient {
        get throws { try mailOwner.1 }
    }

    private var mailOwner: (Int64, MailClient) {
        get throws {
            guard case .account(let id, let client) = owner else { throw MailError.notFound }
            return (id, client)
        }
    }

    private var ownerLabel: String {
        switch owner {
        case .account(let id, _): "account \(id)"
        case .login(let id): "login \(id)"
        }
    }

    private func pendingRows() async -> [PendingOperationRecord] {
        let rows =
            switch owner {
            case .account(let id, _): try? await store.pendingOperations(accountId: id)
            case .login(let id): try? await store.pendingOperations(loginId: id)
            }
        return rows ?? []
    }

    // MARK: - Running on its own

    /// Sends what is waiting, and from then on whatever becomes ready, without anything else
    /// having to ask.
    ///
    /// Tell it the network's state first: offline it only counts what waits.
    public func start() async {
        guard !isRunning else { return }
        isRunning = true
        isStopped = false
        await summary()
        wake()
    }

    /// Nothing is sent once this returns, whoever asks. A request that was out is cancelled and its
    /// row waits for the next start.
    public func stop() async {
        isRunning = false
        isStopped = true
        nextWake?.cancel()
        draining?.cancel()
        await draining?.value
    }

    /// Offline, rows wait without counting attempts. Coming back sends them.
    public func apply(conditions: MirrorConditions) {
        let wasPaused = isPaused
        isOffline = conditions.isOffline
        if isRunning, wasPaused, !isPaused { wake() }
    }

    /// One task until the next backoff ends. It holds nothing: the time is in the row, so a quit
    /// only means the next launch looks again.
    private func scheduleNextWake() async {
        nextWake?.cancel()
        nextWake = nil
        guard isRunning, !isPaused else { return }
        let now = configuration.now()
        // A parked row waits for the user and not for a clock.
        let times = await pendingRows().filter {
            $0.lastError.map { !DAVWrite.parkedMarkers.contains($0) } ?? true
        }
        .compactMap(\.nextAttemptAt)
        guard let next = times.min(), isRunning else { return }
        let sleep = configuration.sleep
        nextWake = Task { [weak self] in
            guard (try? await sleep(.seconds(max(1, next - now)))) != nil else { return }
            await self?.wake()
        }
    }

    // MARK: - Surfacing

    /// The queue depth and the failures, republished after every change.
    ///
    /// `offline-queue.md` derives the count from a database observation. This publishes it
    /// from the drainer instead, because `NCMailStore` exposes the queue
    /// as a read and not as a `StoreObservation`. The values are identical; only the delivery
    /// differs, and the document says so.
    ///
    /// Each iteration gets the current summary immediately, so a view that subscribes late
    /// draws the right thing without waiting for the next change.
    public nonisolated var pendingCount: AsyncStream<PendingSummary> {
        AsyncStream { continuation in
            let id = UUID()
            continuation.onTermination = { _ in
                Task { await self.removeSubscriber(id) }
            }
            Task { await self.addSubscriber(id, continuation) }
        }
    }

    private func addSubscriber(_ id: UUID, _ continuation: AsyncStream<PendingSummary>.Continuation) {
        subscribers[id] = continuation
        continuation.yield(lastSummary)
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    /// The summary as the database has it right now. Also refreshes what subscribers see.
    @discardableResult
    public func summary() async -> PendingSummary {
        let rows = await pendingRows()
        return publish(OperationCollapse.collapse(rows))
    }

    /// Publishes the summary of `work` without going back to the database.
    ///
    /// The drain already holds the list, and re-reading the queue after every operation was
    /// half of what made a thousand of them take a minute.
    @discardableResult
    private func publish(_ work: [CollapsedOperation]) -> PendingSummary {
        // `offline-queue.md`'s count is `state != 'inFlight' AND attempts >= 5`: an
        // operation being sent right now is not a failure, however many times it failed
        // before.
        let failing = work.filter { !$0.isInFlight && $0.attempts >= configuration.visibleAfterAttempts }
        let summary = PendingSummary(
            queued: work.count,
            failing: failing.count,
            failures: failing.map {
                PendingFailure(
                    id: $0.id,
                    kind: $0.kind,
                    messageId: $0.messageId,
                    attempts: $0.attempts,
                    lastError: $0.lastError
                )
            }
        )
        lastSummary = summary
        for continuation in subscribers.values { continuation.yield(summary) }
        return summary
    }

    // MARK: - OperationDraining

    /// The fields a not-yet-sent operation owns, so a sync does not overwrite them.
    ///
    /// Collapsed first, so star-unstar-star answers the final state rather than three
    /// intents, and merged across rows so one message yields one intent.
    public func pendingIntents() async -> [PendingIntent] {
        let rows = await pendingRows()
        var byMessage: [Int64: [String: Bool]] = [:]
        for item in OperationCollapse.collapse(rows) {
            guard !item.payload.flags.isEmpty, let messageId = item.messageId else { continue }
            byMessage[messageId, default: [:]].merge(item.payload.flags) { _, later in later }
        }
        return
            byMessage
            .map { PendingIntent(messageId: $0.key, flags: $0.value) }
            .sorted { $0.messageId < $1.messageId }
    }

    /// Sends everything that is ready, oldest first, and returns when nothing more can go.
    ///
    /// "Nothing more" is the queue being empty, everything left waiting out a backoff, the
    /// network being gone, or the session having expired. None of those is an error here:
    /// the rows keep their state and the next wake tries again.
    public func drain() async {
        guard let task = drainingTask() else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Runs what waits and returns when nothing is being sent any more, also when that was under
    /// way already. Not for anything a pass itself calls: it would wait for itself.
    public func drainToEnd() async {
        wake()
        await draining?.value
    }

    /// The task to join, claimed before anything is awaited. Nil when there is nothing to wait
    /// for: paused, or a pass is under way and another was noted to follow. That one is not
    /// waited for because it can be the caller itself, which asked for a sync that drains first.
    private func drainingTask() -> Task<Void, Never>? {
        guard !isPaused else { return nil }
        guard !isDraining else {
            wantsAnotherPass = true
            return nil
        }
        if let draining { return draining }
        let task = Task { await runPasses() }
        draining = task
        return task
    }

    private func runPasses() async {
        isDraining = true
        repeat {
            wantsAnotherPass = false
            await onePass()
            if needsAccountRefresh {
                needsAccountRefresh = false
                if let accountId = try? accountId { await configuration.refreshAccount?(accountId) }
            }
            // Inside the loop: something asked for while the clock is set still gets its pass.
            if !wantsAnotherPass { await scheduleNextWake() }
        } while wantsAnotherPass && !Task.isCancelled && !isPaused
        isDraining = false
        draining = nil
    }

    /// One collapse, then one request per work item, in order.
    ///
    /// The collapse happens **once per pass** and not once per request, which is the one
    /// place this departs from `offline-queue.md`'s wording. Re-reading and re-collapsing the
    /// whole queue before every request made a thousand queued operations take 52.4 seconds
    /// against a transport that answers instantly; doing it once takes 0.45-0.8. Nothing is lost:
    /// an operation queued during the pass wakes the drainer, which runs another pass, and
    /// the only thing it misses is the chance to fold into an item already being sent.
    private func onePass() async {
        let rows = await pendingRows()
        var work = OperationCollapse.collapse(rows)
        if loginId != nil, await releaseAbandonedCopies(work) { work = OperationCollapse.collapse(await pendingRows()) }
        publish(work)

        var index = 0
        while index < work.count, !Task.isCancelled, !isPaused {
            let item = work[index]
            guard item.nextAttemptAt.map({ $0 <= configuration.now() }) ?? true,
                !isHeld(item, behind: work[..<index]),
                item.payload.dav?.mergedInto == nil || !work.contains(where: { item.waits(forMerge: $0) })
            else {
                index += 1
                continue
            }
            guard discarding.isDisjoint(with: item.absorbedIds) else {
                // Still in `work`, so what depends on it waits as well.
                index += 1
                continue
            }
            sending.formUnion(item.absorbedIds)
            defer { sending.subtract(item.absorbedIds) }
            do {
                guard try await store.markInFlight(ids: item.absorbedIds) else {
                    // Discarded since this pass began, wholly or in part. The next one reads again.
                    work.remove(at: index)
                    wantsAnotherPass = true
                    continue
                }
            } catch {
                OperationLog.queue.error("queue claim failed: \(describeOperation(error), privacy: .public)")
                return
            }
            if item.sendsNothing {
                if await finishWithoutSending(item) { work.remove(at: index) } else { index += 1 }
                publish(work)
                continue
            }
            let outcome = await attempt(item)
            if outcome.resolved {
                work.remove(at: index)
                // Passed over because this was behind it.
                if item.kind == .contactPut, work[..<index].contains(where: { $0.waits(forMerge: item) }) {
                    wantsAnotherPass = true
                }
            } else {
                work[index].attempts = outcome.attempts
                index += 1
            }
            publish(work)
            guard outcome.carryOn else { return }
        }
    }

    /// What one attempt left behind.
    private struct Outcome {
        /// The rows are gone from the queue, whether sent, dropped or discarded.
        var resolved: Bool
        /// The operation's attempt count now, for the indicator.
        var attempts: Int
        /// Whether the pass should try the next operation.
        var carryOn: Bool
    }

    /// One request and what it left behind.
    private func attempt(_ item: CollapsedOperation) async -> Outcome {
        do {
            // A create answers with the server's id, which goes over its placeholder in the
            // same transaction that clears the row (ADR-0081).
            if item.kind.isCalendar {
                if try await sendCalendar(item) != nil {
                    return Outcome(
                        resolved: false, attempts: max(item.attempts, configuration.visibleAfterAttempts),
                        carryOn: true)
                }
            } else {
                let effects = try await send(item)
                try await store.finish(ids: item.absorbedIds, applying: effects)
                if let partner = item.payload.dav?.transfer?.partnerLoginId { await configuration.wakeLogin?(partner) }
            }
            OperationLog.queue.info(
                """
                operation \(item.id, privacy: .public) \(item.kind.rawValue, privacy: .public) sent, \
                \(item.absorbedIds.count, privacy: .public) row(s) cleared
                """
            )
            return Outcome(resolved: true, attempts: item.attempts, carryOn: true)
        } catch DAVError.server(429, _, _) where item.kind.isCalendar {
            // One limit is about one kind of request; the other rows may go on.
            var outcome = await handle(.rateLimited(retryAfter: Self.patience(for: item.kind)), for: item)
            outcome.carryOn = true
            return outcome
        } catch let error as DAVError {
            let error = Self.mailError(for: error)
            if case .transport = error, Task.isCancelled {
                await releaseClaim(item)
                return Outcome(resolved: false, attempts: item.attempts, carryOn: false)
            }
            return await handle(error, for: item)
        } catch let error as MailError {
            // A cancelled request surfaces as a transport failure, because that is what the
            // client saw. It is not the operation's fault and must not count against it.
            if case .transport = error, Task.isCancelled {
                await releaseClaim(item)
                return Outcome(resolved: false, attempts: item.attempts, carryOn: false)
            }
            return await handle(error, for: item)
        } catch let stop as ContactStop {
            await park(item, stop)
            return Outcome(
                resolved: false, attempts: max(item.attempts, configuration.visibleAfterAttempts), carryOn: true)
        } catch PlaceholderError.waiting {
            // Not a failure and not a reason to stop: the next pass asks again.
            await releaseClaim(item)
            return Outcome(resolved: false, attempts: item.attempts, carryOn: true)
        } catch PlaceholderError.abandoned {
            if item.kind.isSignature { return await handle(.notFound, for: item) }
            await resolve(item, applying: [])
            OperationLog.queue.info("operation \(item.id, privacy: .public) dropped: its create is gone")
            return Outcome(resolved: true, attempts: item.attempts, carryOn: true)
        } catch is CancellationError {
            await releaseClaim(item)
            return Outcome(resolved: false, attempts: item.attempts, carryOn: false)
        } catch {
            return await handle(.transport(error), for: item)
        }
    }

    private func handle(_ error: MailError, for item: CollapsedOperation) async -> Outcome {
        if let message = signatureRefusal(error, for: item) {
            // The one save whose loss the user would not notice until a mail went out with the
            // wrong text, so it is put back and reported (ADR-0130).
            await resolve(
                item, applying: reversal(of: item) + settledSignature(item, .failed(message: message)))
            needsAccountRefresh = true
            OperationLog.queue.error(
                "operation \(item.id, privacy: .public) refused: \(error.description, privacy: .public)")
            return Outcome(resolved: true, attempts: item.attempts, carryOn: true)
        }
        switch error {
        case .notFound:
            // The message is gone server-side. Drop the operation *and* the local row: the
            // user's change is moot and the mirror is simply behind. No error is shown —
            // `offline-queue.md` is explicit that this is the quiet path.
            //
            // This is also what cleans up a row orphaned by a message deleted elsewhere:
            // `pendingOperation.messageId` has no foreign key, so nothing else would.
            await resolve(item, applying: [LocalEffect(messageIds: touchedMessages(item), removesRows: true)])
            OperationLog.queue.info("operation \(item.id, privacy: .public) dropped: message gone server-side")
            return Outcome(resolved: true, attempts: item.attempts, carryOn: true)

        case .forbidden:
            // A 403 for a stale id is the ordinary answer, not a lost session: the Mail app
            // answers 403 for any id the user may not see, which includes one that no longer
            // exists. So the row goes, the account is re-read, and nothing signs anybody out.
            await resolve(item, applying: [])
            if !hasReportedForbidden {
                hasReportedForbidden = true
                OperationLog.queue.error("\(self.ownerLabel, privacy: .public) refused an operation (403)")
            }
            needsAccountRefresh = true
            return Outcome(resolved: true, attempts: item.attempts, carryOn: true)

        case .server(let status, _) where status == 409 || status == 412:
            // The server has moved on. Let it win, drop the row, and re-read the mailbox the
            // message came from so the mirror learns what actually happened.
            await resolve(item, applying: [])
            if let mailboxId = item.payload.before.mailboxIds.values.first ?? item.payload.destinationMailboxId {
                await configuration.forceSync?(mailboxId)
            }
            OperationLog.queue.info("operation \(item.id, privacy: .public) conflicted (\(status, privacy: .public))")
            return Outcome(resolved: true, attempts: item.attempts, carryOn: true)

        case .rateLimited(let retryAfter):
            // Not a failure. The server asked for patience and got it, and the attempt count
            // is left alone so a busy server never pushes an operation into the indicator.
            let seconds = retryAfter.map { Int64($0.components.seconds) } ?? 1
            try? await store.reschedule(
                ids: item.absorbedIds,
                attempts: nil,
                nextAttemptAt: configuration.now() + max(1, seconds),
                lastError: nil
            )
            OperationLog.queue.info("queue throttled for \(seconds, privacy: .public)s")
            return Outcome(resolved: false, attempts: item.attempts, carryOn: false)

        case .unauthorized:
            // Signing in again belongs to the login flow. Nothing is counted against the
            // operation, because the operation is not what is wrong.
            try? await store.reschedule(ids: item.absorbedIds, attempts: nil, nextAttemptAt: nil, lastError: nil)
            OperationLog.queue.error("\(self.ownerLabel, privacy: .public) queue paused: unauthorized")
            return Outcome(resolved: false, attempts: item.attempts, carryOn: false)

        default:
            let attempts = await recordFailure(item, error)
            // A 5xx is about this request; the next message may well work. A transport
            // failure is about the network, and nothing else will work until it is back.
            if case .transport = error {
                return Outcome(resolved: false, attempts: attempts, carryOn: false)
            }
            return Outcome(resolved: false, attempts: attempts, carryOn: true)
        }
    }

    /// Puts a claimed operation back, in a task of its own.
    ///
    /// Cancellation is the reason for the extra task. The enclosing task is already being
    /// torn down, and a database write from a cancelled task can be refused — which would
    /// leave the row marked `inFlight` with nothing in flight.
    private func releaseClaim(_ item: CollapsedOperation) async {
        let store = store
        let ids = item.absorbedIds
        // A contact's row is marked as tried: the request was out, and a **Discard** has to know that
        // the server may have acted on it. A calendar's keeps a journal instead.
        let attempts = item.kind.isContactCard ? max(1, item.attempts) : nil
        await Task {
            try? await store.reschedule(ids: ids, attempts: attempts, nextAttemptAt: nil, lastError: nil)
        }
        .value
    }

    @discardableResult
    private func recordFailure(_ item: CollapsedOperation, _ error: MailError) async -> Int {
        let attempts = item.attempts + 1
        try? await store.reschedule(
            ids: item.absorbedIds,
            attempts: attempts,
            nextAttemptAt: configuration.now() + configuration.backoff(after: attempts),
            lastError: error.description
        )
        OperationLog.queue.error(
            """
            operation \(item.id, privacy: .public) failed \(attempts, privacy: .public)×: \
            \(error.description, privacy: .public)
            """
        )
        return attempts
    }

    private func resolve(_ item: CollapsedOperation, applying effects: [LocalEffect]) async {
        do {
            try await store.finish(ids: item.absorbedIds, applying: effects)
        } catch {
            OperationLog.queue.error("queue cleanup failed: \(describeOperation(error), privacy: .public)")
        }
    }

    /// The local rows an operation touched, for the branches that have to undo or erase them.
    private func touchedMessages(_ item: CollapsedOperation) -> [Int64] {
        item.payload.before.messageIds.isEmpty
            ? item.messageId.map { [$0] } ?? []
            : item.payload.before.messageIds
    }

    // MARK: - Requests

    /// - Returns: the local effects a success writes: a create's server id, and the columns an
    ///   account or alias change set.
    private func send(_ item: CollapsedOperation) async throws -> [LocalEffect] {
        if item.kind.isDAV { return try await sendDAV(item) }
        if item.kind == .calendarSetting {
            try await sendCalendarSetting(item)
            return []
        }
        switch item.kind {
        case .setFlags, .move, .delete, .moveThread, .deleteThread, .trustSender:
            try await sendV1(item)
            return []
        default:
            return try await sendV2(item)
        }
    }

    private func sendV1(_ item: CollapsedOperation) async throws {
        if item.kind == .trustSender {
            try await sendTrust(item)
            return
        }
        guard let remoteId = item.payload.remoteId else {
            // A row with no server id cannot be sent and never will be. Dropping it is the
            // only outcome that does not wedge the queue behind it.
            throw MailError.notFound
        }
        switch item.kind {
        case .setFlags:
            _ = try await client.put(
                Endpoint.setFlags(messageId: Int(remoteId)),
                body: SetFlagsRequest(flags: item.payload.flags)
            )
        case .move:
            _ = try await client.post(
                Endpoint.moveMessage(id: Int(remoteId)),
                // `destFolderId` here, `destMailboxId` on the thread route below. Same
                // concept, two spellings, both upstream's.
                body: MoveMessageRequest(destFolderId: Int(try await remoteMailboxId(item)))
            )
        case .delete:
            _ = try await client.delete(Endpoint.deleteMessage(id: Int(remoteId)))
        case .moveThread:
            _ = try await client.post(
                Endpoint.moveThread(messageId: Int(remoteId)),
                body: MoveThreadRequest(destMailboxId: Int(try await remoteMailboxId(item)))
            )
        case .deleteThread:
            _ = try await client.delete(Endpoint.deleteThread(messageId: Int(remoteId)))
        default:
            // `trustSender` is sent by `sendTrust` above; v2 kinds never reach here.
            break
        }
    }

    /// Trust is per address on the server, so the request names the sender, not a message.
    private func sendTrust(_ item: CollapsedOperation) async throws {
        guard let email = item.payload.senderEmail, let trusted = item.payload.trusted else {
            // Unreadable intent: dropped like a row with no server id. `notFound` resolves it
            // with no local effect, because the effect names no rows.
            throw MailError.notFound
        }
        if trusted {
            _ = try await client.put(Endpoint.trustSender(email: email))
        } else {
            _ = try await client.delete(Endpoint.untrustSender(email: email))
        }
    }

    /// The server's id for a move destination, resolved at send time from the local id the
    /// row stores (ADR-0033).
    private func remoteMailboxId(_ item: CollapsedOperation) async throws -> Int64 {
        guard
            let localId = item.payload.destinationMailboxId,
            let mailbox = try await store.mailbox(id: localId)
        else {
            // The destination is not in the mirror any more. There is no request to make and
            // no id to guess, so the operation is dropped the same way a vanished message is.
            throw MailError.notFound
        }
        return mailbox.remoteId
    }

    // MARK: - The popover's two buttons

    /// **Retry now.** Clears every wait so the next pass takes everything, then runs one.
    ///
    /// The attempt counts stay. A retry that fails again should not have quietly reset the
    /// indicator the user pressed it from.
    public func retryAll() async {
        let rows = await pendingRows()
        let ids = rows.compactMap(\.id)
        guard !ids.isEmpty else { return }
        // One that is being sent stays claimed, or it could be discarded while the server acts on it.
        try? await store.reschedule(ids: ids, attempts: nil, nextAttemptAt: nil, lastError: nil, ifWaiting: true)
        await drain()
    }

    /// **Discard.** Drops the operation and puts the mirror back where it was.
    ///
    /// - Parameter operationId: the id from ``PendingSummary/failures``, which is the oldest
    ///   row of a collapsed group. Discarding it discards the whole group, because the group
    ///   is what the user was shown and reverting half of star-unstar-star would leave the
    ///   screen in a state nobody asked for.
    ///
    /// One case cannot be reverted: a `delete` of a message that was already in trash erased
    /// the row, and there is nothing left to restore. The operation is dropped and the next
    /// sync brings the message back, because the server was never told. `offline-queue.md`
    /// records that exception.
    public func discard(operationId: Int64) async {
        let rows = await pendingRows()
        guard let item = OperationCollapse.collapse(rows).first(where: { $0.absorbedIds.contains(operationId) })
        else { return }

        await revert(item)
        OperationLog.queue.info(
            "operation \(item.id, privacy: .public) discarded, \(item.absorbedIds.count, privacy: .public) row(s)"
        )
        await summary()
    }

    /// Drops every queued operation of this owner and reverts each one.
    ///
    /// The **Discard** answer to signing out with a non-empty queue
    /// ([offline-queue.md](../../../../docs/architecture/offline-queue.md#sign-out-and-pending-work)).
    /// Newest first, so a message moved twice ends up where it started rather than where the
    /// first of the two moves left it.
    ///
    /// Returns when nothing is being sent any more. What the discarded writes had done on the
    /// server is taken back by then, while there is still somebody signed in to do it. Offline
    /// that stays queued, and counts as unsent; discarding once more, with nothing else left,
    /// drops it.
    public func discardAll() async {
        let work = OperationCollapse.collapse(await pendingRows())
        if !work.isEmpty, work.allSatisfy(\.isCleanup), draining == nil {
            for item in work { await resolve(item, applying: []) }
        } else {
            await discardEdits(work)
            await drainToEnd()
            // One that was being sent could not be discarded, and may have failed since.
            await discardEdits(OperationCollapse.collapse(await pendingRows()))
            await drainToEnd()
        }
        await summary()
    }

    private func discardEdits(_ rows: [CollapsedOperation]) async {
        var work = rows
        // One that is being sent stays, and must not keep the others from going.
        while let item = work.last(where: { !$0.isCleanup && sending.isDisjoint(with: $0.absorbedIds) }) {
            await revert(item)
            // Read again: discarding the deletion of a calendar brings back what waited in it.
            let left = OperationCollapse.collapse(await pendingRows())
            guard left != work else { break }
            work = left
        }
    }

    private func revert(_ item: CollapsedOperation) async {
        guard sending.isDisjoint(with: item.absorbedIds) else { return }
        discarding.formUnion(item.absorbedIds)
        defer { discarding.subtract(item.absorbedIds) }
        guard item.kind.isDAV else {
            await resolve(item, applying: reversal(of: item))
            return
        }
        do {
            guard item.kind.isCalendar else {
                try await discardContact(item, rows: await pendingRows())
                if isRunning { wake() }
                return
            }
            let work = OperationCollapse.collapse(await pendingRows())
            guard
                let gone = try await CalendarDiscard(store: store, now: configuration.now())
                    .run(item, among: work, isSender: true)
            else { return }
            let ids = gone.compactMap(\.payload.dav).flatMap { [$0.calendarId, $0.destinationCalendarId] }
            // The server may have changed the object meanwhile, and the sync left it alone.
            await configuration.refreshCalendars?(Set(ids.compactMap(\.self)))
            // What it may have left on the server is taken back there, once this is not held any more.
            if isRunning { wake() }
        } catch {
            OperationLog.queue.error("discard failed: \(describeOperation(error), privacy: .public)")
        }
    }

    /// The effects that put the mirror back to ``OperationPayload/before``.
    private func reversal(of item: CollapsedOperation) -> [LocalEffect] {
        guard !item.payload.erases else { return [] }
        var effects: [LocalEffect] = []

        if !item.payload.before.flags.isEmpty {
            effects.append(
                LocalEffect(messageIds: touchedMessages(item), flags: item.payload.before.flags)
            )
        }
        // One effect per source mailbox: a move that gathered messages from three folders
        // puts each one back where it came from, not all three into the first.
        let byMailbox = Dictionary(grouping: item.payload.before.mailboxIds.keys) { messageId in
            item.payload.before.mailboxIds[messageId]
        }
        for (mailboxId, messageIds) in byMailbox {
            guard let mailboxId else { continue }
            effects.append(LocalEffect(messageIds: messageIds.sorted(), mailboxId: mailboxId))
        }
        // A sender trust puts each body back to what it held, which was not one value for all
        // of them: some may have been trusted by the server already.
        if let trust = item.payload.before.senderTrusted {
            let byValue = Dictionary(grouping: trust.keys) { trust[$0] ?? false }
            for (value, messageIds) in byValue {
                effects.append(LocalEffect(messageIds: messageIds.sorted(), isSenderTrusted: value))
            }
        }
        // A v2 kind's settings rows, written back from `before.rows` (ADR-0081).
        let rows = rowReversal(of: item)
        if !rows.isEmpty {
            effects.append(LocalEffect(messageIds: [], rows: rows))
        }
        return effects
    }

    // MARK: - Waking

    /// Called after a commit, a reconnect, or a sync pass. Starts a drain if one is not
    /// already running, and marks one to follow if it is.
    public func wake() {
        _ = drainingTask()
    }
}

/// `describe(_:)` for this file's catch sites.
func describeOperation(_ error: any Error) -> String {
    if let error = error as? OperationError { return error.description }
    return describe(error)
}
