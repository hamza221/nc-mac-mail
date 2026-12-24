// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore
public import NCMailNet
public import NCMailStore
internal import OSLog

/// Keeps one login's `serverSnapshot` row current: what the server is, and has (ADR-0151).
///
/// It runs at every launch, on request, and never on a timer. A view does not call this to learn
/// something: it observes the row and asks ``ServerFeature/isAvailable(on:)`` with
/// ``ServerSnapshotRecord/snapshot``.
public actor ServerFeatureCheck {
    private let store: MailStore
    private let client: MailClient
    private let loginId: Int64
    private let now: @Sendable () -> Date

    private var conditions = MirrorConditions()
    private var current: Task<Bool, Never>?
    /// The launch check has not succeeded yet, so a wake or a reconnect tries again.
    private var isDue = false
    private var isStopped = false

    public init(
        store: MailStore, client: MailClient, loginId: Int64, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.client = client
        self.loginId = loginId
        self.now = now
    }

    /// The launch check, on a task of its own.
    public func start() {
        isStopped = false
        isDue = true
        retryIfDue()
    }

    public func stop() async {
        isStopped = true
        isDue = false
        current?.cancel()
        _ = await current?.value
    }

    /// Retries a launch check that failed. One that succeeded is not repeated.
    public func wake() {
        retryIfDue()
    }

    public func apply(conditions newConditions: MirrorConditions) {
        conditions = newConditions
        retryIfDue()
    }

    private func retryIfDue() {
        guard isDue else { return }
        Task { await self.check() }
    }

    /// Asks the server now, or joins the check in flight. For **Check server features** in
    /// Settings: when it last ran is `checkedAt` on the row.
    ///
    /// - Returns: false when there was no answer, and then nothing has changed: a bad connection
    ///   never makes a feature disappear.
    @discardableResult
    public func check() async -> Bool {
        if let current { return await current.value }
        guard !conditions.isOffline, !isStopped else { return false }
        let task = Task { await self.run() }
        current = task
        let succeeded = await task.value
        current = nil
        return succeeded
    }

    private func run() async -> Bool {
        do {
            let snapshot = try await client.serverSnapshot(checkedAt: now())
            try Task.checkCancellation()
            try await store.save(serverSnapshot: ServerSnapshotRecord(snapshot, loginId: loginId))
            isDue = false
            ContactsLog.calendars.info(
                "login \(self.loginId, privacy: .public) server check: \(snapshot.version, privacy: .public)")
            return true
        } catch {
            let shape = (error as? MailError)?.description ?? String(describing: type(of: error))
            ContactsLog.calendars.error(
                "login \(self.loginId, privacy: .public) server check failed: \(shape, privacy: .public)")
            return false
        }
    }

    /// The last known answer. When there is none yet, which is the case during sign-in setup, it
    /// asks first. Nil when that fails.
    public func snapshot() async -> ServerSnapshot? {
        if let known = await stored() { return known }
        return await check() ? await stored() : nil
    }

    private func stored() async -> ServerSnapshot? {
        // A database that cannot be read has bigger problems than a hidden button.
        (try? await store.serverSnapshot(loginId: loginId))?.snapshot
    }

    /// Hides `feature` until the next check when `error` says its route is not there: 404, 405
    /// or 501. Call it with whatever a request to that route threw.
    ///
    /// Only the caller can tell a missing route from a missing object behind it, so a request
    /// that names an object must not pass its 404 here.
    ///
    /// - Returns: whether the error was such a refusal.
    @discardableResult
    public func note(_ error: any Error, from feature: ServerFeature) async throws -> Bool {
        guard Self.isMissingRoute(error) else { return false }
        try await store.markFeatureRefused(feature.rawValue, loginId: loginId)
        return true
    }

    static func isMissingRoute(_ error: any Error) -> Bool {
        switch error {
        case MailError.notFound, DAVError.notFound: true
        case MailError.server(let status, _): status == 405 || status == 501
        // DAV answers 405 to a verb it does not have, and that is this case.
        case DAVError.collectionConflict(let status, _): status == 405
        case DAVError.server(let status, _, _): status == 501
        default: false
        }
    }
}

extension ServerSnapshotRecord {
    /// The row as ``ServerFeature`` reads it. Nil when it cannot be read, which counts as never
    /// having checked.
    public var snapshot: ServerSnapshot? {
        ServerSnapshot(
            serverVersion: serverVersion, apps: apps, capabilitiesJSON: capabilitiesJSON,
            refusedFeatures: refusedFeatures, checkedAt: Date(timeIntervalSince1970: TimeInterval(checkedAt)))
    }

    init(_ snapshot: ServerSnapshot, loginId: Int64) throws {
        self.init(
            loginId: loginId,
            serverVersion: snapshot.version.description,
            apps: snapshot.apps.sorted(),
            capabilitiesJSON: try snapshot.capabilitiesJSON(),
            refusedFeatures: snapshot.refused.map(\.rawValue).sorted(),
            checkedAt: Int64(snapshot.checkedAt.timeIntervalSince1970)
        )
    }
}
