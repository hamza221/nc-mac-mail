// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore
public import NCMailNet
public import NCMailStore
internal import OSLog

/// Something about a calendar that needs the server's verdict (ADR-0068). Calendar ids are the
/// mirror's.
public enum CalendarManagementCommand: Sendable, Equatable {
    /// Shares, or changes what a share allows. `with` is ``CalendarSharee/principal``.
    case share(calendarId: Int64, with: String, canWrite: Bool)
    case unshare(calendarId: Int64, from: String)
    /// Makes the public link, or finds the one there is.
    case publish(calendarId: Int64)
    case unpublish(calendarId: Int64)
    /// The server writes the email. Five in a hundred seconds.
    case emailPublicLink(calendarId: Int64, to: String)
    /// Asks for ``CalendarManagementRow/sharees``.
    case findSharees(String)
    /// Asks for ``CalendarManagementRow/trash``.
    case readTrash
    /// ``CalendarTrash/Item/url`` of the last listing.
    case restore(URL)
    /// The same, for good. What is gone already counts as deleted.
    case deleteForever([URL])
    /// Asks for ``CalendarManagementRow/delegates``.
    case readDelegates
    /// Lets a user of this server act for the login, or changes what they may do.
    case delegate(to: URL, DelegateAccess)
    case revokeDelegate(URL)
}

