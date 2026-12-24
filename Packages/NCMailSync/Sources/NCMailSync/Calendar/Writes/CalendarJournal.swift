// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import NCMailNet

/// Which steps of a calendar write the server may have carried out. Kept in the row, and written
/// before each request, because the app can quit while one is out.
///
/// A step is in here from the moment it is sent until the server says no to it. An answer that
/// never came leaves it in: it may have happened. A later step being refused changes nothing
/// about the ones before it.
struct CalendarProgress: Codable, Sendable, Equatable {
    /// What was sent for an object, by the href the row knows it by. The user's text, and not the
    /// one it was merged into: these are the values that are ours if the server has them.
    var bodies: [String: [String]] = [:]
    var isMoved = false
    /// What a MKCOL or a PROPPATCH said.
    var calendarChanges: [CalendarChange] = []

    var isCalendarSent: Bool { !calendarChanges.isEmpty }

    func mayHaveSent(_ href: String?) -> Bool { href.flatMap { bodies[$0] } != nil }
}

enum CalendarStep: Sendable {
    case put(String, of: String)
    case move
    case calendar(CalendarChange)
}

actor CalendarJournal {
    private(set) var payload: DAVWritePayload
    private let save: @Sendable (DAVWritePayload) async throws -> Void

    init(_ payload: DAVWritePayload, save: @escaping @Sendable (DAVWritePayload) async throws -> Void) {
        self.payload = payload
        self.save = save
    }

    func bodies(of href: String) -> [String] { payload.progress?.bodies[href] ?? [] }

    /// Sends one step. It is written down first, and crossed out again only when it is new and
    /// the server refused it: an earlier attempt at the same step may still have arrived.
    func perform<Answer: Sendable>(
        _ step: CalendarStep, _ request: @Sendable () async throws -> Answer
    ) async throws -> Answer {
        try Task.checkCancellation()
        let before = payload.progress ?? CalendarProgress()
        try await record(step)
        do {
            return try await request()
        } catch let error as DAVError where error.isRefusal {
            if payload.progress != before {
                payload.progress = before
                try await save(payload)
            }
            throw error
        }
    }

    /// The step turned out to have happened.
    func record(_ step: CalendarStep) async throws {
        var progress = payload.progress ?? CalendarProgress()
        switch step {
        case .put(let body, let href):
            if !progress.bodies[href, default: []].contains(body) { progress.bodies[href, default: []].append(body) }
        case .move: progress.isMoved = true
        case .calendar(let change):
            if !progress.calendarChanges.contains(change) { progress.calendarChanges.append(change) }
        }
        guard progress != payload.progress else { return }
        payload.progress = progress
        try await save(payload)
    }
}

extension DAVError {
    /// The server answered, and did not do it.
    fileprivate var isRefusal: Bool {
        switch self {
        case .unauthorized, .forbidden, .notFound, .preconditionFailed, .collectionConflict, .uidConflict,
            .propertyUpdateFailed:
            true
        case .server(let status, _, _): (400..<500).contains(status) || status == 507
        case .transport, .invalidResponse: false
        }
    }
}
