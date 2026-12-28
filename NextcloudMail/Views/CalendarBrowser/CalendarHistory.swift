// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import OSLog
import Observation

/// Queues the changes made by dragging, and takes them back.
///
/// One for the app, because `⌘Z` has no surface: these are the calendar's stacks, for while a calendar is
/// in front. A change made in the agenda panel goes on mail's stack, since mail is what the
/// window shows then ([ADR-0206](../../../docs/decisions/0206-a-drag-asks-only-when-others-notice.md)).
@MainActor
@Observable
final class CalendarHistory {
    /// One change that was queued, for undoing and doing it again. Undoing leaves it in memory, so
    /// that redo and undo can alternate on the same one.
    final class Step {
        let request: CalendarTimeRequest
        let scope: ICalScope
        fileprivate(set) var before: CalendarObjectRecord?
        fileprivate(set) var after: CalendarObjectRecord?
        /// The second object of "this and future", as the change made it.
        fileprivate(set) var future: CalendarObjectRecord?
        /// The event after the change was taken back.
        fileprivate(set) var undone: CalendarObjectRecord?
        /// Whether the change is in the event now. The stacks move at once and the work comes later, so a
        /// step can be on the wrong one after something failed.
        fileprivate(set) var isApplied = false
        /// The surface that says what happened to it.
        weak var surface: CalendarChanges?

        fileprivate init(_ request: CalendarTimeRequest, _ scope: ICalScope) {
            self.request = request
            self.scope = scope
        }
    }

    /// The calendar's own stacks, the last change at the end.
    private var done: [Step] = []
    private var undone: [Step] = []
    /// Mail's stack. Set in `AppSession.connectCalendar()`.
    @ObservationIgnored weak var mailUndoManager: UndoManager?
    /// What is on mail's stack, kept because an undo manager does not retain what it names.
    @ObservationIgnored private var besideMail: [Step] = []

    private let store: MailStore
    @ObservationIgnored private let writer: @MainActor (CalendarInfo) -> CalendarWriter?
    @ObservationIgnored private let zone: @MainActor () -> TimeZone
    @ObservationIgnored private let stackChanged: @MainActor () -> Void
    /// One after the other: undo waits for the change it takes back.
    @ObservationIgnored private var work: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    init(
        store: MailStore, writer: @escaping @MainActor (CalendarInfo) -> CalendarWriter?,
        zone: @escaping @MainActor () -> TimeZone, stackChanged: @escaping @MainActor () -> Void
    ) {
        self.store = store
        self.writer = writer
        self.zone = zone
        self.stackChanged = stackChanged
    }

    var canUndo: Bool { !done.isEmpty }
    var canRedo: Bool { !undone.isEmpty }

    func undo() {
        guard let step = done.popLast() else { return }
        undone.append(step)
        stackChanged()
        takeBack(step)
    }

    func redo() {
        guard let step = undone.popLast() else { return }
        done.append(step)
        stackChanged()
        doAgain(step)
    }

    // MARK: - Changing

    /// What `request` would mean for the event as it is now.
    func plan(_ request: CalendarTimeRequest) async throws -> CalendarTimePlan {
        guard let object = try await store.calendarObject(id: request.objectId) else {
            throw CalendarWriteErrors.gone
        }
        return try CalendarTimePlan(request, ics: object.ics, displayZone: zone())
    }

    /// Queues the change and puts it on the stack the user's `⌘Z` reaches.
    @discardableResult
    func perform(
        _ request: CalendarTimeRequest, scope: ICalScope, from surface: CalendarChanges, onMailStack: Bool
    ) async throws -> Step {
        let step = Step(request, scope)
        step.surface = surface
        try await inTurn { try await self.apply(step) }
        if onMailStack, let mailUndoManager {
            besideMail.append(step)
            register(step, on: mailUndoManager, isUndo: true)
        } else {
            done.append(step)
            undone.removeAll()
        }
        stackChanged()
        return step
    }