/// Runs one login's ``CalendarManagementCommand``s. Nothing is queued: a failure comes back as the
/// outcome, while the user is still looking.
///
/// A success is what the server has afterwards, read back and written into the mirror. The caller
/// awaits the outcome and reads the result from there. Everything about a calendar that can wait for
/// a network is ``CalendarWriter``'s instead.
public actor CalendarManager {
    private let store: MailStore
    private let dav: DAVClient
    private let client: MailClient
    private let loginId: Int64
    private let refresh: @Sendable () async -> Void
    private let now: @Sendable () -> Date
    /// The login's own, which does not change while it is signed in.
    private var principal: CalendarPrincipal?
    /// The last command in each line.
    private var lines: [Line: Task<Void, Never>] = [:]
    private let commands = RunningCommands()

    /// Commands that go one after the other. Each reads something, changes it and reads it back, and the
    /// actor lets another in at every request: the second would write what it read before the first.
    private enum Line: Hashable {
        /// The server only replaces a whole group of delegates.
        case delegates
        /// A link is made only where there is none, and what was read last has to be written last.
        case sharing(Int64)
        case trash
    }

    /// How long the answers to a search are kept: they are other people's names and addresses.
    private static let searchLife: Int64 = 3_600

    /// - Parameter refresh: has the calendar sync list everything again, `CalendarSync.wake()` in the
    ///   app.
    public init(
        store: MailStore, dav: DAVClient, client: MailClient, loginId: Int64,
        refresh: @escaping @Sendable () async -> Void, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.dav = dav
        self.client = client
        self.loginId = loginId
        self.refresh = refresh
        self.now = now
    }

    public func run(_ command: CalendarManagementCommand) async -> CommandOutcome {
        guard let line = Self.line(of: command) else {
            return await commands.run { [self] in await outcome(of: command) }
        }
        let earlier = lines[line]
        // Ends with this call, when nothing of the command is running any more.
        let (end, ended) = AsyncStream.makeStream(of: Never.self)
        lines[line] = Task { for await _ in end {} }
        defer { ended.finish() }
        return await commands.run { [self] in
            await earlier?.value
            return await outcome(of: command)
        }
    }

    /// Ends the commands under way, and those waiting for their turn, and waits for them: nothing is sent
    /// or written after a sign-out. A calendar that was just shared stays shared.
    public func stop() async { await commands.stop() }

    private static func line(of command: CalendarManagementCommand) -> Line? {
        switch command {
        case .share(let id, _, _), .unshare(let id, _), .publish(let id), .unpublish(let id): .sharing(id)
        case .readTrash, .restore, .deleteForever: .trash
        case .readDelegates, .delegate, .revokeDelegate: .delegates
        case .findSharees, .emailPublicLink: nil
        }
    }

    private func outcome(of command: CalendarManagementCommand) async -> CommandOutcome {
        do {
            // It may have been called off while it waited for its turn.
            try Task.checkCancellation()
            try await perform(command)
            return .success
        } catch {
            ContactsLog.calendars.error(
                "login \(self.loginId, privacy: .public) calendar command failed: \(describeDAV(error), privacy: .public)"
            )
            return .failure(Self.mailError(error))
        }
    }

    private static func mailError(_ error: any Error) -> MailError {
        switch error {
        case let error as MailError: error
        case let error as DAVError: OperationDrainer.mailError(for: error)
        case is CommandError: .notFound
        default: .transport(error)
        }
    }

    private func perform(_ command: CalendarManagementCommand) async throws {
        switch command {
        case .share(let id, let sharee, let canWrite):
            let shared = try await change(id) { try await dav.share($0, with: sharee, readOnly: !canWrite) }
            // A share the server does not allow is skipped, and answered with 200 (measured).
            guard shared.shares?.contains(where: { $0.isWith(sharee) && $0.canWrite == canWrite }) == true else {
                throw MailError.forbidden
            }
        case .unshare(let id, let sharee):
            let left = try await change(id) { try await dav.unshare($0, from: sharee) }
            guard left.shares?.contains(where: { $0.isWith(sharee) }) != true else { throw MailError.forbidden }
        case .publish(let id):
            _ = try await change(id) { url in
                // A second one would leave the first link working beside it.
                guard try await dav.calendar(at: url).publishURL == nil else { return }
                try Task.checkCancellation()
                _ = try await dav.publish(url)
            }
        case .unpublish(let id):
            _ = try await change(id) { try await dav.unpublish($0) }
        case .emailPublicLink(let id, let recipient):
            guard let link = try await calendar(id).publishURL.flatMap(URL.init(string:)) else {
                throw CommandError.notMirrored
            }
            _ = try await client.post(
                .emailPublicCalendarLink,
                body: PublicCalendarLinkRequest(recipient: recipient, token: link.lastPathComponent))

        case .findSharees(let term):
            let snapshot = try await store.serverSnapshot(loginId: loginId)?.snapshot
            let search = CalendarShareeSearch(dav: dav, client: client, snapshot: snapshot)
            let own = try await ownPrincipal().url
            try Task.checkCancellation()
            let found = try await search.find(term, own: own)
            try Task.checkCancellation()
            try await store.deleteServerResults(
                kind: CalendarManagementRow.sharees, olderThan: seconds - Self.searchLife, loginId: loginId)
            try await write(found, kind: CalendarManagementRow.sharees, key: term)

        case .readTrash:
            try await readTrash()
        case .restore(let url):
            guard let bin = try await trash()?.bin else { throw CommandError.notMirrored }
            try await trashChange { try await dav.restore(url, from: CalendarTrashBin(url: bin, retention: nil)) }
        case .deleteForever(let urls):
            let calendars = Set((try await trash()?.items ?? []).filter { $0.kind == .calendar }.map(\.url))
            try await trashChange { try await delete(urls, calendars: calendars) }

        case .readDelegates:
            try await readDelegates()
        case .delegate(let user, let access):
            try await setDelegate(user, access)
        case .revokeDelegate(let user):
            try await setDelegate(user, nil)
        }
    }

    // MARK: - Sharing

    /// Changes one calendar's sharing and writes what the server then has.
    private func change(
        _ id: Int64, _ request: (URL) async throws -> Void
    ) async throws -> RemoteCalendar {
        let url = dav.resolve(href: try await calendar(id).url)
        try await request(url)
        do {
            try Task.checkCancellation()
            let state = try await dav.calendar(at: url)
            try await store.setCalendarSharing(
                sharesJSON: CalendarListSync.json(state.shares ?? []), publishURL: state.publishURL?.absoluteString,
                calendarId: id)
            // A list pass that was under way may write what it read before this.
            await listAgain()
            return state
        } catch {
            // It may have been done; the next list says.
            await listAgain()
            throw error
        }
    }

    private func listAgain() async {
        // The calendar sync is being stopped as well.
        if !commands.isStopped { await refresh() }
    }

    private func calendar(_ id: Int64) async throws -> CalendarRecord {
        guard let calendar = try await store.calendar(id: id), !calendar.isRemoved else {
            throw CommandError.notMirrored
        }
        return calendar
    }

    // MARK: - Trash bin

    private func trash() async throws -> CalendarTrash? {
        try await store.serverResult(
            kind: CalendarManagementRow.trash, key: CalendarManagementRow.onlyKey, loginId: loginId)?
            .answer(as: CalendarTrash.self)
    }

    private func readTrash() async throws {
        // It follows a request that may have been called off.
        try Task.checkCancellation()
        guard let url = try await ownPrincipal().calendarHome else { throw DAVError.notFound }
        try Task.checkCancellation()
        let home = try await dav.calendarHome(url)
        try Task.checkCancellation()
        let objects =
            if let bin = home.trashBin { try await dav.trashedObjects(in: bin) } else { [TrashedCalendarObject]() }
        let trash = CalendarTrash(
            home: home, objects: objects, calendars: try await store.calendars(loginId: loginId), zone: .current)
        try await write(trash, kind: CalendarManagementRow.trash)
    }

    /// The list is read again whether or not `request` worked: it fails most often because somebody
    /// else emptied the trash bin.
    private func trashChange(_ request: () async throws -> Void) async throws {
        do {
            try await request()
        } catch {
            try? await readTrash()
            throw error
        }
        await listAgain()
        try await readTrash()
    }

    /// Goes on after one that fails, so that emptying does as much as it can.
    private func delete(_ urls: [URL], calendars: Set<URL>) async throws {
        var failure: (any Error)?
        for url in urls {
            try Task.checkCancellation()
            do {
                try await dav.delete(url, permanently: calendars.contains(url))
            } catch DAVError.notFound {
                continue
            } catch DAVError.transport(let error) {
                throw DAVError.transport(error)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    // MARK: - Delegates

    private func readDelegates() async throws {
        // It follows a request that may have been called off.
        try Task.checkCancellation()
        let groups = try await dav.delegates(of: ownPrincipal().url)
        // Somebody in both groups may write.
        let people =
            groups.writers.map { ($0, DelegateAccess.write) }
            + groups.readers.filter { !groups.writers.contains($0) }.map { ($0, .read) }
        var delegates: [CalendarDelegate] = []
        for (url, access) in people {
            try Task.checkCancellation()
            // One without a name is still somebody who can be revoked.
            let person = try? await dav.principal(url)
            delegates.append(
                CalendarDelegate(
                    url: url, name: person?.displayName ?? url.lastPathComponent, email: person?.email, access: access))
        }
        try await write(delegates, kind: CalendarManagementRow.delegates)
    }

    /// - Parameter access: nil takes it away.
    private func setDelegate(_ user: URL, _ access: DelegateAccess?) async throws {
        let own = try await ownPrincipal().url
        // The protocol only replaces a whole group, so the list has to be the latest.
        let groups = try await dav.delegates(of: own)
        func isUser(_ url: URL) -> Bool { url.path() == user.path() }
        do {
            // Into the new group before out of the old one. Stopping in between leaves too much
            // access, which the list shows, and not none.
            for (group, members) in [(DelegateAccess.read, groups.readers), (.write, groups.writers)]
            where group == access && !members.contains(where: isUser) {
                try Task.checkCancellation()
                try await dav.setDelegates(members + [user], of: own, access: group)
            }
            for (group, members) in [(DelegateAccess.read, groups.readers), (.write, groups.writers)]
            where group != access && members.contains(where: isUser) {
                try Task.checkCancellation()
                try await dav.setDelegates(members.filter { !isUser($0) }, of: own, access: group)
            }
        } catch {
            try? await readDelegates()
            throw error
        }
        try await readDelegates()
    }

    // MARK: - Shared

    private var seconds: Int64 { Int64(now().timeIntervalSince1970) }

    private func ownPrincipal() async throws -> CalendarPrincipal {
        if let principal { return principal }
        let url = try await dav.currentUserPrincipal()
        try Task.checkCancellation()
        let found = try await dav.principal(url)
        principal = found
        return found
    }

    private func write(_ value: some Encodable, kind: String, key: String = CalendarManagementRow.onlyKey) async throws
    {
        let data = try JSONDecoder().decode(AnyJSON.self, from: JSONEncoder().encode(value))
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: loginId, kind: kind, key: key, payloadJSON: try ServerResultPayload.ready(data).jsonText(),
                fetchedAt: seconds))
    }
}

extension CalendarShare {
    /// The server may escape a name that was sent as it is, and a space in a group's as a plus.
    func isWith(_ other: String) -> Bool {
        func plain(_ text: String) -> String? {
            text.replacingOccurrences(of: "+", with: "%20").removingPercentEncoding
        }
        return principal == other || plain(principal) == plain(other)
    }
}
