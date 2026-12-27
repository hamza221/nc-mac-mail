// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import OSLog
import Observation

/// What is being changed on one surface: the question that stands before a change, where the event is
/// drawn until the mirror has it, and the line that says what happened.
@MainActor
@Observable
final class CalendarChanges {
    /// A change that others notice, waiting for the user.
    struct Question: Identifiable {
        let id = UUID()
        let request: CalendarTimeRequest
        let itemID: CalendarGridItem.ID?
        /// More than one, or the whole series, only for something that repeats.
        let scopes: [ICalScope]
        let isRecurring: Bool
        let people: [String]
    }

    struct Failure: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let message: String
    }

    /// "“Stand-up” moved to …", with its Undo.
    struct Notice: Identifiable {
        let id = UUID()
        let request: CalendarTimeRequest
        let step: CalendarHistory.Step
        let isEmailed: Bool
    }

    /// An event drawn where it was dropped.
    private struct Placement {
        let from: CalendarGridRange
        let to: CalendarGridRange
        var isSaved = false
    }

    private(set) var question: Question?
    private(set) var notice: Notice?
    var failure: Failure?

    private var placements: [CalendarGridItem.ID: Placement] = [:]
    @ObservationIgnored let shell: CalendarShell
    /// The agenda panel, beside mail.
    @ObservationIgnored private let isBesideMail: Bool
    @ObservationIgnored private let noticeLife: Duration
    @ObservationIgnored private var expiry: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    init(shell: CalendarShell, isBesideMail: Bool, noticeLife: Duration = .seconds(10)) {
        self.shell = shell
        self.isBesideMail = isBesideMail
        self.noticeLife = noticeLife
    }

    // MARK: - From the grid

    /// - Parameter item: as it was drawn when the drag began.
    func change(
        _ entry: CalendarEventEntry, item: CalendarGridItem, to range: CalendarGridRange, isResize: Bool
    ) async {
        guard entry.canMove, range != item.range else { return }
        let request = CalendarTimeRequest(entry, title: Self.title(entry.event.details), to: range, isResize: isResize)
        placements[item.id] = Placement(from: item.range, to: range)
        await ask(request, itemID: item.id)
    }

    func schedule(_ task: UnscheduledTask, at range: CalendarGridRange) async {
        guard task.canMove else { return }
        await ask(CalendarTimeRequest(task, title: Self.title(task.details), at: range), itemID: nil)
    }

    private func ask(_ request: CalendarTimeRequest, itemID: CalendarGridItem.ID?) async {
        do {
            let plan = try await shell.history.plan(request)
            guard let only = plan.scopes.first else { throw CalendarWriteErrors.cannotFollow }
            let own = shell.catalog.logins.first { $0.calendars.contains { $0.id == request.calendar.id } }?.addresses
            let people = plan.people(own: own ?? [], now: shell.clock.now)
            guard plan.isRecurring || !people.isEmpty else {
                return await perform(request, scope: only, itemID: itemID, isEmailed: false)
            }
            question = Question(
                request: request, itemID: itemID, scopes: plan.scopes, isRecurring: plan.isRecurring, people: people)
        } catch {
            if let itemID { placements[itemID] = nil }
            fail(error, title: request.title)
        }
    }

    // MARK: - The question

    /// - Parameter scope: nil when the user thinks better of it.
    func answer(_ question: Question, _ scope: ICalScope?) async {
        if self.question?.id == question.id { self.question = nil }
        guard let scope else {
            if let id = question.itemID { placements[id] = nil }
            return
        }
        await perform(question.request, scope: scope, itemID: question.itemID, isEmailed: !question.people.isEmpty)
    }

    private func perform(
        _ request: CalendarTimeRequest, scope: ICalScope, itemID: CalendarGridItem.ID?, isEmailed: Bool
    ) async {
        do {
            let step = try await shell.history.perform(request, scope: scope, from: self, onMailStack: isBesideMail)
            if let itemID { placements[itemID]?.isSaved = true }
            show(Notice(request: request, step: step, isEmailed: isEmailed))
        } catch {
            if let itemID { placements[itemID] = nil }
            fail(error, title: request.title)
        }
    }

    // MARK: - Drawing

    /// `items` with the ones being changed where the user put them. Only while the mirror still has the
    /// old time: once it says anything else, that is the truth.
    func placed(_ items: [CalendarGridItem]) -> [CalendarGridItem] {
        guard !placements.isEmpty else { return items }
        return items.map { item in
            guard let placement = placements[item.id], item.range == placement.from else { return item }
            var moved = item
            (moved.start, moved.end, moved.isAllDay) = (
                placement.to.start, placement.to.end, placement.to.isAllDay
            )
            return moved
        }
    }

    /// The mirror answered. A saved change is in it, or in what comes next: either way there is
    /// nothing left to pretend.
    func mirrorChanged(_ items: [CalendarGridItem]) {
        guard !placements.isEmpty else { return }
        let ranges = Dictionary(items.map { ($0.id, $0.range) }) { first, _ in first }
        placements = placements.filter { id, placement in ranges[id] == placement.from && !placement.isSaved }
    }

    // MARK: - Afterwards

    private func show(_ new: Notice) {
        notice = new
        expiry?.cancel()
        expiry = Task { [weak self, noticeLife] in
            try? await Task.sleep(for: noticeLife)
            guard !Task.isCancelled, self?.notice?.id == new.id else { return }
            self?.notice = nil
        }
    }

    func undo(_ notice: Notice) { shell.history.undo(notice.step) }

    func dismissNotice() {
        expiry?.cancel()
        notice = nil
    }

    /// ``CalendarHistory`` is undoing or repeating a change made here.
    func takenBack(_ step: CalendarHistory.Step) {
        if notice?.step === step { dismissNotice() }
        placements.removeAll()
    }

    func fail(_ error: any Error, title: String) {
        Self.logger.error("a calendar change was not queued: \(String(describing: error), privacy: .private)")
        failure = Failure(
            title: String(localized: "“\(title)” was not changed"), message: Self.message(for: error))
    }

    static func message(for error: any Error) -> String {
        switch error {
        case CalendarWriteErrors.cannotFollow, ICalEditError.scopeNotOffered:
            String(localized: "It repeats in a way that dragging cannot change.")
        case CalendarWriteErrors.gone, ICalEditError.occurrenceNotFound, CalendarWriteError.noSuchObject,
            CalendarWriteError.noSuchCalendar:
            String(localized: "It is not in your calendar any more.")
        case CalendarWriteErrors.notConnected:
            String(localized: "This account is not ready yet. Try again in a moment.")
        case CalendarWriteError.readOnly:
            String(localized: "You can only read this calendar.")
        case CalendarWriteError.changedSinceOpened:
            String(localized: "Somebody else moved it in the meantime.")
        case CalendarWriteError.laterDatesChanged:
            String(localized: "The later dates were changed in the meantime. Undoing would lose that.")
        default:
            String(localized: "Something went wrong on this Mac. Try again later.")
        }
    }

    nonisolated static func title(_ details: CalendarEvent.Details) -> String {
        guard details.title.allSatisfy(\.isWhitespace) else { return details.title }
        return details.kind == .event ? String(localized: "Untitled event") : String(localized: "Untitled task")
    }
}