    /// Takes back one change, from the line that announced it, whatever was done since.
    func undo(_ step: Step) {
        forget(step)
        takeBack(step)
    }

    /// Takes a step off every stack.
    private func forget(_ step: Step) {
        done.removeAll { $0 === step }
        undone.removeAll { $0 === step }
        mailUndoManager?.removeAllActions(withTarget: step)
        besideMail.removeAll { $0 === step }
        stackChanged()
    }

    /// Each direction registers the other one at once, inside the call of the undo manager: that is
    /// what puts it on the right stack (`MessageActions.register`).
    private func register(_ step: Step, on manager: UndoManager, isUndo: Bool) {
        manager.registerUndo(withTarget: step) { [weak self] step in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.register(step, on: manager, isUndo: !isUndo)
                if isUndo { self.takeBack(step) } else { self.doAgain(step) }
            }
        }
        manager.setActionName(
            step.request.verb == .resize ? String(localized: "Resize") : String(localized: "Move"))
    }

    private func takeBack(_ step: Step) {
        run(step) { [self] in if step.isApplied { try await revert(step) } }
    }

    private func doAgain(_ step: Step) {
        run(step) { [self] in if !step.isApplied { try await apply(step) } }
    }

    private func run(_ step: Step, _ body: @escaping @MainActor () async throws -> Void) {
        step.surface?.takenBack(step)
        Task {
            do {
                try await inTurn(body)
            } catch {
                Self.logger.error("undoing a calendar change failed: \(String(describing: error), privacy: .private)")
                // Neither done nor undone as the stacks say, and what refused it once does so again.
                forget(step)
                step.surface?.fail(error, title: step.request.title)
            }
        }
    }

    private func inTurn(_ body: @escaping @MainActor () async throws -> Void) async throws {
        let earlier = work
        let task = Task {
            await earlier?.value
            try await body()
        }
        work = Task { _ = await task.result }
        try await task.value
    }

    // MARK: - The two directions

    private func apply(_ step: Step) async throws {
        let request = step.request
        guard let writer = writer(request.calendar) else { throw CalendarWriteErrors.notConnected }
        guard let object = try await store.calendarObject(id: request.objectId) else {
            throw CalendarWriteErrors.gone
        }
        let plan = try CalendarTimePlan(request, ics: object.ics, displayZone: zone())
        guard plan.scopes.contains(step.scope) else { throw CalendarWriteErrors.cannotFollow }
        // Doing it again must not take a time away that somebody chose since, as undoing does not.
        if let undone = step.undone, let old = try? ICalendar.parse(undone.ics), !plan.hasTime(of: old) {
            throw CalendarWriteError.changedSinceOpened
        }
        let edit = try plan.edit(step.scope)
        try await writer.save(edit, to: object)
        step.before = object
        step.after = try await store.calendarObject(id: request.objectId)
        step.future = nil
        if case .split(_, let future) = edit,
            let uid = future.root.components.lazy.compactMap({ $0.property("UID")?.decodedValue() }).first
        {
            step.future = try await store.calendarObjects(uid: uid, loginId: request.calendar.loginId)
                .first { $0.calendarId == object.calendarId }
        }
        step.isApplied = true
    }

    /// The text from before the change, on whatever the event has become. The writer merges, so an
    /// edit somebody made in between stays, and only a second new time is refused. The second object of a
    /// split goes away as a whole, so any edit of that one is refused.
    private func revert(_ step: Step) async throws {
        guard let writer = writer(step.request.calendar) else { throw CalendarWriteErrors.notConnected }
        guard let before = step.before, let after = step.after, let old = try? ICalendar.parse(before.ics),
            let new = try? ICalendar.parse(after.ics)
        else { return }
        let restored = CalendarRestoring.restored(old, over: new)
        if let future = step.future {
            try await writer.undoSplit(restoring: restored, onto: after, removing: future)
        } else {
            try await writer.save(.updated(restored), to: after)
        }
        step.undone = try await store.calendarObject(id: after.id)
        step.isApplied = false
    }
}
