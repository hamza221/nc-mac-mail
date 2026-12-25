// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailNet
internal import NCMailStore

/// Stage 2: one account-wide queue of bodies, newest first, a few requests at a time.
///
/// This is the expensive stage and the only one the server really feels. `GET /body` opens
/// an IMAP connection, fetches, parses and sanitises; it is not a database read. The four
/// rules in `local-mirror.md` — bounded concurrency, yield to the user, back off on
/// pressure, stop when the machine is not ours — are implemented here, and each one is a
/// promise to somebody else's server.
extension MirrorCoordinator {
    /// One pass: every body missing from the database when the queue last looked.
    func runBodyStage() async throws {
        if let reason = bodyPauseReason {
            MirrorLog.mirror.info("stage 2 held: \(reason.rawValue, privacy: .public)")
            return
        }
        pendingBodies.removeAll(keepingCapacity: true)
        isBodyQueueExhausted = false

        await withTaskGroup(of: Void.self) { group in
            // One worker more than there are slots, so that while one of them is storing a
            // batch every slot still has a request in it.
            for _ in 0...max(1, configuration.bodyConcurrency) {
                group.addTask(priority: .utility) { await self.bodyWorker() }
            }
        }
        await storeFetchedBodies()
        // A 401 is the account's, not one message's: it ends the run the way a 401 in the
        // bootstrap does, so the account is marked failed rather than paused.
        if isBodyStageUnauthorized { throw MailError.unauthorized }
        try Task.checkCancellation()
    }

    /// Everything that stops bodies: what stops the whole mirror, plus the three conditions
    /// etiquette rule 4 names — Low Power Mode, an expensive path, a constrained path.
    var bodyPauseReason: MirrorPauseReason? {
        if let reason = runPauseReason { return reason }
        if configuration.isLowPowerModeEnabled() { return .lowPowerMode }
        if conditions.isExpensive { return .expensiveNetwork }
        if conditions.isConstrained { return .constrainedNetwork }
        return nil
    }

    private func bodyWorker() async {
        while !Task.isCancelled {
            await releaseThrottleIfExpired()

            // Account first, then the process-wide cap, in that order everywhere, so two
            // workers cannot each hold half of what the other needs. And both before the
            // claim: a message claimed by a worker that is still waiting for a slot could not
            // be prioritised, because it would look as if it were already on its way.
            await accountBudget.acquire()
            await globalBudget.acquire()
            let item = canFetchBodies ? await claimNextBody() : nil
            var result = BodyFetch.nothing
            if let item {
                result = await fetchBody(item)
                // Before the slot is free: the next worker may be offered this one again, and
                // must not take the queue for empty because it still looks claimed.
                if case .body = result {} else { release(item.id) }
            }
            await globalBudget.release()
            // Waited out with the account's slot and without the shared one: this server's
            // `Retry-After` is no reason to hold up an account on another.
            if case .throttled(let wait) = result { try? await configuration.sleep(wait) }
            await accountBudget.release()

            guard let item else { return }
            if case .body(let body) = result {
                fetchedBodies.append((messageId: item.id, body: body))
                if isBodyWriteDue { await storeFetchedBodies() }
            }
            // Between items, so a burst of small bodies cannot starve the scroll view.
            await Task.yield()
        }
    }

    private func release(_ messageId: Int64) {
        inFlightBodyIds.remove(messageId)
        awaitedBodyIds.remove(messageId)
    }

    private var canFetchBodies: Bool {
        !Task.isCancelled && bodyPauseReason == nil && !isBodyStageUnauthorized
    }

    // MARK: - The queue

    /// The next message to fetch, refilling from the database when the in-memory slice runs
    /// out. Newest first across every mailbox of the account, because recency is what
    /// people open.
    private func claimNextBody() async -> BodyBackfillItem? {
        if pendingBodies.isEmpty, !isBodyQueueExhausted {
            // Over-fetch by what is in flight: those rows are still `missing` in the
            // database (deliberately — see the note on `pendingBodies`), so without the
            // slack a batch could come back entirely full of work already being done.
            let batch =
                (try? await store.nextBodyBackfillBatch(
                    accountId: accountId,
                    limit: configuration.bodyBatchSize + inFlightBodyIds.count
                )) ?? []
            pendingBodies = batch.filter { !inFlightBodyIds.contains($0.id) }
            if pendingBodies.isEmpty { isBodyQueueExhausted = true }
        }
        guard !pendingBodies.isEmpty else { return nil }
        let item = pendingBodies.removeFirst()
        inFlightBodyIds.insert(item.id)
        return item
    }

