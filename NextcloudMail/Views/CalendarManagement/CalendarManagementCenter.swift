// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import NextcloudUI
import OSLog
import Observation

/// Runs a login's online commands. `CalendarManager` in the app.
nonisolated protocol CalendarManaging: Sendable {
    func run(_ command: CalendarManagementCommand) async -> CommandOutcome
}

extension CalendarManager: CalendarManaging {}

/// Everything one does with a calendar rather than with an event, wherever it is chosen: the calendar
/// list, its menus or the menu bar ([ux-spec.md](../../../docs/product/ux-spec.md#managing-calendars-ws-55)).
///
/// It knows which sheet is open and in which window. What can wait for a network goes through
/// ``CalendarShell/writer``, the rest through a login's `CalendarManager`.
@MainActor
@Observable
final class CalendarManagementCenter {
    /// What is open. A login is a ``CalendarLogin/id``, where the sheet starts.
    enum Sheet: Hashable {
        case new(login: String)
        case subscribe(login: String)
        case holidays(login: String)
        case edit(CalendarInfo.ID)
        case share(CalendarInfo.ID)
        case trash(login: String)
        case delegates(login: String)
    }

    struct Presented: Identifiable, Equatable {
        let id = UUID()
        let sheet: Sheet
        /// The window: its ``CalendarViewState``.
        let place: ObjectIdentifier
    }

    /// A calendar that is gone from the list and can still be brought back.
    struct Removed: Identifiable, Equatable {
        let id: CalendarInfo.ID
        let sessionId: String
        let text: String
    }

