// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore
public import NCMailNet
public import NCMailStore
internal import OSLog

/// What one pass did, for tests, the live measurement and the log.
public struct CalendarSyncReport: Sendable, Equatable {
    /// Homes listed: the login's own and its delegators'.
    public var homesListed = 0
    /// Homes that could not be read. Their rows are as they were.
    public var homesFailed = 0
    public var calendarsListed = 0
    /// Calendars whose token moved and that got a round.
    public var calendarsSynced = 0
    public var calendarsFailed = 0
    public var objectsWritten = 0
    public var objectsDeleted = 0
    /// Changes left alone because a waiting write covers the object.
    public var objectsHeld = 0
    /// Objects the server has and this app cannot read.
    public var objectsUnreadable = 0
    public var multigetRequests = 0

    public init() {}
}

/// The CalDAV mirror of one Nextcloud login: its calendars, those of everybody who delegated to
/// it, and every object in them, hidden calendars included (ADR-0142).
///
/// One actor per login, as ``ContactsSync``. It only writes the store; views observe it. The
/// user's own changes go through the queue, never through here.
///
/// A request made while a pass is running gets a pass of its own afterwards. Joining the running
/// one, as contacts do, could answer it with what the server said before the request.
///
/// The spec is `docs/architecture/sync-engine.md`, "calendars".
public actor CalendarSync {
    /// Between passes when nothing wakes it.
    public static let interval: Duration = .seconds(600)

    private enum Scope {
        case everything
        case calendars(Set<Int64>)

        func union(_ other: Scope) -> Scope {
            if case .calendars(let ids) = self, case .calendars(let more) = other { return .calendars(ids.union(more)) }
            return .everything
        }
    }

    private typealias Pass = Task<CalendarSyncReport?, Never>

    private let store: MailStore
    private let client: DAVClient
    private let loginId: Int64
    private let pendingWrites: @Sendable () async throws -> [DAVWrite]
    private let snapshot: @Sendable () async -> ServerSnapshot?
    private let now: @Sendable () -> Date

    private var conditions = MirrorConditions()
    private var principalURL: URL?
    private var ownAddresses: Set<String>?
    /// By calendar, href to ETag. Kept in memory only: a new version of the app may read them.
    private var unreadable: [Int64: [String: String]] = [:]

    /// Calendars to read again as a whole, until a round has done it.
    private var refetchDue: Set<Int64> = []

    private var loop: Task<Void, Never>?
    private var running: Pass?
    private var queued: (scope: Scope, pass: Pass)?
    private var isStopped = false

    /// - Parameters:
    ///   - pendingWrites: the login's queued DAV writes, `{ try await
    ///     queue.pendingDAVWrites(loginId:) }` in the app. Nothing one of them covers is written.
    ///   - snapshot: what the server can do, ``ServerFeatureCheck/snapshot()`` in the app. The
    ///     first pass of a new login waits for it, so no calendar is shown before it is known
    ///     (ADR-0151).
    public init(
        store: MailStore,
        client: DAVClient,
        loginId: Int64,
        pendingWrites: @escaping @Sendable () async throws -> [DAVWrite],
        snapshot: @escaping @Sendable () async -> ServerSnapshot?,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.client = client
        self.loginId = loginId
        self.pendingWrites = pendingWrites
        self.snapshot = snapshot
        self.now = now
    }

    // MARK: - Scheduling

    /// A pass now, then one every ``interval``, until ``stop()``.
    public func start() {
        isStopped = false
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                _ = await self.syncNow()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    /// Ends the pass in flight and waits for it, so that nothing is written after a sign-out has
    /// deleted the rows.
    public func stop() async {
        isStopped = true
        loop?.cancel()
        loop = nil
        let passes = [running, queued?.pass].compactMap { $0 }
        for pass in passes { pass.cancel() }
        for pass in passes { _ = await pass.value }
    }

    /// The Mac woke, the network came back, or a calendar was changed: a pass over everything.
    public func wake() {
        _ = request(.everything)
    }

    /// What changed in one calendar. Cheaper than ``wake()`` by the listings of every home.
    public func wake(calendarId: Int64) {
        _ = request(.calendars([calendarId]))
    }

    /// A waiting write was discarded or given up, so the rows it covered may be anything. Every
    /// object of these calendars is read again, although neither their token nor an ETag has to
    /// have changed: the row put back can carry the ETag of a text it no longer has. Empty means
    /// the list of calendars changed.
    ///
    /// Offline, or when the round fails, it is made up for by the next pass.
    public func refresh(calendarIds: Set<Int64>) {
        guard !calendarIds.isEmpty else { return wake() }
        refetchDue.formUnion(calendarIds)
        _ = request(.calendars(calendarIds))
    }

    /// Offline, every pass is a no-op and nothing is touched. Coming back online wakes.
    public func apply(conditions newConditions: MirrorConditions) {
        let wasOffline = conditions.isOffline
        conditions = newConditions
        if wasOffline, !newConditions.isOffline { wake() }
    }

    /// A pass over everything, begun after this call. Nil when offline, stopped, or when the
    /// login itself could not be read; the mirror is then as it was. One home or calendar that
    /// fails is counted in the report instead.
    @discardableResult
    public func syncNow() async -> CalendarSyncReport? {
        await request(.everything)?.value
    }

    /// ``syncNow()`` for the objects of one calendar the store has.
    @discardableResult
    public func syncNow(calendarId: Int64) async -> CalendarSyncReport? {
        await request(.calendars([calendarId]))?.value
    }

    /// Requests that arrive before the next pass begins are one pass.
    private func request(_ scope: Scope) -> Pass? {
        guard !isStopped else { return nil }
        if let queued {
            self.queued = (queued.scope.union(scope), queued.pass)
            return queued.pass
        }
        let previous = running
        let pass = Pass {
            _ = await previous?.value
            return await self.runQueued()
        }
        queued = (scope, pass)
        return pass
    }

    private func runQueued() async -> CalendarSyncReport? {
        guard let next = queued else { return nil }
        queued = nil
        running = next.pass
        defer { running = nil }
        guard !conditions.isOffline, !Task.isCancelled else { return nil }
        do {
            let report =
                switch next.scope {
                case .everything: try await syncEverything()
                case .calendars(let ids): try await syncCalendars(ids)
                }
            log(report)
            return report
        } catch is CancellationError {
            return nil
        } catch {
            ContactsLog.calendars.error(
                "login \(self.loginId, privacy: .public) calendar pass failed: \(describeDAV(error), privacy: .public)")
            return nil
        }
    }

    // MARK: - The passes

    private func syncEverything() async throws -> CalendarSyncReport {
        var report = CalendarSyncReport()
        let features = await snapshot()
        let own = try await ownPrincipal()
        guard let home = own.calendarHome else { return report }

        let lists = CalendarListSync(
            store: store, client: client, loginId: loginId, principal: own.url, now: now)
        // The whole list first, so that the calendars are there while the objects arrive.
        var homes: [[CalendarListSync.Listed]] = []
        await list(
            lists, .init(url: home, delegator: nil, defaultCalendar: own.defaultCalendar), into: &homes,
            report: &report)
        // Older servers have the groups and not yet the rights behind them.
        if ServerFeature.delegation.isAvailable(on: features) {
            await listDelegatedHomes(lists, of: own.url, into: &homes, report: &report)
        }
        try Task.checkCancellation()
        for calendars in homes {
            try await syncObjects(calendars, report: &report)
        }
        return report
    }

    private func syncCalendars(_ ids: Set<Int64>) async throws -> CalendarSyncReport {
        var report = CalendarSyncReport()
        if ownAddresses == nil { _ = try await ownPrincipal() }
        let rows = try await store.calendars(loginId: loginId)
            .filter { $0.id.map(ids.contains) ?? false }
        try await syncObjects(
            rows.map { CalendarListSync.Listed(row: $0, syncToken: nil) }, report: &report)
        return report
    }

    /// Read on every pass, because the default calendar and the addresses can change.
    private func ownPrincipal() async throws -> CalendarPrincipal {
        let url: URL
        if let principalURL {
            url = principalURL
        } else {
            url = try await client.currentUserPrincipal()
            principalURL = url
        }
        let principal: CalendarPrincipal
        do {
            principal = try await client.principal(url)
        } catch DAVError.notFound {
            // The instance moved; find it again on the next pass.
            principalURL = nil
            throw DAVError.notFound
        }
        let addresses = Set(principal.addresses.map { $0.lowercased() })
        ownAddresses = addresses
        let text = String(decoding: try JSONEncoder().encode(addresses.sorted()), as: UTF8.self)
        let key = MailStore.calendarOwnAddressesKey(loginId: loginId)
        if try await store.metaValue(forKey: key) != text { try await store.setMetaValue(text, forKey: key) }
        return principal
    }

    // MARK: - Homes

    /// Lists one home. A failure is counted and logged, and costs no other home anything.
    private func list(
        _ lists: CalendarListSync, _ home: CalendarListSync.Home,
        into homes: inout [[CalendarListSync.Listed]], report: inout CalendarSyncReport
    ) async {
        do {
            let calendars = try await lists.run(home, pendingWrites: pendingWrites)
            homes.append(calendars)
            report.homesListed += 1
            report.calendarsListed += calendars.count
        } catch {
            failed(home: error, report: &report)
        }
    }

    private func listDelegatedHomes(
        _ lists: CalendarListSync, of principal: URL,
        into homes: inout [[CalendarListSync.Listed]], report: inout CalendarSyncReport
    ) async {
        let delegators: Set<URL>
        do {
            // Somebody can be in both groups of one delegator.
            delegators = Set(try await client.delegators(of: principal).map(\.principal))
            // Only now: a question that got no answer must not look like "nobody delegates".
            let current = Set(delegators.map(\.absoluteString))
            let known = Set(try await store.calendars(loginId: loginId).compactMap(\.delegatorURL))
            for gone in known.subtracting(current) {
                try await store.syncCalendars([], loginId: loginId, delegatorURL: gone)
            }
        } catch {
            return failed(home: error, report: &report)
        }
        let key = MailStore.calendarDelegatorAddressesKey(loginId: loginId)
        let stored = try? await store.metaValue(forKey: key)
        let old = stored.flatMap { try? JSONDecoder().decode([String: [String]].self, from: Data($0.utf8)) } ?? [:]
        // Somebody whose principal does not answer now keeps the addresses known before.
        var addresses = old.filter { known in delegators.contains { $0.absoluteString == known.key } }
        for delegator in delegators.sorted(by: { $0.absoluteString < $1.absoluteString }) {
            do {
                let principal = try await client.principal(delegator)
                addresses[delegator.absoluteString] = principal.addresses.map { $0.lowercased() }.sorted()
                // No home at all: nothing to list, and nothing is known to be gone.
                guard let home = principal.calendarHome else { continue }
                await list(
                    lists, .init(url: home, delegator: delegator, defaultCalendar: nil), into: &homes, report: &report)
            } catch {
                failed(home: error, report: &report)
            }
        }
        if addresses != old, let json = try? JSONEncoder().encode(addresses) {
            try? await store.setMetaValue(String(decoding: json, as: UTF8.self), forKey: key)
        }
    }

    private func failed(home error: any Error, report: inout CalendarSyncReport) {
        report.homesFailed += 1
        ContactsLog.calendars.error(
            "login \(self.loginId, privacy: .public): a calendar home failed: \(describeDAV(error), privacy: .public)")
    }

    // MARK: - Objects

    /// The calendars of one home whose token moved, the shown ones first. A connection that
    /// breaks ends the home, any other failure only its calendar.
    private func syncObjects(
        _ calendars: [CalendarListSync.Listed], report: inout CalendarSyncReport
    ) async throws {
        let moved = calendars.filter {
            $0.syncToken == nil || $0.syncToken != $0.row.syncToken || refetchDue.contains($0.row.id ?? 0)
        }
        for calendar in moved.filter(\.row.isEnabled) + moved.filter({ !$0.row.isEnabled }) {
            guard !conditions.isOffline else { return }
            do {
                try await syncObjects(of: calendar.row, listedToken: calendar.syncToken, report: &report)
            } catch let error as DAVError {
                try Task.checkCancellation()
                failed(calendar: calendar.row, error, report: &report)
                switch error {
                case .unauthorized: throw error
                case .transport: return
                default: break
                }
            }
        }
    }

    private func syncObjects(
        of row: CalendarRecord, listedToken: String?, report: inout CalendarSyncReport
    ) async throws {
        guard let id = row.id else { return }
        let objects = CalendarObjectSync(
            store: store, client: client, ownAddresses: ownAddresses ?? [], pendingWrites: pendingWrites, now: now)
        var known = unreadable[id] ?? [:]
        defer { unreadable[id] = known.isEmpty ? nil : known }
        // Taken out before the round and not after it: a request made meanwhile is a new one.
        let refetching = refetchDue.remove(id) != nil
        do {
            try await objects.run(
                row, listedToken: listedToken, refetching: refetching, unreadable: &known, report: &report)
        } catch {
            if refetching { refetchDue.insert(id) }
            throw error
        }
        report.calendarsSynced += 1
    }

    private func failed(calendar row: CalendarRecord, _ error: DAVError, report: inout CalendarSyncReport) {
        report.calendarsFailed += 1
        ContactsLog.calendars.error(
            "calendar \(row.id ?? 0, privacy: .public) round failed: \(describeDAV(error), privacy: .public)")
    }

    private func log(_ report: CalendarSyncReport) {
        ContactsLog.calendars.info(
            """
            login \(self.loginId, privacy: .public) calendar pass: \
            \(report.homesListed, privacy: .public) homes, \(report.homesFailed, privacy: .public) failed, \
            \(report.calendarsListed, privacy: .public) calendars, \(report.calendarsSynced, privacy: .public) synced, \
            \(report.calendarsFailed, privacy: .public) failed, \(report.objectsWritten, privacy: .public) written, \
            \(report.objectsDeleted, privacy: .public) deleted, \(report.objectsHeld, privacy: .public) held, \
            \(report.objectsUnreadable, privacy: .public) unreadable
            """
        )
    }
}