    // MARK: - One body

    private enum BodyFetch {
        case body(MessageBodyWrite)
        /// Nothing to store, and the reason has been dealt with.
        case nothing
        /// The server asked for a pause before the next request.
        case throttled(Duration)
    }

    /// `GET /body`, mapped and ready to store.
    private func fetchBody(_ item: BodyBackfillItem) async -> BodyFetch {
        let messageId = item.id
        do {
            // The request takes the server's id; the write takes the mirror's. They are not
            // the same number once a second server is signed in (ADR-0033).
            let body = try await client.get(.messageBody(id: Int(item.remoteId)))
            return .body(try MirrorMapping.bodyWrite(body, fetchedAt: configuration.now()))
        } catch is CancellationError {
            // The row stays `missing`; the next run picks it up.
        } catch MailError.unauthorized {
            await loseAuthentication(messageId)
        } catch MailError.notFound {
            await abandonBody(messageId, why: "notFound")
        } catch MailError.forbidden {
            // The ordinary answer to an id the server will not show us, which for a mirror
            // means the message was deleted elsewhere. Not a lost session, not a sign-out.
            await abandonBody(messageId, why: "forbidden")
        } catch MailError.rateLimited(let retryAfter) {
            await applyThrottle()
            return .throttled(retryAfter ?? .seconds(1))
        } catch {
            await countBodyFailure(messageId, error)
        }
        return .nothing
    }

    // MARK: - Storing

    private var isBodyWriteDue: Bool {
        fetchedBodies.count >= configuration.bodyWriteBatchSize
            || configuration.now() - lastBodyWriteAt >= configuration.bodyWriteInterval
            || fetchedBodies.contains { awaitedBodyIds.contains($0.messageId) }
    }

    /// Stores every downloaded body in one transaction.
    ///
    /// A transaction that touches `message` runs the app's live queries again, which costs
    /// far more than the bodies in it, so the bodies of about a second share one.
    ///
    /// In a task of its own, because GRDB refuses to write from a cancelled one: pausing
    /// must not throw away mail that has already been downloaded.
    private func storeFetchedBodies() async {
        guard !fetchedBodies.isEmpty else { return }
        let batch = fetchedBodies
        fetchedBodies.removeAll(keepingCapacity: true)
        lastBodyWriteAt = configuration.now()
        await Task { await self.store(batch) }.value
        for entry in batch { release(entry.messageId) }
        await publishProgress()
    }

    private func store(_ batch: [(messageId: Int64, body: MessageBodyWrite)]) async {
        do {
            try await store.upsert(bodies: batch)
            for entry in batch { bodyFailureCounts[entry.messageId] = nil }
        } catch {
            // One of them cannot be stored, most likely because its message was deleted while
            // it was on its way. The others are not to blame.
            for entry in batch { await storeBody(entry.body, for: entry.messageId) }
        }
    }

    private func storeBody(_ body: MessageBodyWrite, for messageId: Int64) async {
        do {
            try await store.upsert(body: body, for: messageId)
            bodyFailureCounts[messageId] = nil
        } catch is CancellationError {
            // The row stays `missing`; the next run picks it up.
        } catch {
            await countBodyFailure(messageId, error)
        }
    }

    // MARK: - Failures

    private func abandonBody(_ messageId: Int64, why: String) async {
        MirrorLog.mirror.info(
            "message \(messageId, privacy: .public) body unavailable (\(why, privacy: .public)); marked failed"
        )
        try? await store.setBodyState(.failed, messageIds: [messageId])
        bodyFailureCounts[messageId] = nil
    }

