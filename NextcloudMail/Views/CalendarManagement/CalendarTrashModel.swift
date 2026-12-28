// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Observation

/// A login's trash bin as its last listing says, and what is done with it.
@MainActor
@Observable
final class CalendarTrashModel {
    enum Phase: Equatable { case asking, answered, failed(String) }

    /// One line, with what the mirror knows about the calendar it came from.
    struct Line: Identifiable, Equatable {
        let item: CalendarTrash.Item
        let calendar: CalendarInfo?

        var id: URL { item.url }

        /// A calendar's own rights came with the listing. For an event the calendar decides; while the
        /// mirror does not have that, the server does.
        var canChange: Bool { item.kind == .calendar ? item.canChange : calendar?.isWritable ?? true }

        var title: String {
            if let title = item.title, !title.allSatisfy(\.isWhitespace) { return title }
            return switch item.kind {
            case .calendar: String(localized: "Untitled calendar")
            case .event: String(localized: "Untitled event")
            case .task: String(localized: "Untitled task")
            }
        }
    }

    enum Question: Equatable {
        case delete(Line)
        case empty(count: Int)
    }

    /// ``CalendarLogin/id``. Setting it shows that login's.
    var loginId: String { didSet { if loginId != oldValue { (trash, phase, busy) = (nil, .asking, []) } } }
    private(set) var phase = Phase.asking
    private(set) var busy: Set<URL> = []
    var question: Question?
    private var trash: CalendarTrash?

    @ObservationIgnored private let center: CalendarManagementCenter

    init(login: String, center: CalendarManagementCenter) {
        loginId = login
        self.center = center
    }

    /// Those that may have one.
    var logins: [CalendarLogin] { center.shell?.catalog.logins.filter { $0.rowId != nil } ?? [] }
    private var login: CalendarLogin? { logins.first { $0.id == loginId } }

    /// Nil until there was an answer.
    var lines: [Line]? {
        guard let trash else { return nil }
        let calendars = Dictionary((login?.calendars ?? []).map { ($0.id, $0) }) { first, _ in first }
        return trash.items.map { item in Line(item: item, calendar: item.calendarId.flatMap { calendars[$0] }) }
    }

    var isOffline: Bool { center.isOffline() }
    var retentionDays: Int? { trash?.retentionDays }
    var isOff: Bool { trash?.isOff ?? false }
    var hasReadOnly: Bool { lines?.contains { !$0.canChange } ?? false }
    private var deletable: [Line] { lines?.filter(\.canChange) ?? [] }
    var canEmpty: Bool { !deletable.isEmpty && busy.isEmpty && !isOffline }

    // MARK: - Reading

    /// Follows the row, and asks for a new listing. For `.task(id: loginId)`.
    func show() async {
        guard let store = center.shell?.store, let row = login?.rowId else { return }
        async let asked: Void = refresh()
        do {
            for try await record in store.observeServerResult(
                kind: CalendarManagementRow.trash, key: CalendarManagementRow.onlyKey, loginId: row)
            {
                if let listing = record?.answer(as: CalendarTrash.self) { trash = listing }
            }
        } catch {
            CalendarManagementCenter.logger.error(
                "trash observation stopped: \(String(describing: error), privacy: .public)")
        }
        await asked
    }

    func refresh() async {
        phase = .asking
        settle(await center.run(.readTrash, sessionId: loginId))
    }

    // MARK: - Changing

    func restore(_ line: Line) async { await run(.restore(line.id), [line.id]) }

    /// - Parameter question: the one asked. The alert takes ``question`` away before its button acts.
    func confirm(_ question: Question) async {
        let urls: [URL] =
            switch question {
            case .delete(let line): [line.id]
            case .empty: deletable.map(\.id)
            }
        await run(.deleteForever(urls), urls)
    }

    func askToEmpty() { question = .empty(count: deletable.count) }

    private func run(_ command: CalendarManagementCommand, _ urls: [URL]) async {
        guard busy.isDisjoint(with: urls) else { return }
        busy.formUnion(urls)
        defer { busy.subtract(urls) }
        settle(await center.run(command, sessionId: loginId))
    }

    private func settle(_ outcome: CommandOutcome) {
        guard case .failure(let error) = outcome else {
            phase = .answered
            return
        }
        phase = .failed(
            CalendarManagementText.failure(
                error, refused: String(localized: "Your server refused this for at least one of them.")))
    }
}