    struct Failure: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let message: String
    }

    var presented: Presented?
    /// The question before a calendar goes, and the window that asks it.
    private(set) var question: (removal: CalendarRemoval, place: ObjectIdentifier)?
    private(set) var removed: [Removed] = []
    var failure: Failure?

    /// A login's online commands; nil when it is not running. Set in `AppSession.connectCalendar()`.
    @ObservationIgnored var manager: @MainActor (_ sessionId: String) -> (any CalendarManaging)? = { _ in nil }
    @ObservationIgnored var isOffline: @MainActor () -> Bool = { false }
    @ObservationIgnored private(set) weak var shell: CalendarShell?
    /// How long the line with Undo stays.
    @ObservationIgnored var undoLife: Duration = .seconds(undoSeconds)
    @ObservationIgnored private var trashAsked: Set<String> = []

    /// How long Undo is offered, and how much longer the queue holds the request back, so that a click in
    /// the last moment is not too late.
    nonisolated static let undoSeconds: Int64 = 10
    nonisolated private static let undoMargin: Int64 = 2

    static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    init(shell: CalendarShell) { self.shell = shell }

    // MARK: - Sheets

    func open(_ sheet: Sheet, in view: CalendarViewState) {
        presented = Presented(sheet: sheet, place: ObjectIdentifier(view))
    }

    /// Where a calendar is, by its login. Nil once it is gone.
    func find(_ id: CalendarInfo.ID) -> (login: CalendarLogin, calendar: CalendarInfo)? {
        for login in shell?.catalog.logins ?? [] {
            if let calendar = login.calendars.first(where: { $0.id == id }) { return (login, calendar) }
        }
        return nil
    }

    func has(_ feature: ServerFeature, _ login: CalendarLogin?) -> Bool {
        guard let shell, let row = login?.rowId else { return false }
        return shell.features.has(feature, loginId: row)
    }

    /// Runs an online command, or says why it could not.
    func run(_ command: CalendarManagementCommand, sessionId: String) async -> CommandOutcome {
        guard let manager = manager(sessionId) else { return .failure(.unauthorized) }
        return await manager.run(command)
    }

    // MARK: - Order

    /// Writes the order of a login's calendars. Only the ones whose number changes are sent.
    func reorder(_ calendarIds: [CalendarInfo.ID], sessionId: String) {
        write(sessionId, failed: String(localized: "The order could not be changed")) {
            try await $0.reorder(calendarIds: calendarIds)
        }
    }

    private func write(
        _ sessionId: String, failed title: String, _ change: @escaping (CalendarWriter) async throws -> Void
    ) {
        Task {
            do {
                guard let writer = shell?.writer(sessionId) else { throw CalendarWriteError.noSuchCalendar }
                try await change(writer)
            } catch {
                Self.logger.error("changing calendars failed: \(String(describing: error), privacy: .private)")
                failure = Failure(title: title, message: String(localized: "Nothing was changed. Try again later."))
            }
        }
    }

    // MARK: - Deleting and leaving

    /// Asks before a calendar goes, with everything that goes with it.
    func askToRemove(_ calendar: CalendarInfo, in view: CalendarViewState) async {
        guard let shell, let (login, _) = find(calendar.id),
            let record = try? await shell.store.calendar(id: calendar.id)
        else { return }
        let trash = try? await shell.store.serverResult(
            kind: CalendarManagementRow.trash, key: CalendarManagementRow.onlyKey, loginId: calendar.loginId)
        let count = (try? await shell.store.calendarObjectCount(calendarId: calendar.id)) ?? 0
        question = (
            CalendarRemoval(
                calendar: calendar, sessionId: login.id, count: count,
                sharedWith: record.shares.map { $0.displayName ?? $0.principal.lastPart },
                trash: trash?.answer(as: CalendarTrash.self)),
            ObjectIdentifier(view)
        )
    }

    func cancelRemoval() { question = nil }

    /// It is gone from every list now. The server hears of it when nobody took it back in time.
    ///
    /// - Parameter removal: what was asked. The alert takes ``question`` away before its button acts.
    func remove(_ removal: CalendarRemoval) async {
        do {
            guard let writer = shell?.writer(removal.sessionId) else { throw CalendarWriteError.noSuchCalendar }
            let wait = Self.undoSeconds + Self.undoMargin
            if removal.kind == .leave {
                try await writer.leaveCalendar(removal.calendar.id, undoFor: wait)
            } else {
                try await writer.deleteCalendar(removal.calendar.id, undoFor: wait)
            }
        } catch {
            Self.logger.error("deleting a calendar failed: \(String(describing: error), privacy: .private)")
            failure = Failure(
                title: String(localized: "“\(removal.calendar.name)” could not be removed"),
                message: String(localized: "Nothing was changed. Try again later."))
            return
        }
        let line = Removed(id: removal.calendar.id, sessionId: removal.sessionId, text: removal.doneText)
        removed.append(line)
        Task {
            try? await Task.sleep(for: undoLife)
            removed.removeAll { $0 == line }
        }
    }

    func undo(_ line: Removed) async {
        removed.removeAll { $0 == line }
        do {
            guard let writer = shell?.writer(line.sessionId) else { throw CalendarWriteError.noSuchCalendar }
            try await writer.undoDeletion(ofCalendar: line.id)
        } catch {
            failure = Failure(
                title: String(localized: "It was too late to undo this"),
                message: String(
                    localized: "The server has been told already. A calendar of your own may be in the trash bin."))
        }
    }

    // MARK: - Trash bin

    /// The logins whose server keeps nothing that was deleted.
    private var trashOff: Set<String> = []

    /// Hidden only where the server said so; until it was asked there is one.
    func isTrashOff(_ login: CalendarLogin) -> Bool { trashOff.contains(login.id) }

    /// Whether there is a trash bin and how long it keeps things. What the last listing said, and once per
    /// launch a new one, when the calendar list is first seen.
    func askForTrash() async {
        guard let shell else { return }
        for login in shell.catalog.logins {
            guard let row = login.rowId else { continue }
            await readTrashState(login.id, row, shell.store)
            guard !isOffline(), manager(login.id) != nil, trashAsked.insert(login.id).inserted else { continue }
            if await run(.readTrash, sessionId: login.id).isSuccess { await readTrashState(login.id, row, shell.store) }
        }
    }

    private func readTrashState(_ sessionId: String, _ loginId: Int64, _ store: MailStore) async {
        let row = try? await store.serverResult(
            kind: CalendarManagementRow.trash, key: CalendarManagementRow.onlyKey, loginId: loginId)
        guard let trash = row?.answer(as: CalendarTrash.self) else { return }
        if trash.isOff { trashOff.insert(sessionId) } else { trashOff.remove(sessionId) }
    }
}

nonisolated extension String {
    /// `alice` of `principal:principals/users/alice`.
    var lastPart: String {
        let last = split(separator: "/").last.map(String.init) ?? self
        return last.removingPercentEncoding ?? last
    }
}

/// Why an online command failed, for the person who is looking at it.
nonisolated enum CalendarManagementText {
    /// - Parameter refused: what a 403 means here. The server also refuses without saying so.
    static func failure(_ error: MailError, refused: String) -> String {
        switch error {
        case .transport: String(localized: "There is no connection to your server. Nothing was changed.")
        case .rateLimited(let wait):
            wait.map {
                String(
                    localized:
                        "Your server allows only a few of these at a time. Try again in \($0.components.seconds) seconds."
                )
            } ?? String(localized: "Your server allows only a few of these at a time. Try again later.")
        case .forbidden: refused
        case .notFound: String(localized: "The server does not have it, or not yet. Try again in a moment.")
        case .unauthorized: String(localized: "Sign in again to do this.")
        default: String(localized: "Your server could not do this. Try again later.")
        }
    }
}