    /// 401: the app password is gone, which is not the message's fault. Nothing is counted
    /// against it — three strikes would mark bodies the server still has as failed — and the
    /// stage stops for this run, because every other body would get the same answer.
    ///
    /// The 401 is recorded against the message's mailbox: `lastSyncError` is what the app's
    /// session-expiry trigger watches, so a revoked password found here raises the same
    /// modal a mailbox sync would (ux-spec.md, "Authentication lost (401) → modal").
    private func loseAuthentication(_ messageId: Int64) async {
        isBodyStageUnauthorized = true
        MirrorLog.mirror.error(
            "message \(messageId, privacy: .public) body refused: unauthorized; stage 2 stopped"
        )
        guard let mailboxId = try? await store.message(id: messageId)?.mailboxId else { return }
        try? await store.recordSyncFailure(mailboxId: mailboxId, message: describe(MailError.unauthorized))
    }

    /// Three strikes and the message is left to the deep reconcile rather than retried in a
    /// loop that would spend the whole backfill budget on one broken message.
    private func countBodyFailure(_ messageId: Int64, _ error: any Error) async {
        let count = (bodyFailureCounts[messageId] ?? 0) + 1
        bodyFailureCounts[messageId] = count
        MirrorLog.mirror.error(
            """
            message \(messageId, privacy: .public) body failed \(count, privacy: .public)×: \
            \(describe(error), privacy: .public)
            """
        )
        guard count >= configuration.bodyFailureLimit else {
            // Still `missing`, so the next refill offers it again.
            return
        }
        try? await store.setBodyState(.failed, messageIds: [messageId])
        bodyFailureCounts[messageId] = nil
    }

    // MARK: - Etiquette rule 3: back off on pressure

    /// Halves body concurrency for ten minutes. After
    /// the ten minutes it returns to ``MirrorConfiguration/bodyConcurrencyAfterPressure`` and
    /// not to the full number: that one is only for servers that have never complained.
    ///
    /// `MailClient` has already honoured the header up to three times by the time this
    /// error escapes it, so the wait the caller adds is not the header's first hearing — it is
    /// what stops the other worker walking straight into the same wall with the next message.
    private func applyThrottle() async {
        let now = configuration.now()
        let until = now + configuration.throttleCooldownSeconds
        if throttledUntil == nil {
            bodyConcurrencyCeiling = min(bodyConcurrencyCeiling, configuration.bodyConcurrencyAfterPressure)
            await accountBudget.setLimit(max(1, bodyConcurrencyCeiling / 2))
            MirrorLog.mirror.error(
                """
                account \(self.accountId, privacy: .public) throttled by the server; \
                body concurrency halved for \(self.configuration.throttleCooldownSeconds, privacy: .public)s
                """
            )
        }
        throttledUntil = max(throttledUntil ?? until, until)
    }

    func releaseThrottleIfExpired() async {
        guard let until = throttledUntil, configuration.now() >= until else { return }
        throttledUntil = nil
        await accountBudget.setLimit(bodyConcurrencyCeiling)
        MirrorLog.mirror.info("account \(self.accountId, privacy: .public) throttle lifted")
    }

    // MARK: - Etiquette rule 2: yield to the user

    /// The user opened a message whose body is not mirrored yet.
    ///
    /// It jumps the whole queue and preempts a backfill slot rather than waiting for one,
    /// so interactive latency is one round trip regardless of how much backfill is in
    /// flight. It also runs while the mirror is paused, on Low Power Mode and on a metered
    /// network: those are reasons not to download fifty thousand bodies unasked, not
    /// reasons to refuse the one the user is looking at.
    ///
    /// Returns once the body is in the database, so the caller knows when the view will
    /// have it. The view itself reads the row through a `ValueObservation` and never this
    /// return value.
    public func prioritise(messageId: Int64) async {
        guard !inFlightBodyIds.contains(messageId) else {
            awaitedBodyIds.insert(messageId)
            if isBodyWriteDue { await storeFetchedBodies() }
            return
        }
        // The row also supplies the server id the request needs, which the view has no
        // business knowing (ADR-0033).
        guard let record = try? await store.message(id: messageId), record.bodyState != .present else {
            return
        }
        let item = BodyBackfillItem(id: messageId, remoteId: record.remoteId)
        pendingBodies.removeAll { $0.id == messageId }
        inFlightBodyIds.insert(messageId)

        await accountBudget.preempt()
        let result = await fetchBody(item)
        if case .throttled(let wait) = result { try? await configuration.sleep(wait) }
        await accountBudget.release()
        if case .body(let body) = result { await storeBody(body, for: messageId) }

        release(messageId)
        await publishProgress()
    }
}
