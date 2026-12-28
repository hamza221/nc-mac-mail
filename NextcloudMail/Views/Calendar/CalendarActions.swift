// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync

/// The calendar writes the message view makes, through the queue's `CalendarWriter`. No HTTP
/// here: the login's drainer sends each one when there is a network, so answering, importing and
/// creating all work offline.
@MainActor
struct CalendarActions {
    enum Failure: Error, Equatable {
        /// The login's engine is not running: signed out, or not started yet.
        case noQueue
        case nothingToImport
    }

    let loginId: Int64
    let queue: MutationQueue?

    /// Adds `object` to `calendar`, or updates the copy it has: importing one itinerary twice
    /// leaves one event. Answers the href.
    @discardableResult
    func put(_ object: ICalendar, into calendar: CalendarRecord) async throws -> String {
        try await writer().create(object, in: try id(of: calendar), replacingSameUID: true)
    }

    /// The user's answer to an invitation. It goes onto the event if a calendar has it already,
    /// and into `calendar` otherwise.
    ///
    /// - Parameter date: answers only this date of a series.
    func answer(
        _ invitation: CalendarInvitation,
        _ partstat: ICalPartstat,
        comment: String?,
        addresses: Set<String>,
        guest: MeetingAttendee? = nil,
        sendReply: Bool = true,
        on date: ICalRecurrenceID? = nil,
        in calendar: CalendarRecord
    ) async throws {
        guard let response = invitation.response(addresses: addresses, guest: guest) else {
            throw CalendarWriteError.notInvited
        }
        try await writer().answer(
            response.calendar, as: partstat, comment: comment, addresses: [response.address], on: date,
            sendReply: sendReply, joining: response.joining, in: try id(of: calendar))
    }

    /// Ends a write the server did not take: tries again, or gives up.
    func resolve(_ conflict: CalendarConflict, keeping choice: CalendarConflict.Choice) async throws {
        try await writer().resolve(conflict.id, loginId: loginId, keeping: choice)
    }

    private func writer() throws -> CalendarWriter {
        guard let queue else { throw Failure.noQueue }
        return queue.calendar
    }

    private func id(of calendar: CalendarRecord) throws -> Int64 {
        guard let id = calendar.id else { throw CalendarWriteError.noSuchCalendar }
        return id
    }

    /// An `.ics` file split into one object per UID (the web's `importCalendarEvent`), each
    /// queued into `calendar`. Answers how many were queued.
    @discardableResult
    func importFile(_ data: Data, into calendar: CalendarRecord) async throws -> Int {
        let parsed = try ICalendar.parse(data)
        let objects = CalendarObjects.split(parsed)
        guard !objects.isEmpty else { throw Failure.nothingToImport }
        for (_, object) in objects {
            try await put(object, into: calendar)
        }
        return objects.count
    }
}
