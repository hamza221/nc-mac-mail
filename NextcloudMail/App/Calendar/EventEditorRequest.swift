// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// What the event editor is asked to open.
///
/// The grid, the agenda, a message, a contact and a proposal all end in the same editor. Each
/// fills in what it knows and leaves the rest to the editor's defaults.
nonisolated enum EventEditorRequest: Hashable, Sendable {
    case new(EventSeed)
    /// One occurrence of an event in the mirror. The editor asks for the scope when it is saved.
    case existing(objectId: Int64, recurrenceID: ICalRecurrenceID)
}

/// What is known about an event before the user has seen the editor.
nonisolated struct EventSeed: Hashable, Sendable {
    struct Person: Hashable, Sendable {
        var email: String
        var name: String?
    }

    /// Nil: the next full hour of the day that is on screen.
    var start: Date?
    /// Nil: the editor's default length after `start`.
    var end: Date?
    /// `start` and `end` are then midnights in the display zone, and `end` is exclusive.
    var isAllDay = false
    var title = ""
    var location = ""
    var notes = ""
    var attendees: [Person] = []
    /// Nil: the login's default calendar.
    var calendarId: Int64?
    /// Whose calendars to offer first. Set for an event made from a message, because its mail
    /// account belongs to one login (ADR-0141).
    var loginId: Int64?
    /// The message the event was made from (ADR-0148).
    var messageId: Int64?
    /// Asks the server for a title and a description made from ``messageId``'s thread, and fills in
    /// those the user has not changed. For "Reply with meeting".
    var usesThreadSummary = false
    /// An iCalendar object with one event to start from, every line of it kept: an itinerary, an
    /// `.ics` file. The fields above are then ignored, except where it goes. Saving it a second time
    /// updates the event the calendar has under its `UID`.
    var ics: String?
}

/// Opens the event editor. There is one, whoever asks.
@MainActor
protocol EventEditing: AnyObject {
    /// - Parameter place: nil lets the window in front decide.
    func open(_ request: EventEditorRequest, at place: EventEditorPlace?)
}

extension EventEditing {
    func edit(_ request: EventEditorRequest) { open(request, at: nil) }
}
